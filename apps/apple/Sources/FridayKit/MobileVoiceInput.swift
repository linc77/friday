import Foundation
import CoreGraphics

/// Accumulates streaming speech segments across on-device recognizer pauses so earlier phrases are never overwritten.
struct MobileVoiceTranscriptAccumulator: Sendable, Equatable {
    private(set) var committedSegments: [String] = []
    private(set) var activeSegment: String = ""
    private var activeFirstTimestamp: TimeInterval?

    var combinedText: String {
        var parts = committedSegments
        if !activeSegment.isEmpty {
            parts.append(activeSegment)
        }
        return Self.joinSegments(parts)
    }

    mutating func reset() {
        committedSegments.removeAll()
        activeSegment = ""
        activeFirstTimestamp = nil
    }

    @discardableResult
    mutating func ingest(
        text: String,
        firstSegmentTimestamp: TimeInterval? = nil,
        isFinal: Bool = false
    ) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            if isFinal, !activeSegment.isEmpty {
                committedSegments.append(activeSegment)
                activeSegment = ""
                activeFirstTimestamp = nil
            }
            return combinedText
        }

        if shouldCommitActiveBeforeUpdating(incoming: trimmed, firstTimestamp: firstSegmentTimestamp) {
            committedSegments.append(activeSegment)
            activeSegment = ""
            activeFirstTimestamp = nil
        }

        activeSegment = trimmed
        if let firstSegmentTimestamp, firstSegmentTimestamp > 0 {
            if activeFirstTimestamp == nil {
                activeFirstTimestamp = firstSegmentTimestamp
            }
        }

        if isFinal {
            committedSegments.append(activeSegment)
            activeSegment = ""
            activeFirstTimestamp = nil
        }

        return combinedText
    }

    private func shouldCommitActiveBeforeUpdating(incoming: String, firstTimestamp: TimeInterval?) -> Bool {
        guard !activeSegment.isEmpty else { return false }

        // Signal 1: Apple on-device dictation resets segment timestamps when starting a new utterance after a pause.
        if let prevStart = activeFirstTimestamp,
           let nextStart = firstTimestamp,
           prevStart > 0, nextStart > 0,
           nextStart - prevStart > 0.35 {
            return true
        }

        // Signal 2: Fallback heuristic when timestamps are unavailable — sudden drop in length with no shared prefix.
        if activeSegment.count >= 4,
           incoming.count <= max(2, activeSegment.count / 2),
           !Self.sharesOpeningPrefix(activeSegment, incoming) {
            return true
        }

        return false
    }

    private static func sharesOpeningPrefix(_ a: String, _ b: String) -> Bool {
        let prefixLen = min(2, min(a.count, b.count))
        guard prefixLen > 0 else { return false }
        return a.prefix(prefixLen).lowercased() == b.prefix(prefixLen).lowercased()
    }

    private static func joinSegments(_ segments: [String]) -> String {
        var result = ""
        for segment in segments where !segment.isEmpty {
            if result.isEmpty {
                result = segment
                continue
            }
            if let last = result.last, "，。！？；：,.!?;:".contains(last) {
                result += segment
            } else if let last = result.last, last.isASCII, let first = segment.first, first.isASCII {
                result += " " + segment
            } else {
                result += "，" + segment
            }
        }
        return result
    }
}

/// Pure state & math helpers shared across platforms so voice streaming logic is unit-testable.
enum MobileVoiceStreaming {
    static let barCount = 28
    static let minLevel: CGFloat = 0.0
    static let idleLevel: CGFloat = 0.0

    static func initialLevels() -> [CGFloat] {
        Array(repeating: idleLevel, count: barCount)
    }

    /// Maps an RMS amplitude (0...1) into a 0.0...1.0 speech bar factor.
    /// Ambient room noise below -50 dB stays at crisp 0.0 dots, while normal speech (-48..-16 dB) rises sharply into bars.
    static func normalizedLevel(rms: Float) -> CGFloat {
        let db = 20 * log10(max(rms, 0.000_01))
        let linear = max(0.0, min(1.0, Double((db + 50) / 34)))
        guard linear > 0 else { return minLevel }
        let boosted = pow(linear, 0.72)
        return CGFloat(max(0.0, min(1.0, boosted)))
    }

    /// Shifts a new level sample into the rolling right-to-left bar window.
    static func appendingLevel(_ raw: CGFloat, to current: [CGFloat]) -> [CGFloat] {
        var next = current.count == barCount ? current : initialLevels()
        let clamped = max(minLevel, min(1.0, raw))
        next.removeFirst()
        next.append(clamped)
        return next
    }

    /// Resolves the best locale identifier for on-device recognition.
    static func preferredLocale(for locale: Locale) -> Locale {
        locale.identifier.lowercased().hasPrefix("en")
            ? Locale(identifier: "en-US")
            : Locale(identifier: "zh-CN")
    }
}

#if os(iOS)
import SwiftUI
import AVFoundation
import Speech
import Observation
import UIKit

/// Serialized background audio + on-device streaming speech pipeline.
/// All mutable AVAudio/Speech state is confined to `queue` so pressing hold never blocks the main thread.
private final class MobileVoiceAudioPipeline: @unchecked Sendable {
    struct Callbacks: Sendable {
        let onLevel: @Sendable (CGFloat) -> Void
        let onPartial: @Sendable (String) -> Void
        let onFinal: @Sendable (String) -> Void
        let onUnavailable: @Sendable (String) -> Void
    }

    private let queue = DispatchQueue(label: "dev.friday.mobile-voice.audio", qos: .userInteractive)
    private let audioEngine = AVAudioEngine()
    private var recognizers: [String: SFSpeechRecognizer] = [:]
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var activeSessionID = 0
    private var isSessionActive = false
    private var deactivateWorkItem: DispatchWorkItem?
    private var preferOnDevice = true

    func warmUp(locale: Locale) {
        let target = MobileVoiceStreaming.preferredLocale(for: locale)
        queue.async { [weak self] in
            _ = self?.recognizer(for: target)
        }
    }

    func start(sessionID: Int, locale: Locale, callbacks: Callbacks) {
        let target = MobileVoiceStreaming.preferredLocale(for: locale)
        queue.async { [weak self] in
            self?.startOnQueue(sessionID: sessionID, locale: target, allowOnDevice: true, callbacks: callbacks)
        }
    }

    func finishInput(sessionID: Int) {
        queue.async { [weak self] in
            guard let self, self.activeSessionID == sessionID else { return }
            self.stopEngineOnly()
            self.recognitionRequest?.endAudio()
        }
    }

    func stop(sessionID: Int, cancelTask: Bool, deactivateImmediately: Bool = false) {
        queue.async { [weak self] in
            guard let self else { return }
            if sessionID != 0, self.activeSessionID != sessionID {
                return
            }
            self.tearDownRecognition(cancelTask: cancelTask)
            if deactivateImmediately {
                self.deactivateSessionNow()
            } else {
                self.scheduleSessionDeactivation()
            }
        }
    }

    func deactivateImmediately() {
        queue.async { [weak self] in
            guard let self else { return }
            self.activeSessionID += 1
            self.tearDownRecognition(cancelTask: true)
            self.deactivateSessionNow()
        }
    }

    private func recognizer(for locale: Locale) -> SFSpeechRecognizer? {
        let key = locale.identifier
        if let cached = recognizers[key] {
            return cached
        }
        guard let created = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer() else {
            return nil
        }
        recognizers[key] = created
        return created
    }

    private func startOnQueue(sessionID: Int, locale: Locale, allowOnDevice: Bool, callbacks: Callbacks) {
        deactivateWorkItem?.cancel()
        deactivateWorkItem = nil
        tearDownRecognition(cancelTask: true)
        activeSessionID = sessionID

        guard let recognizer = recognizer(for: locale), recognizer.isAvailable else {
            callbacks.onUnavailable("当前设备语音识别暂不可用。")
            return
        }

        do {
            try activateSessionIfNeeded()

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.addsPunctuation = true
            request.taskHint = .dictation
            let usingOnDevice = allowOnDevice && preferOnDevice && recognizer.supportsOnDeviceRecognition
            if usingOnDevice {
                request.requiresOnDeviceRecognition = true
            }
            recognitionRequest = request

            let inputNode = audioEngine.inputNode
            let recordingFormat = inputNode.outputFormat(forBus: 0)
            inputNode.removeTap(onBus: 0)
            var lastLevelTimestamp: CFTimeInterval = 0
            var peakInWindow: CGFloat = 0
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { [weak request] buffer, _ in
                request?.append(buffer)
                let sampleLevel = Self.levelFromBuffer(buffer)
                if sampleLevel > peakInWindow {
                    peakInWindow = sampleLevel
                }
                let now = CACurrentMediaTime()
                guard now - lastLevelTimestamp >= 0.045 else { return }
                lastLevelTimestamp = now
                let emitted = peakInWindow
                peakInWindow = 0
                callbacks.onLevel(emitted)
            }

            audioEngine.prepare()
            try audioEngine.start()

            var accumulator = MobileVoiceTranscriptAccumulator()
            recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
                guard let self else { return }
                self.queue.async { [weak self] in
                    guard let self, self.activeSessionID == sessionID else { return }
                    if let result {
                        let transcription = result.bestTranscription
                        let firstTimestamp = transcription.segments.first?.timestamp
                        let combined = accumulator.ingest(
                            text: transcription.formattedString,
                            firstSegmentTimestamp: firstTimestamp,
                            isFinal: result.isFinal
                        )
                        if !combined.isEmpty {
                            callbacks.onPartial(combined)
                        }
                        if result.isFinal {
                            callbacks.onFinal(combined)
                        }
                    }
                    if error != nil {
                        if usingOnDevice && accumulator.combinedText.isEmpty && self.audioEngine.isRunning {
                            // Fall back seamlessly if on-device recognition model fails to initialize.
                            self.preferOnDevice = false
                            self.startOnQueue(sessionID: sessionID, locale: locale, allowOnDevice: false, callbacks: callbacks)
                            return
                        }
                        callbacks.onFinal(accumulator.combinedText)
                    }
                }
            }
        } catch {
            tearDownRecognition(cancelTask: true)
            scheduleSessionDeactivation()
            callbacks.onFinal("")
        }
    }

    private func activateSessionIfNeeded() throws {
        guard !isSessionActive else { return }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default, options: [.duckOthers])
        try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
        try session.setActive(true, options: [])
        isSessionActive = true
    }

    private func stopEngineOnly() {
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.inputNode.removeTap(onBus: 0)
    }

    private func tearDownRecognition(cancelTask: Bool) {
        stopEngineOnly()
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        if cancelTask {
            recognitionTask?.cancel()
        } else {
            recognitionTask?.finish()
        }
        recognitionTask = nil
    }

    private func scheduleSessionDeactivation() {
        deactivateWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.deactivateSessionNow()
        }
        deactivateWorkItem = item
        queue.asyncAfter(deadline: .now() + 1.5, execute: item)
    }

    private func deactivateSessionNow() {
        deactivateWorkItem?.cancel()
        deactivateWorkItem = nil
        guard isSessionActive else { return }
        isSessionActive = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private static func levelFromBuffer(_ buffer: AVAudioPCMBuffer) -> CGFloat {
        guard let channelData = buffer.floatChannelData?[0] else {
            return MobileVoiceStreaming.idleLevel
        }
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return MobileVoiceStreaming.idleLevel }
        var sum: Float = 0
        for i in 0..<frameCount {
            let sample = channelData[i]
            sum += sample * sample
        }
        let rms = sqrt(sum / Float(frameCount))
        return MobileVoiceStreaming.normalizedLevel(rms: rms)
    }
}

@MainActor
@Observable
final class MobileVoiceRecorder {
    private(set) var isRecording = false
    var isCancelling = false
    private(set) var transcript = ""
    private(set) var levels: [CGFloat] = MobileVoiceStreaming.initialLevels()
    var permissionAlertMessage: String?

    @ObservationIgnored private let pipeline = MobileVoiceAudioPipeline()
    @ObservationIgnored private let startFeedback = UIImpactFeedbackGenerator(style: .medium)
    @ObservationIgnored private let cancelZoneFeedback = UIImpactFeedbackGenerator(style: .rigid)
    @ObservationIgnored private let lightFeedback = UIImpactFeedbackGenerator(style: .light)
    @ObservationIgnored private let cancelFeedback = UINotificationFeedbackGenerator()
    @ObservationIgnored private var isStopping = false
    @ObservationIgnored private var sessionID = 0
    @ObservationIgnored private var hasFinalResult = false
    @ObservationIgnored private var finalResultContinuation: CheckedContinuation<String, Never>?

    func warmUp(locale: Locale) {
        startFeedback.prepare()
        pipeline.warmUp(locale: locale)
    }

    func prepareInteraction() {
        startFeedback.prepare()
    }

    func beginRecording(locale: Locale) {
        guard !isRecording, !isStopping else { return }
        permissionAlertMessage = nil

        if hasGrantedPermissionsSync() {
            startRecordingImmediately(locale: locale)
            return
        }

        sessionID += 1
        let pendingID = sessionID
        Task { @MainActor [weak self] in
            guard let self else { return }
            let granted = await self.requestMissingPermissions()
            guard granted, self.sessionID == pendingID, !self.isStopping else { return }
            self.startRecordingImmediately(locale: locale)
        }
    }

    func updateCancelling(_ cancelling: Bool) {
        guard isRecording, isCancelling != cancelling else { return }
        isCancelling = cancelling
        if cancelling {
            cancelZoneFeedback.impactOccurred(intensity: 0.85)
            cancelZoneFeedback.prepare()
        } else {
            lightFeedback.impactOccurred(intensity: 0.6)
            lightFeedback.prepare()
        }
    }

    func cancel(deactivateAudio: Bool = false) {
        let previousSession = sessionID
        sessionID += 1
        isStopping = false
        let wasRecording = isRecording
        isRecording = false
        isCancelling = false
        transcript = ""
        levels = MobileVoiceStreaming.initialLevels()
        resumeFinalContinuation(with: "")
        if deactivateAudio {
            pipeline.deactivateImmediately()
        } else {
            pipeline.stop(sessionID: previousSession, cancelTask: true)
        }
        if wasRecording {
            cancelFeedback.notificationOccurred(.warning)
        }
    }

    func finish() async -> String? {
        let activeID = sessionID
        guard isRecording else {
            cancel()
            return nil
        }
        if isCancelling {
            cancel()
            return nil
        }

        isStopping = true
        isRecording = false
        isCancelling = false
        levels = MobileVoiceStreaming.initialLevels()
        lightFeedback.impactOccurred()

        pipeline.finishInput(sessionID: activeID)
        let finalText = await waitForFinalTranscript(sessionID: activeID, timeoutNanoseconds: 300_000_000)
        pipeline.stop(sessionID: activeID, cancelTask: false)
        isStopping = false

        let trimmed = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        transcript = ""
        guard !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private func hasGrantedPermissionsSync() -> Bool {
        AVAudioApplication.shared.recordPermission == .granted
            && SFSpeechRecognizer.authorizationStatus() == .authorized
    }

    private func requestMissingPermissions() async -> Bool {
        let micGranted: Bool
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            micGranted = true
        case .denied:
            micGranted = false
        case .undetermined:
            micGranted = await AVAudioApplication.requestRecordPermission()
        @unknown default:
            micGranted = false
        }
        guard micGranted else {
            permissionAlertMessage = "请在系统设置中允许 Friday 使用麦克风。"
            return false
        }

        let speechGranted: Bool
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            speechGranted = true
        case .denied, .restricted:
            speechGranted = false
        case .notDetermined:
            speechGranted = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status == .authorized)
                }
            }
        @unknown default:
            speechGranted = false
        }
        guard speechGranted else {
            permissionAlertMessage = "请在系统设置中允许 Friday 使用语音识别。"
            return false
        }
        return true
    }

    private func startRecordingImmediately(locale: Locale) {
        sessionID += 1
        let activeID = sessionID
        hasFinalResult = false
        transcript = ""
        isCancelling = false
        levels = MobileVoiceStreaming.initialLevels()
        isRecording = true

        // Immediate tactile feedback on the exact press threshold frame.
        startFeedback.impactOccurred()
        cancelZoneFeedback.prepare()
        lightFeedback.prepare()
        cancelFeedback.prepare()

        let callbacks = MobileVoiceAudioPipeline.Callbacks(
            onLevel: { [weak self] level in
                Task { @MainActor [weak self] in
                    guard let self, self.sessionID == activeID, self.isRecording else { return }
                    self.levels = MobileVoiceStreaming.appendingLevel(level, to: self.levels)
                }
            },
            onPartial: { [weak self] text in
                Task { @MainActor [weak self] in
                    guard let self, self.sessionID == activeID, self.isRecording || self.isStopping else { return }
                    if !text.isEmpty {
                        self.transcript = text
                    }
                }
            },
            onFinal: { [weak self] text in
                Task { @MainActor [weak self] in
                    guard let self, self.sessionID == activeID else { return }
                    self.hasFinalResult = true
                    let resolved = text.isEmpty ? self.transcript : text
                    if !resolved.isEmpty {
                        self.transcript = resolved
                    }
                    self.resumeFinalContinuation(with: resolved)
                }
            },
            onUnavailable: { [weak self] message in
                Task { @MainActor [weak self] in
                    guard let self, self.sessionID == activeID else { return }
                    self.cancel()
                    self.permissionAlertMessage = message
                }
            }
        )

        pipeline.start(sessionID: activeID, locale: locale, callbacks: callbacks)
    }

    private func waitForFinalTranscript(sessionID activeID: Int, timeoutNanoseconds: UInt64) async -> String {
        if hasFinalResult { return transcript }
        return await withCheckedContinuation { continuation in
            finalResultContinuation = continuation
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                guard let self, self.sessionID == activeID else { return }
                self.resumeFinalContinuation(with: self.transcript)
            }
        }
    }

    private func resumeFinalContinuation(with text: String) {
        guard let continuation = finalResultContinuation else { return }
        finalResultContinuation = nil
        continuation.resume(returning: text)
    }
}

/// Full-width bottom frosted mist overlay presented above the TabView while holding to speak.
/// The ambient veil is permanently pinned to the physical bottom edge of the screen; the prompt and
/// dot-to-bar waveform stay locked over the composer centerline while live transcript grows smoothly upward.
struct MobileVoiceRecordingOverlay: View {
    let transcript: String
    let levels: [CGFloat]
    let isCancelling: Bool
    var hasVerticalBar: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var isDark: Bool {
        switch FridayPalette.shared.appearance {
        case .light: false
        case .dark, .midnight: true
        case .system: colorScheme == .dark
        }
    }

    private var trimmedTranscript: String {
        transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let smoothMaskStops: [Gradient.Stop] = (0...12).map { index in
        let t = Double(index) / 12.0
        // Smoothstep ramp across top 32%, then solid mist through the lower 68% so prompt & tab bar have zero bleed-through.
        let progress = min(1.0, t / 0.32)
        let alpha = progress * progress * (3 - 2 * progress)
        return .init(color: .black.opacity(alpha), location: t)
    }

    /// Aligns the dot-to-bar waveform directly over the original composer capsule centerline.
    private var waveformBottomInset: CGFloat {
        hasVerticalBar ? 26 : 74
    }

    /// Top breathing space above the prompt / transcript so the gradient mist softly dissolves chat text above.
    private var topMistHeadroom: CGFloat {
        trimmedTranscript.isEmpty ? 96 : 112
    }

    var body: some View {
        VStack(spacing: 22) {
            if !trimmedTranscript.isEmpty {
                Text(verbatim: trimmedTranscript)
                    .font(.body)
                    .foregroundStyle(isCancelling ? Color.red.opacity(0.86) : Color.primary)
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .truncationMode(.head)
                    .frame(maxWidth: 520)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 28)
                    .transition(.opacity)
            }

            VStack(spacing: 26) {
                Text(friday: isCancelling ? "松手取消" : "松手发送，上滑取消")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(
                        isCancelling
                            ? Color.red
                            : (isDark ? Color.white.opacity(0.90) : Color.black.opacity(0.84))
                    )

                dotWaveform
            }
        }
        .padding(.top, topMistHeadroom)
        .padding(.bottom, waveformBottomInset)
        .frame(maxWidth: .infinity)
        .background {
            ambientVeil
                .ignoresSafeArea(edges: .bottom)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: trimmedTranscript.isEmpty)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isCancelling)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(friday: isCancelling ? "松手取消录音" : "正在录音，松手发送，上滑取消"))
    }

    private var ambientVeil: some View {
        ZStack {
            if reduceTransparency {
                Rectangle()
                    .fill(Color(uiColor: .systemBackground))
            } else {
                Rectangle().fill(.thickMaterial)
                LinearGradient(
                    colors: [
                        .clear,
                        isCancelling
                            ? Color.red.opacity(isDark ? 0.18 : 0.10)
                            : (isDark ? Color.black.opacity(0.32) : Color.white.opacity(0.42))
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
        .mask(
            LinearGradient(
                stops: Self.smoothMaskStops,
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    private var dotWaveform: some View {
        HStack(alignment: .center, spacing: 4) {
            ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
                let barHeight = 2.4 + level * 20.6
                Capsule()
                    .fill(
                        isCancelling
                            ? Color.red.opacity(0.86)
                            : (isDark ? Color.white.opacity(0.88) : Color.black.opacity(0.84))
                    )
                    .frame(width: 2.2, height: barHeight)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: barHeight)
            }
        }
        .frame(height: 24)
    }
}
#endif
