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
                let old = #"{"title":"cũ","id":"\#(UUID())","date":0,"duration":1,"lang":"vi-VN","segments":[],"marks":[],"state":"done","message":"","engine":"","subject":""}"#
                _ = try JSONDecoder().decode(Note.self, from: Data(old.utf8))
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
