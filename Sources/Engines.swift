import Foundation
import AVFoundation
import Speech

enum Lang: String, CaseIterable, Codable, Identifiable {
    case vi = "vi-VN", en = "en-US"
    var id: String { rawValue }
    var title: String { self == .vi ? "Tiếng Việt" : "Tiếng Anh" }
    var locale: Locale { Locale(identifier: rawValue) }
}

struct TranscribeError: LocalizedError {
    let msg: String
    var errorDescription: String? { msg }
}

struct EngineInput {
    let url: URL
    let lang: Lang
    let vocab: [String]
    let onDeviceOnly: Bool
    let status: @MainActor (String) -> Void
    /// Danh sách câu đã có tính tới lúc này.
    let partial: @MainActor ([Segment]) -> Void
}

/// Tiếng Việt: mô hình gói sẵn trong app. Còn lại thử lần lượt: mô hình mới của iOS 26 → đọc chính tả trên máy → bộ nhận dạng cũ.
enum Engine {
    static func run(_ i: EngineInput) async throws -> (segments: [Segment], name: String) {
        var empty: String?
        if i.lang == .vi {
            do { return try await Viet.run(i) } catch {
                if Task.isCancelled { throw CancellationError() }
                // Mô hình trong app không mở được thì mới dùng của Apple.
            }
        }
        if #available(iOS 26.0, *) {
            for step in [Modern.general, Modern.dictation] {
                do {
                    if let r = try await step(i) {
                        if !r.segments.isEmpty { return r }
                        empty = r.name
                    }
                } catch {
                    if Task.isCancelled { throw CancellationError() }
                    // Không dùng được thì thử cách tiếp theo.
                }
                try Task.checkCancellation()
            }
        }
        do {
            return try await Legacy.run(i)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            if let empty { return ([], empty) }
            throw error
        }
    }
}

// MARK: - iOS 26+

@available(iOS 26.0, *)
enum Modern {
    typealias Output = (segments: [Segment], name: String)

    static func general(_ i: EngineInput) async throws -> Output? {
        guard SpeechTranscriber.isAvailable,
              let loc = await SpeechTranscriber.supportedLocale(equivalentTo: i.lang.locale) else { return nil }
        let t = SpeechTranscriber(locale: loc, transcriptionOptions: [], reportingOptions: [],
                                  attributeOptions: [.audioTimeRange])
        try await install(t, loc, i)
        let collector = Task {
            var all: [Segment] = []
            for try await r in t.results {
                all += Segmenter.make(words(r.text, r.range))
                let snap = all
                await i.partial(snap)
            }
            return all
        }
        return (try await analyze(i, t, collector), "Trên máy (mô hình mới)")
    }

    static func dictation(_ i: EngineInput) async throws -> Output? {
        guard let loc = await DictationTranscriber.supportedLocale(equivalentTo: i.lang.locale) else { return nil }
        let t = DictationTranscriber(locale: loc, contentHints: [.farField], transcriptionOptions: [.punctuation],
                                     reportingOptions: [], attributeOptions: [.audioTimeRange])
        try await install(t, loc, i)
        let collector = Task {
            var all: [Segment] = []
            for try await r in t.results {
                all += Segmenter.make(words(r.text, r.range))
                let snap = all
                await i.partial(snap)
            }
            return all
        }
        return (try await analyze(i, t, collector), "Trên máy (đọc chính tả)")
    }

    private static func install(_ m: any SpeechModule, _ loc: Locale, _ i: EngineInput) async throws {
        _ = try? await AssetInventory.reserve(locale: loc)
        if let req = try await AssetInventory.assetInstallationRequest(supporting: [m]) {
            await i.status("Đang tải gói ngôn ngữ (chỉ lần đầu)…")
            try await req.downloadAndInstall()
        }
        await i.status("Đang chuyển thành chữ…")
    }

    private static func analyze(_ i: EngineInput, _ m: any SpeechModule,
                                _ collector: Task<[Segment], Error>) async throws -> [Segment] {
        let analyzer = SpeechAnalyzer(modules: [m])
        if !i.vocab.isEmpty {
            let ctx = AnalysisContext()
            ctx.contextualStrings = [.general: i.vocab]
            try? await analyzer.setContext(ctx)
        }
        let file = try AVAudioFile(forReading: i.url)
        return try await withTaskCancellationHandler {
            do {
                if let last = try await analyzer.analyzeSequence(from: file) {
                    try await analyzer.finalizeAndFinish(through: last)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
                return try await collector.value
            } catch {
                collector.cancel()
                await analyzer.cancelAndFinishNow()
                throw error
            }
        } onCancel: {
            collector.cancel()
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    private static func words(_ text: AttributedString, _ range: CMTimeRange) -> [Word] {
        var end = range.start.seconds.isFinite ? range.start.seconds : 0
        return text.runs.map { run in
            let s = String(text[run.range].characters)
            if let r = run.audioTimeRange, r.start.seconds.isFinite, r.end.seconds.isFinite {
                end = r.end.seconds
                return Word(text: s, start: r.start.seconds, end: end)
            }
            return Word(text: s, start: end, end: end)
        }
    }
}

// MARK: - Bộ nhận dạng cũ: chia bài thành khúc ngắn, cắt ở chỗ im lặng

enum Legacy {
    static func run(_ i: EngineInput) async throws -> (segments: [Segment], name: String) {
        let auth = await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) }
        }
        guard auth == .authorized else {
            throw TranscribeError(msg: "Chưa có quyền Nhận dạng giọng nói. Vào Cài đặt › Ghi Bài để bật.")
        }
        guard let rec = SFSpeechRecognizer(locale: i.lang.locale) else {
            throw TranscribeError(msg: "Máy không hỗ trợ nhận dạng \(i.lang.title).")
        }
        let local = rec.supportsOnDeviceRecognition
        if !local && i.onDeviceOnly {
            throw TranscribeError(msg: "Máy này chưa nhận dạng \(i.lang.title) khi không có mạng. Tắt “Chỉ xử lý trên máy” trong Cài đặt để dùng máy chủ Apple.")
        }
        guard rec.isAvailable || local else {
            throw TranscribeError(msg: "Không kết nối được dịch vụ nhận dạng. Kiểm tra mạng rồi thử lại.")
        }
        await i.status(local ? "Đang chuyển thành chữ…" : "Đang chuyển thành chữ qua Apple…")

        let file = try AVAudioFile(forReading: i.url)
        let sr = file.processingFormat.sampleRate
        var pos: AVAudioFramePosition = 0
        var all: [Segment] = []
        while pos < file.length {
            try Task.checkCancellation()
            let want = AVAudioFrameCount(min(Double(file.length - pos), sr * 50))
            guard let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: want) else { break }
            file.framePosition = pos
            try file.read(into: buf, frameCount: want)
            if buf.frameLength == 0 { break }
            if pos + AVAudioFramePosition(buf.frameLength) < file.length { buf.frameLength = quietCut(buf, sr) }
            let offset = Double(pos) / sr
            var words: [Word] = []
            for attempt in 0..<2 {
                do { words = try await recognize(buf, rec, local, i.vocab); break } catch {
                    try Task.checkCancellation()
                    if attempt == 1 { throw error }
                    try await Task.sleep(nanoseconds: 1_500_000_000)
                }
            }
            all += Segmenter.make(words.map { Word(text: $0.text, start: $0.start + offset, end: $0.end + offset) })
            pos += AVAudioFramePosition(buf.frameLength)
            let snap = all
            await i.partial(snap)
        }
        return (all, local ? "Trên máy" : "Qua máy chủ Apple")
    }

    /// Tìm chỗ nhỏ tiếng nhất trong 8 giây cuối để không cắt giữa từ.
    static func quietCut(_ b: AVAudioPCMBuffer, _ sr: Double) -> AVAudioFrameCount {
        guard let d = b.floatChannelData?[0] else { return b.frameLength }
        let n = Int(b.frameLength), win = Int(sr * 0.25), from = max(win, n - Int(sr * 8))
        var best = n, low = Float.greatestFiniteMagnitude, p = from
        while p + win <= n {
            var e: Float = 0
            for k in stride(from: p, to: p + win, by: 4) { e += d[k] * d[k] }
            if e < low { low = e; best = p + win / 2 }
            p += win / 2
        }
        return AVAudioFrameCount(best)
    }

    /// Mọi truy cập đều trên luồng chính (hàng đợi mặc định của SFSpeechRecognizer).
    private final class Session: @unchecked Sendable {
        var task: SFSpeechRecognitionTask?
        var done: CheckedContinuation<[Word], Error>?
        var committed: [Word] = []
        var current: [Word] = []
        var cancelled = false

        func finish(_ e: Error?) {
            guard let c = done else { return }
            done = nil
            task?.cancel()
            if let e { c.resume(throwing: e) } else { c.resume(returning: committed + current) }
        }
    }

    private static func recognize(_ buf: AVAudioPCMBuffer, _ rec: SFSpeechRecognizer,
                                  _ local: Bool, _ vocab: [String]) async throws -> [Word] {
        let s = Session()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                DispatchQueue.main.async {
                    s.done = c
                    if s.cancelled { s.finish(CancellationError()); return }
                    let req = SFSpeechAudioBufferRecognitionRequest()
                    req.requiresOnDeviceRecognition = local
                    req.shouldReportPartialResults = true
                    req.addsPunctuation = true
                    req.taskHint = .dictation
                    req.contextualStrings = Array(vocab.prefix(100))
                    s.task = rec.recognitionTask(with: req) { r, e in
                        if let r {
                            let w = r.bestTranscription.segments.map {
                                Word(text: " " + $0.substring, start: $0.timestamp, end: $0.timestamp + $0.duration)
                            }
                            // Có máy bắt đầu lại từ đầu sau mỗi quãng nghỉ: giữ phần đã nhận.
                            // Kết quả tạm thường chưa có mốc giờ nên phải xét cả khi câu bỗng ngắn hẳn lại.
                            if let f = w.first, let l = s.current.last,
                               f.start > l.start || (w.count * 2 < s.current.count && f.text != s.current[0].text) {
                                s.committed += s.current
                            }
                            if !w.isEmpty { s.current = w }
                            if r.isFinal { s.finish(nil) }
                        } else if let e = e as NSError? {
                            let silent = e.domain == "kAFAssistantErrorDomain" && e.code == 1110
                            s.finish(silent ? nil : e)
                        }
                    }
                    req.append(buf)
                    req.endAudio()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 120) {
                        s.finish(TranscribeError(msg: "Nhận dạng quá lâu không phản hồi. Thử lại sau."))
                    }
                }
            }
        } onCancel: {
            DispatchQueue.main.async { s.cancelled = true; s.finish(CancellationError()) }
        }
    }
}
