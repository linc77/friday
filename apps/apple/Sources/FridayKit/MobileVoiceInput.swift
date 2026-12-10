#if os(iOS)
import SwiftUI
import AVFoundation
import Speech
import Observation
import UIKit

@MainActor
@Observable
final class MobileVoiceRecorder {
    static let barCount = 26

    private(set) var isRecording = false
    var isCancelling = false
    private(set) var transcript = ""
    private(set) var levels: [CGFloat] = Array(repeating: 0.14, count: barCount)
    var errorMessage: String?

    @ObservationIgnored private let audioEngine = AVAudioEngine()
    @ObservationIgnored private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var recognitionTask: SFSpeechRecognitionTask?
    @ObservationIgnored private var speechRecognizer: SFSpeechRecognizer?
    @ObservationIgnored private var isStopping = false
    @ObservationIgnored private var finalResultContinuation: CheckedContinuation<String, Never>?
    @ObservationIgnored private var startSequence = 0

    func beginRecording(locale: Locale) {
        guard !isRecording, !isStopping else { return }
        errorMessage = nil
        startSequence += 1
        let seq = startSequence
        Task { @MainActor [weak self] in
            guard let self else { return }
            let granted = await self.ensurePermissions()
            guard granted, self.startSequence == seq, !self.isStopping else { return }
            self.startCapture(locale: locale)
        }
    }

    func updateCancelling(_ cancelling: Bool) {
        guard isRecording, isCancelling != cancelling else { return }
        isCancelling = cancelling
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    func cancel() {
        startSequence += 1
        isStopping = false
        let wasRecording = isRecording
        isRecording = false
        isCancelling = false
        transcript = ""
        resetLevels()
        resumeFinalContinuation(with: "")
        tearDownAudio(cancelTask: true)
        if wasRecording {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
    }

    func finish() async -> String? {
        startSequence += 1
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
        resetLevels()

        stopAudioInput()
        recognitionRequest?.endAudio()

        let finalText = await waitForFinalTranscript(timeoutNanoseconds: 450_000_000)
        tearDownAudio(cancelTask: false)
        isStopping = false

        let trimmed = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        transcript = ""
        guard !trimmed.isEmpty else {
            errorMessage = "没有听到清晰的声音，请重试。"
            return nil
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        return trimmed
    }

    private func ensurePermissions() async -> Bool {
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
            errorMessage = "请在系统设置中允许 Friday 使用麦克风。"
            return false
        }

        let speechStatus = SFSpeechRecognizer.authorizationStatus()
        let speechGranted: Bool
        switch speechStatus {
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
            errorMessage = "请在系统设置中允许 Friday 使用语音识别。"
            return false
        }
        return true
    }

    private func startCapture(locale: Locale) {
        tearDownAudio(cancelTask: true)
        transcript = ""
        isCancelling = false
        resetLevels()

        let preferredLocale = locale.identifier.lowercased().hasPrefix("en")
            ? Locale(identifier: "en-US")
            : Locale(identifier: "zh-CN")
        guard let recognizer = SFSpeechRecognizer(locale: preferredLocale) ?? SFSpeechRecognizer(),
              recognizer.isAvailable else {
            errorMessage = "当前设备语音识别暂不可用。"
            return
        }
        speechRecognizer = recognizer

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker])
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.addsPunctuation = true
            recognitionRequest = request

            let inputNode = audioEngine.inputNode
            let recordingFormat = inputNode.outputFormat(forBus: 0)
            inputNode.removeTap(onBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { [weak self, weak request] buffer, _ in
                request?.append(buffer)
                let power = Self.normalizedLevel(from: buffer)
                Task { @MainActor [weak self] in
                    self?.pushLevel(power)
                }
            }

            audioEngine.prepare()
            try audioEngine.start()

            recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let result {
                        let text = result.bestTranscription.formattedString
                        if !text.isEmpty {
                            self.transcript = text
                        }
                        if result.isFinal {
                            self.resumeFinalContinuation(with: self.transcript)
                        }
                    }
                    if error != nil {
                        self.resumeFinalContinuation(with: self.transcript)
                    }
                }
            }

            isRecording = true
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        } catch {
            tearDownAudio(cancelTask: true)
            errorMessage = "无法启动录音，请稍后重试。"
        }
    }

    private func waitForFinalTranscript(timeoutNanoseconds: UInt64) async -> String {
        guard recognitionTask != nil else { return transcript }
        return await withCheckedContinuation { continuation in
            finalResultContinuation = continuation
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                guard let self else { return }
                self.resumeFinalContinuation(with: self.transcript)
            }
        }
    }

    private func resumeFinalContinuation(with text: String) {
        guard let continuation = finalResultContinuation else { return }
        finalResultContinuation = nil
        continuation.resume(returning: text)
    }

    private func stopAudioInput() {
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.inputNode.removeTap(onBus: 0)
    }

    private func tearDownAudio(cancelTask: Bool) {
        stopAudioInput()
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        if cancelTask {
            recognitionTask?.cancel()
        } else {
            recognitionTask?.finish()
        }
        recognitionTask = nil
        speechRecognizer = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func resetLevels() {
        levels = Array(repeating: 0.14, count: Self.barCount)
    }

    private func pushLevel(_ raw: CGFloat) {
        guard isRecording else { return }
        var next = levels
        if next.count == Self.barCount {
            next.removeFirst()
        }
        let smoothed = max(0.12, min(1.0, raw))
        next.append(smoothed)
        levels = next
    }

    private nonisolated static func normalizedLevel(from buffer: AVAudioPCMBuffer) -> CGFloat {
        guard let channelData = buffer.floatChannelData?[0] else { return 0.14 }
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return 0.14 }
        var sum: Float = 0
        for i in 0..<frameCount {
            let sample = channelData[i]
            sum += sample * sample
        }
        let rms = sqrt(sum / Float(frameCount))
        let db = 20 * log10(max(rms, 0.000_01))
        // Map -52 dB ... -8 dB onto 0.12 ... 1.0 for responsive speech bars.
        let normalized = (db + 52) / 44
        return CGFloat(max(0.12, min(1.0, normalized)))
    }
}

/// Bottom translucent frosted overlay with live audio waveform shown while holding to speak.
struct MobileVoiceRecordingOverlay: View {
    let levels: [CGFloat]
    let isCancelling: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isDark: Bool {
        switch FridayPalette.shared.appearance {
        case .light: false
        case .dark, .midnight: true
        case .system: colorScheme == .dark
        }
    }

    private static let fadeMask = LinearGradient(
        stops: [
            .init(color: .clear, location: 0),
            .init(color: .black.opacity(0.65), location: 0.34),
            .init(color: .black, location: 0.65),
            .init(color: .black, location: 1)
        ],
        startPoint: .top,
        endPoint: .bottom
    )

    var body: some View {
        VStack(spacing: 20) {
            Spacer(minLength: 0)
            Text(friday: isCancelling ? "松手取消" : "松手发送，上滑取消")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(isCancelling ? Color.red : (isDark ? Color.white.opacity(0.86) : Color.black.opacity(0.74)))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isCancelling)

            waveformBars
                .padding(.bottom, 22)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 220)
        .background {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                LinearGradient(
                    colors: [
                        .clear,
                        isCancelling
                            ? Color.red.opacity(isDark ? 0.18 : 0.12)
                            : (isDark ? Color.black.opacity(0.32) : Color.white.opacity(0.45))
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .mask(Self.fadeMask)
            .ignoresSafeArea(edges: .bottom)
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(friday: isCancelling ? "松手取消录音" : "正在录音，松手发送，上滑取消"))
    }

    private var waveformBars: some View {
        HStack(alignment: .center, spacing: 3.5) {
            ForEach(Array(levels.enumerated()), id: \.offset) { index, level in
                let center = Double(levels.count - 1) / 2.0
                let distance = abs(Double(index) - center) / max(1, center)
                let envelope = CGFloat(max(0.35, 1.0 - distance * distance * 0.65))
                let barHeight = max(5, min(32, level * envelope * 32))
                Capsule()
                    .fill(isCancelling
                          ? Color.red.opacity(0.65)
                          : (isDark ? Color.white.opacity(0.75) : Color.black.opacity(0.55)))
                    .frame(width: 2.5, height: barHeight)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: barHeight)
            }
        }
        .frame(height: 36)
    }
}
#endif
