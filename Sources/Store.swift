import SwiftUI
import AVFoundation

struct Note: Codable, Identifiable, Hashable {
    enum State: String, Codable { case idle, done, failed }
    var id = UUID()
    var title: String
    var subject = ""
    var date = Date()
    var duration: Double = 0
    var lang: Lang = .vi
    var segments: [Segment] = []
    var marks: [Double] = []
    var state: State = .idle
    var message = ""
    var engine = ""
    // Để tuỳ chọn thì các bài lưu từ bản cũ vẫn mở được.
    var summary: String?
    var backup: [Segment]?
    var backupEngine: String?

    var plain: String { Segmenter.paragraphs(segments) }
    var timed: String { segments.map { "[\(Segmenter.clock($0.start))] \($0.text)" }.joined(separator: "\n") }
}

enum Work { case transcribe, listen, fix, summary }

struct Job: Equatable {
    var id: UUID
    var fraction: Double
    var status: String
}

func vnFold(_ s: String) -> String {
    s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "vi_VN"))
        .replacingOccurrences(of: "đ", with: "d").replacingOccurrences(of: "Đ", with: "d")
}

@MainActor
final class Store: ObservableObject {
    @Published private(set) var notes: [Note] = []
    @Published private(set) var job: Job?
    @Published private(set) var queue: [UUID] = []
    @Published var importing = false
    @Published var alert: String?

    @AppStorage("lang") var lang: Lang = .vi
    @AppStorage("auto") var auto = true
    @AppStorage("localOnly") var localOnly = false
    @AppStorage("vocab") var vocab = ""

    @Published var geminiKey = KeyStore.load()

    private var task: Task<Void, Never>?
    private var works: [UUID: Work] = [:]
    let dir: URL
    let pending: URL

    init() {
        let fm = FileManager.default
        dir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Notes")
        pending = dir.appendingPathComponent("pending")
        try? fm.createDirectory(at: pending, withIntermediateDirectories: true)
        let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        notes = files.filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(Note.self, from: Data(contentsOf: $0)) }
            .sorted { $0.date > $1.date }
        recover()
    }

    func audioURL(_ id: UUID) -> URL { dir.appendingPathComponent("\(id.uuidString).m4a") }
    private func jsonURL(_ id: UUID) -> URL { dir.appendingPathComponent("\(id.uuidString).json") }
    func note(_ id: UUID) -> Note? { notes.first { $0.id == id } }
    var subjects: [String] { Array(Set(notes.map(\.subject).filter { !$0.isEmpty })).sorted() }
    var totalSize: Int64 {
        notes.reduce(0) { $0 + Int64((try? audioURL($1.id).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    // MARK: Sửa dữ liệu

    func update(_ id: UUID, _ change: (inout Note) -> Void) {
        guard let k = notes.firstIndex(where: { $0.id == id }) else { return }
        change(&notes[k])
        save(notes[k])
    }

    private func save(_ n: Note) {
        do { try JSONEncoder().encode(n).write(to: jsonURL(n.id), options: .atomic) } catch {
            alert = "Không lưu được bản ghi: \(error.localizedDescription)"
        }
    }

    private func add(_ n: Note) {
        notes.insert(n, at: 0)
        notes.sort { $0.date > $1.date }
        save(n)
        if auto { transcribe(n.id) }
    }

    func delete(_ id: UUID) {
        cancel(id)
        notes.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: audioURL(id))
        try? FileManager.default.removeItem(at: jsonURL(id))
    }

    // MARK: Thêm bản ghi

    static func defaultTitle(_ d: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "dd/MM HH:mm"
        return "Bài giảng " + f.string(from: d)
    }

    /// Nén bản ghi thô thành m4a; chỉ xoá bản thô khi bản nén đọc được và đủ dài.
    func finish(raw: URL, id: UUID, title: String, subject: String, marks: [Double], date: Date) async {
        importing = true
        defer { importing = false }
        let dst = audioURL(id)
        do {
            let dur = try await Task.detached(priority: .userInitiated) { () -> Double in
                let d = try AudioTools.compress(raw, to: dst)
                try? FileManager.default.removeItem(at: raw)
                return d
            }.value
            add(Note(id: id, title: title, subject: subject, date: date, duration: dur, lang: lang, marks: marks))
        } catch {
            try? FileManager.default.removeItem(at: dst)
            alert = "Chưa lưu được bản ghi, app sẽ thử lại lần mở sau. (\(error.localizedDescription))"
        }
    }

    /// App bị tắt giữa chừng: cứu các bản ghi thô còn sót.
    private func recover() {
        let fm = FileManager.default
        let left = ((try? fm.contentsOfDirectory(at: pending, includingPropertiesForKeys: [.creationDateKey])) ?? [])
            .filter { $0.pathExtension == "caf" }
        guard !left.isEmpty else { return }
        Task {
            for u in left {
                let id = UUID(uuidString: u.deletingPathExtension().lastPathComponent) ?? UUID()
                if note(id) != nil { try? fm.removeItem(at: u); continue }
                guard let f = try? AVAudioFile(forReading: u), f.length > 0 else { continue }
                let d = (try? u.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
                await finish(raw: u, id: id, title: Store.defaultTitle(d) + " (khôi phục)", subject: "", marks: [], date: d)
            }
        }
    }

    func importFile(_ src: URL) async {
        importing = true
        defer {
            importing = false
            // Bản chép tạm do iOS đưa vào, nhập xong thì dọn.
            if src.path.contains("Inbox/") { try? FileManager.default.removeItem(at: src) }
        }
        let id = UUID(), dst = audioURL(id)
        do {
            let dur = try await Task.detached(priority: .userInitiated) { try await AudioTools.importAudio(src, to: dst) }.value
            add(Note(id: id, title: src.deletingPathExtension().lastPathComponent, duration: dur, lang: lang))
        } catch {
            try? FileManager.default.removeItem(at: dst)
            alert = "Không nhập được “\(src.lastPathComponent)”: \(error.localizedDescription)"
        }
    }

    // MARK: Chuyển thành chữ (lần lượt từng bài)

    func setKey(_ s: String) {
        let k = s.trimmingCharacters(in: .whitespacesAndNewlines)
        geminiKey = k
        if !KeyStore.save(k) { alert = "Máy không lưu được API key. Key chỉ dùng được tới khi đóng app." }
    }

    /// Đổi qua lại giữa bản chữ hiện tại và bản trước đó.
    func swapBackup(_ id: UUID) {
        update(id) { n in
            guard let b = n.backup else { return }
            let e = n.backupEngine ?? ""
            n.backup = n.segments; n.backupEngine = n.engine
            n.segments = b; n.engine = e; n.state = .done; n.message = ""
        }
    }

    func transcribe(_ id: UUID, _ work: Work = .transcribe) {
        guard job?.id != id, !queue.contains(id) else { return }
        works[id] = work
        queue.append(id)
        next()
    }

    func cancel(_ id: UUID) {
        queue.removeAll { $0 == id }
        if job?.id == id { task?.cancel() }
    }

    private func next() {
        guard task == nil, let id = queue.first else { return }
        queue.removeFirst()
        guard let n = note(id) else { next(); return }
        job = Job(id: id, fraction: 0, status: "Đang chuẩn bị…")
        let words = vocab.components(separatedBy: CharacterSet(charactersIn: ",\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let old = n.segments
        let input = EngineInput(
            url: audioURL(id), lang: n.lang, vocab: words, onDeviceOnly: localOnly,
            status: { [weak self] s in self?.job?.status = s },
            partial: { [weak self] segs in
                guard let self, self.job?.id == id else { return }
                self.job?.fraction = min(1, (segs.last?.end ?? 0) / max(1, n.duration))
                if let k = self.notes.firstIndex(where: { $0.id == id }) { self.notes[k].segments = segs }
            })
        UIApplication.shared.isIdleTimerDisabled = true
        let work = works.removeValue(forKey: id) ?? .transcribe
        let ai = Gemini(key: geminiKey)
        let bg = UIApplication.shared.beginBackgroundTask(withName: "transcribe")
        task = Task {
            do {
                if work == .summary {
                    let s = try await ai.summary(n.plain, title: n.title, status: input.status)
                    update(id) { $0.summary = s }
                } else {
                let r: (segments: [Segment], name: String)
                switch work {
                case .listen: r = (try await ai.listen(input, title: n.title, total: n.duration), "Gemini nghe lại")
                case .fix: r = (try await ai.fix(old, title: n.title, vocab: words, status: input.status), n.engine + " · Gemini sửa chữ")
                default: r = try await Engine.run(input)
                }
                if work == .listen, r.segments.isEmpty, !old.isEmpty { throw TranscribeError(msg: "Gemini không nghe thấy lời nào nên app giữ nguyên bản chữ cũ.") }
                update(id) {
                    if !old.isEmpty { $0.backup = old; $0.backupEngine = n.engine }
                    $0.segments = r.segments; $0.engine = r.name; $0.state = .done
                    $0.message = r.segments.isEmpty ? "Không nghe thấy tiếng nói nào trong bản ghi." : ""
                }
                }
            } catch is CancellationError {
                update(id) { $0.segments = old }
            } catch {
                if !old.isEmpty && work != .transcribe { alert = error.localizedDescription }
                update(id) {
                    // Bài đã có chữ từ trước thì giữ bản cũ; chưa có thì giữ phần vừa nhận được.
                    if !old.isEmpty { $0.segments = old }
                    // Việc phụ của AI lỗi thì bài vẫn dùng bình thường, chỉ báo lỗi.
                    if old.isEmpty || work == .transcribe { $0.state = .failed; $0.message = error.localizedDescription }
                }
            }
            UIApplication.shared.isIdleTimerDisabled = false
            if bg != .invalid { UIApplication.shared.endBackgroundTask(bg) }
            job = nil; task = nil
            next()
        }
    }
}

enum AudioTools {
    static func compress(_ src: URL, to dst: URL) throws -> Double {
        let input = try AVAudioFile(forReading: src)
        let f = input.processingFormat
        guard input.length > 0 else { throw TranscribeError(msg: "bản ghi trống") }
        do {
            let out = try AVAudioFile(forWriting: dst, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: f.sampleRate,
                AVNumberOfChannelsKey: f.channelCount, AVEncoderBitRateKey: 48_000
            ], commonFormat: f.commonFormat, interleaved: f.isInterleaved)
            guard let buf = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 32_768) else {
                throw TranscribeError(msg: "thiếu bộ nhớ")
            }
            while input.framePosition < input.length {
                try input.read(into: buf)
                if buf.frameLength == 0 { break }
                try out.write(from: buf)
            }
        }
        let want = Double(input.length) / f.sampleRate
        let check = try AVAudioFile(forReading: dst)
        let got = Double(check.length) / check.processingFormat.sampleRate
        guard got > want - 1 else { throw TranscribeError(msg: "bản nén bị thiếu") }
        return want
    }

    static func importAudio(_ src: URL, to dst: URL) async throws -> Double {
        let scoped = src.startAccessingSecurityScopedResource()
        defer { if scoped { src.stopAccessingSecurityScopedResource() } }
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension(src.pathExtension)
        var nsErr: NSError?, copyErr: Error?
        NSFileCoordinator().coordinate(readingItemAt: src, options: [], error: &nsErr) { u in
            do { try FileManager.default.copyItem(at: u, to: tmp) } catch { copyErr = error }
        }
        if let e = nsErr ?? copyErr { throw e }
        defer { try? FileManager.default.removeItem(at: tmp) }
        let asset = AVURLAsset(url: tmp)
        guard let ex = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw TranscribeError(msg: "định dạng này không hỗ trợ")
        }
        ex.outputURL = dst
        ex.outputFileType = .m4a
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            ex.exportAsynchronously { c.resume() }
        }
        guard ex.status == .completed else { throw ex.error ?? TranscribeError(msg: "tệp không có âm thanh") }
        return try await AVURLAsset(url: dst).load(.duration).seconds
    }
}
