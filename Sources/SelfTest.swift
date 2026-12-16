#if targetEnvironment(simulator)
import Foundation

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
                let d: [String: Any] = ["engine": r.name, "audio": dur, "took": Date().timeIntervalSince(t0),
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
