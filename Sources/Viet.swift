import Foundation
import AVFoundation

/// Nhận dạng tiếng Việt ngay trên máy bằng mô hình Zipformer gói sẵn trong app (sherpa-onnx).
enum Viet {
    static let chunkSeconds = 20.0

    static func run(_ i: EngineInput) async throws -> (segments: [Segment], name: String) {
        let job = Task.detached(priority: .userInitiated) { try await work(i) }
        return try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
    }

    private static func work(_ i: EngineInput) async throws -> (segments: [Segment], name: String) {
        await i.status("Đang mở bộ nhận dạng…")
        let rec = try Recognizer(vocab: i.vocab)
        await i.status("Đang chuyển thành chữ…")
        let file = try AVAudioFile(forReading: i.url)
        let sr = file.processingFormat.sampleRate
        var pos: AVAudioFramePosition = 0
        var words: [Word] = []
        var last: [Segment] = []
        while pos < file.length {
            try Task.checkCancellation()
            let want = AVAudioFrameCount(min(Double(file.length - pos), sr * chunkSeconds))
            guard let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: want) else {
                throw TranscribeError(msg: "Máy thiếu bộ nhớ để đọc âm thanh.")
            }
            file.framePosition = pos
            try file.read(into: buf, frameCount: want)
            if buf.frameLength == 0 { break }
            if let cut = pauseCut(buf, sr) { buf.frameLength = cut }
            else if pos + AVAudioFramePosition(buf.frameLength) < file.length { buf.frameLength = Legacy.quietCut(buf, sr) }
            let offset = Double(pos) / sr
            if let x = level(buf) {
                words += rec.decode(x, sr).map { Word(text: $0.text, start: $0.start + offset, end: $0.end + offset) }
            }
            pos += AVAudioFramePosition(buf.frameLength)
            // Giữ id của các câu không đổi để danh sách không bị giật khi chữ hiện dần.
            var segs = Segmenter.sentences(words)
            for k in segs.indices where k < last.count && last[k].start == segs[k].start { segs[k].id = last[k].id }
            last = segs
            await i.partial(segs)
        }
        return (last, "Trên máy (mô hình tiếng Việt)")
    }

    /// Cắt ngay giữa quãng nghỉ đầu tiên (từ 0,35 giây). Để nhiều câu cách nhau trong một khúc thì mô hình hay nuốt chữ cuối câu.
    private static func pauseCut(_ b: AVAudioPCMBuffer, _ sr: Double) -> AVAudioFrameCount? {
        guard let d = b.floatChannelData?[0] else { return nil }
        let f = Int(sr / 50), n = Int(b.frameLength) / f
        guard n > 75 else { return nil }
        let db = (0..<n).map { k -> Float in
            var e: Float = 0
            for j in (k * f)..<((k + 1) * f) { e += d[j] * d[j] }
            return 10 * log10(e / Float(f) + 1e-9)
        }
        let soft = (0..<n).map { k in (db[max(0, k - 1)] + db[k] + db[min(n - 1, k + 1)]) / 3 }
        let sorted = soft.sorted()
        let lo = sorted[n / 10], hi = sorted[n * 95 / 100]
        let limit = lo + max(3, 0.25 * (hi - lo))
        var k = 0
        while k < n {
            guard soft[k] < limit else { k += 1; continue }
            var j = k
            while j < n && soft[j] < limit { j += 1 }
            if j - k >= 17 && k > 50 { return AVAudioFrameCount((k + j) / 2 * f) }
            k = j
        }
        return nil
    }

    /// Trộn về một kênh và nâng tiếng nhỏ lên mức vừa nghe; nil nếu hoàn toàn im lặng.
    private static func level(_ b: AVAudioPCMBuffer) -> [Float]? {
        guard let d = b.floatChannelData else { return nil }
        let n = Int(b.frameLength), ch = Int(b.format.channelCount)
        var x = [Float](repeating: 0, count: n)
        for c in 0..<ch { for k in 0..<n { x[k] += d[c][k] / Float(ch) } }
        let rms = (x.reduce(0) { $0 + $1 * $1 } / Float(max(1, n))).squareRoot()
        guard rms > 0.0001 else { return nil }
        let g = min(30, 0.1 / rms)
        for k in 0..<n { x[k] = max(-1, min(1, x[k] * g)) }
        return x
    }

    private final class Recognizer {
        private let ptr: OpaquePointer
        private let hot: String

        init(vocab: [String]) throws {
            func path(_ n: String) throws -> UnsafeMutablePointer<CChar> {
                guard let u = Bundle.main.url(forResource: n, withExtension: nil, subdirectory: "Model"),
                      let p = strdup(u.path) else { throw TranscribeError(msg: "Thiếu tệp nhận dạng \(n) trong app.") }
                return p
            }
            // Mô hình chỉ biết chữ cái, từ có số hay ký hiệu thì bỏ qua.
            hot = vocab.map { $0.uppercased(with: Locale(identifier: "vi_VN")).precomposedStringWithCanonicalMapping }
                .filter { w in !w.isEmpty && w.unicodeScalars.allSatisfy { CharacterSet.letters.contains($0) || $0 == " " } }
                .joined(separator: "/")
            let enc = try path("encoder.onnx"), dec = try path("decoder.onnx"), joi = try path("joiner.onnx")
            let tok = try path("tokens.txt"), bpe = try path("bpe.vocab")
            let cpu = strdup("cpu")!, beam = strdup("modified_beam_search")!, unit = strdup("bpe")!
            defer { [enc, dec, joi, tok, bpe, cpu, beam, unit].forEach { free($0) } }
            var c = SherpaOnnxOfflineRecognizerConfig()
            c.feat_config.sample_rate = 16_000
            c.feat_config.feature_dim = 80
            c.model_config.transducer.encoder = UnsafePointer(enc)
            c.model_config.transducer.decoder = UnsafePointer(dec)
            c.model_config.transducer.joiner = UnsafePointer(joi)
            c.model_config.tokens = UnsafePointer(tok)
            c.model_config.bpe_vocab = UnsafePointer(bpe)
            c.model_config.modeling_unit = UnsafePointer(unit)
            c.model_config.provider = UnsafePointer(cpu)
            c.model_config.num_threads = 2
            c.decoding_method = UnsafePointer(beam)
            c.max_active_paths = 8
            c.hotwords_score = 2
            c.blank_penalty = 1 // bớt bỏ sót chữ
            guard let p = SherpaOnnxCreateOfflineRecognizer(&c) else {
                throw TranscribeError(msg: "Không mở được bộ nhận dạng tiếng Việt.")
            }
            ptr = p
        }

        deinit { SherpaOnnxDestroyOfflineRecognizer(ptr) }

        func decode(_ x: [Float], _ sr: Double) -> [Word] {
            guard let s = hot.isEmpty ? SherpaOnnxCreateOfflineStream(ptr)
                                      : SherpaOnnxCreateOfflineStreamWithHotwords(ptr, hot) else { return [] }
            defer { SherpaOnnxDestroyOfflineStream(s) }
            SherpaOnnxAcceptWaveformOffline(s, Int32(sr), x, Int32(x.count))
            SherpaOnnxDecodeOfflineStream(ptr, s)
            guard let r = SherpaOnnxGetOfflineStreamResult(s) else { return [] }
            defer { SherpaOnnxDestroyOfflineRecognizerResult(r) }
            let n = Int(r.pointee.count)
            guard n > 0, let toks = r.pointee.tokens_arr, let times = r.pointee.timestamps else { return [] }
            let vi = Locale(identifier: "vi_VN")
            var out: [Word] = []
            for k in 0..<n {
                guard let p = toks[k] else { continue }
                let t = String(cString: p).replacingOccurrences(of: "▁", with: " ").lowercased(with: vi)
                let at = Double(times[k])
                if t.hasPrefix(" ") || out.isEmpty {
                    out.append(Word(text: t.hasPrefix(" ") ? t : " " + t, start: at, end: at + 0.25))
                } else {
                    out[out.count - 1].text += t
                    out[out.count - 1].end = at + 0.25
                }
            }
            // Gặp đoạn chỉ có tiếng ồn, mô hình hay chèn một chữ "ừ" hoặc "ừm".
            if out.count == 1, ["ừ", "ừm"].contains(out[0].text.trimmingCharacters(in: .whitespaces)) { return [] }
            return out
        }
    }
}
