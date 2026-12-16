#if targetEnvironment(simulator)
import Foundation
import AVFoundation

/// Chỉ có trong bản giả lập lúc build: ghi → nén → chuyển chữ một tệp thật rồi in kết quả.
enum SelfTest {
    static func runIfAsked() {
        guard let p = ProcessInfo.processInfo.environment["GHIBAI_SELFTEST"] else { return }
        Task.detached {
            let out = URL(fileURLWithPath: p + ".json")
            do {
                let m4a = FileManager.default.temporaryDirectory.appendingPathComponent("t.m4a")
                try? FileManager.default.removeItem(at: m4a)
                let dur = try AudioTools.compress(URL(fileURLWithPath: p), to: m4a)
                let t0 = Date()
                let r = try await Engine.run(EngineInput(url: m4a, lang: .vi, vocab: ["cốt thép", "TCVN 5574"],
                                                         onDeviceOnly: true, status: { _ in }, partial: { _ in }))
                let old = #"{"title":"cũ","id":"\#(UUID())","date":0,"duration":1,"lang":"vi-VN","segments":[],"marks":[],"state":"done","message":"","engine":"","subject":""}"#
                _ = try JSONDecoder().decode(Note.self, from: Data(old.utf8))
                // File nhập từ ngoài: đủ kiểu tần số và số kênh.
                for (rate, ch) in [(48_000.0, 2), (48_000.0, 1), (44_100.0, 2), (16_000.0, 1)] {
                    let a = FileManager.default.temporaryDirectory.appendingPathComponent("a.caf")
                    let b = FileManager.default.temporaryDirectory.appendingPathComponent("b.m4a")
                    for u in [a, b] { try? FileManager.default.removeItem(at: u) }
                    let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(ch))!
                    do {
                        let w = try AVAudioFile(forWriting: a, settings: fmt.settings)
                        let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(rate * 27))!
                        buf.frameLength = buf.frameCapacity
                        for c in 0..<ch { for k in 0..<Int(buf.frameLength) { buf.floatChannelData![c][k] = 0.3 * sin(Float(k) * 0.05) } }
                        try w.write(from: buf)
                    }
                    let src = try AVAudioFile(forReading: a)
                    let end = try Gemini.slice(src, from: 0, to: b)
                    let got = try AVAudioFile(forReading: b)
                    let sec = Double(got.length) / got.processingFormat.sampleRate
                    guard end == src.length, abs(sec - 27) < 0.3, got.processingFormat.channelCount == 1 else {
                        throw TranscribeError(msg: "cắt khúc sai: \(rate) \(ch) \(sec)")
                    }
                }
                let ai = Gemini(key: "thu", base: URL(string: "http://127.0.0.1:8765/v1beta/models/")!)
                let heard = try await ai.listen(EngineInput(url: m4a, lang: .vi, vocab: [], onDeviceOnly: false, status: { _ in }, partial: { _ in }),
                                                title: "Thử", total: dur)
                let fixed = try await ai.fix(r.segments, title: "Thử", vocab: [], status: { _ in })
                let sum = try await ai.summary("abc", title: "Thử", status: { _ in })
                let kept = KeyStore.save("k1") && KeyStore.load() == "k1" && KeyStore.save("") && KeyStore.load() == ""
                let d: [String: Any] = ["heard": heard.map { [$0.start, $0.end] }, "fixed": fixed.map(\.text), "sum": sum, "key": kept, "engine": r.name, "audio": dur, "took": Date().timeIntervalSince(t0),
                                        "segments": r.segments.map { ["s": $0.start, "e": $0.end, "t": $0.text] as [String: Any] }]
                try JSONSerialization.data(withJSONObject: d).write(to: out)
            } catch {
                try? "{\"error\":\"\(error)\"}".write(to: out, atomically: true, encoding: .utf8)
            }
            exit(0)
        }
    }
}
#endif
