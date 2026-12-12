import Foundation
import CoreGraphics

@main
enum MobileVoiceStreamingTests {
    static func main() {
        // 1. Initial levels length and quiet dot floor
        let initial = MobileVoiceStreaming.initialLevels()
        precondition(initial.count == MobileVoiceStreaming.barCount)
        precondition(initial.allSatisfy { $0 == 0.0 })

        // 2. RMS to level normalization keeps quiet room noise at dot level (0.0) and lifts normal speech visibly
        let silence = MobileVoiceStreaming.normalizedLevel(rms: 0)
        let roomNoise = MobileVoiceStreaming.normalizedLevel(rms: 0.002) // ~ -54 dB -> dot
        let normalSpeech = MobileVoiceStreaming.normalizedLevel(rms: 0.02) // ~ -34 dB -> clear bar
        let loud = MobileVoiceStreaming.normalizedLevel(rms: 0.5) // ~ -6 dB -> full bar
        precondition(silence == 0.0)
        precondition(roomNoise == 0.0)
        precondition(normalSpeech > 0.45 && normalSpeech < 1.0)
        precondition(loud == 1.0)

        // 3. Rolling level window shifts right-to-left while preserving barCount
        let updated = MobileVoiceStreaming.appendingLevel(0.8, to: initial)
        precondition(updated.count == MobileVoiceStreaming.barCount)
        precondition(updated.first == 0.0)
        precondition(updated.last == 0.8)

        // 4. Streaming transcript accumulator preserves earlier phrases across on-device pause resets (timestamp jump)
        var acc = MobileVoiceTranscriptAccumulator()
        precondition(acc.ingest(text: "哈喽哈喽哈喽", firstSegmentTimestamp: 0.4) == "哈喽哈喽哈喽")
        precondition(acc.ingest(text: "   \n", firstSegmentTimestamp: nil) == "哈喽哈喽哈喽")
        precondition(acc.ingest(text: "哈喽哈喽哈喽，我来测试一下语音识别的功能", firstSegmentTimestamp: 0.4) == "哈喽哈喽哈喽，我来测试一下语音识别的功能")
        // Pause > 1s: Apple on-device recognizer resets formattedString with a new firstSegmentTimestamp
        let afterPause = acc.ingest(text: "好吧，我", firstSegmentTimestamp: 4.8)
        precondition(afterPause == "哈喽哈喽哈喽，我来测试一下语音识别的功能，好吧，我")
        let continued = acc.ingest(text: "好吧，我来测试一下", firstSegmentTimestamp: 4.8, isFinal: true)
        precondition(continued == "哈喽哈喽哈喽，我来测试一下语音识别的功能，好吧，我来测试一下")

        // 5. Fallback heuristic also preserves earlier phrases when timestamps are missing
        var fallbackAcc = MobileVoiceTranscriptAccumulator()
        _ = fallbackAcc.ingest(text: "先帮我查一下今天的日程安排")
        let resumed = fallbackAcc.ingest(text: "然后再发消息")
        precondition(resumed == "先帮我查一下今天的日程安排，然后再发消息")

        // 6. English segment joining uses a space instead of a Chinese comma
        var enAcc = MobileVoiceTranscriptAccumulator()
        _ = enAcc.ingest(text: "Hello there", firstSegmentTimestamp: 0.2)
        let enMerged = enAcc.ingest(text: "check the weather", firstSegmentTimestamp: 3.1)
        precondition(enMerged == "Hello there check the weather")

        // 7. Preferred locale mapping
        precondition(MobileVoiceStreaming.preferredLocale(for: Locale(identifier: "en_US")).identifier == "en-US")
        precondition(MobileVoiceStreaming.preferredLocale(for: Locale(identifier: "zh_Hans_CN")).identifier == "zh-CN")

        print("MobileVoiceStreamingTests passed")
    }
}
