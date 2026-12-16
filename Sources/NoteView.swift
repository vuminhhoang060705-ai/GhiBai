import SwiftUI
import AVFoundation

/// Tách riêng thời gian phát để danh sách câu không phải vẽ lại 10 lần mỗi giây.
@MainActor
final class Clock: ObservableObject { @Published var time: Double = 0 }

@MainActor
final class Player: ObservableObject {
    @Published var playing = false
    @Published var current: UUID?
    @Published var rate: Float = 1
    let clock = Clock()
    var segments: [Segment] = []
    private(set) var duration: Double = 0
    private var p: AVAudioPlayer?
    private var timer: Timer?

    func load(_ url: URL) {
        guard p == nil else { return }
        p = try? AVAudioPlayer(contentsOf: url)
        p?.enableRate = true
        p?.prepareToPlay()
        duration = p?.duration ?? 0
    }
    var ready: Bool { p != nil }

    func toggle() { playing ? pause() : play() }

    func play() {
        guard let p else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        p.rate = rate
        playing = p.play()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func pause() {
        p?.pause(); playing = false
        timer?.invalidate(); timer = nil
    }

    func seek(_ t: Double) {
        p?.currentTime = min(max(0, t), max(0, duration - 0.05))
        sync()
    }
    func skip(_ d: Double) { seek((p?.currentTime ?? 0) + d) }
    func setRate(_ r: Float) { rate = r; if playing { p?.rate = r } }

    private func tick() {
        guard let p else { return }
        if playing && !p.isPlaying { pause() }
        sync()
    }

    private func sync() {
        let t = p?.currentTime ?? 0
        clock.time = t
        let id = segments.last { $0.start <= t + 0.05 }?.id
        if id != current { current = id }
    }
}

struct ShareFile: Identifiable {
    let id = UUID()
    let url: URL
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

struct NoteView: View {
    let id: UUID
    @EnvironmentObject var store: Store
    @StateObject private var player = Player()
    @State private var query = ""
    @State private var reading = false
    @State private var share: ShareFile?
    @State private var editing: Segment?
    @State private var editText = ""
    @State private var replacing = false
    @State private var find = ""
    @State private var with = ""
    @State private var redo = false
    @State private var toast: String?

    var body: some View {
        if let n = store.note(id) { content(n) } else { Color.clear }
    }

    private var busy: Bool { store.job?.id == id || store.queue.contains(id) }

    private func content(_ n: Note) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header(n)
                    if reading {
                        Text(n.plain).font(.body).lineSpacing(6).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(filtered(n)) { row($0, n) }
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 20)
            }
            .onChange(of: player.current) { c in
                guard player.playing, !reading, query.isEmpty, let c else { return }
                withAnimation { proxy.scrollTo(c, anchor: .center) }
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(n.title).navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Tìm trong bài")
        .onChange(of: query) { if !$0.isEmpty { reading = false } }
        .safeAreaInset(edge: .bottom) { if player.ready { PlayerBar(player: player, clock: player.clock) } }
        .toolbar { ToolbarItem(placement: .navigationBarTrailing) { menu(n) } }
        .onAppear { player.load(store.audioURL(id)); player.segments = n.segments }
        .onChange(of: n.segments) { player.segments = $0 }
        .onDisappear { player.pause() }
        .sheet(item: $share) { ShareSheet(url: $0.url) }
        .sheet(item: $editing) { s in editor(s) }
        .alert("Thay từ hàng loạt", isPresented: $replacing) {
            TextField("Từ bị nghe nhầm", text: $find)
            TextField("Thay bằng", text: $with)
            Button("Thay") { replaceAll() }
            Button("Huỷ", role: .cancel) {}
        }
        .confirmationDialog("Chuyển lại sẽ thay toàn bộ chữ hiện có, kể cả phần bạn đã sửa.", isPresented: $redo, titleVisibility: .visible) {
            ForEach(Lang.allCases) { l in
                Button("Chuyển lại bằng \(l.title)") { start(l) }
            }
        }
        .overlay(alignment: .top) {
            if let toast {
                Text(toast).font(.subheadline.weight(.medium)).padding(.horizontal, 18).padding(.vertical, 10)
                    .glassBackground(Capsule()).padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
    }

    private func filtered(_ n: Note) -> [Segment] {
        let q = vnFold(query.trimmingCharacters(in: .whitespaces))
        return q.isEmpty ? n.segments : n.segments.filter { vnFold($0.text).contains(q) }
    }

    @ViewBuilder
    private func header(_ n: Note) -> some View {
        if !n.marks.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(n.marks, id: \.self) { m in
                        Button { player.seek(max(0, m - 5)); player.play() } label: {
                            Label(Segmenter.clock(m), systemImage: "bookmark.fill").font(.subheadline).monospacedDigit()
                        }
                        .buttonStyle(.bordered).buttonBorderShape(.capsule)
                    }
                }
            }
        }
        if let j = store.job, j.id == id {
            VStack(alignment: .leading, spacing: 8) {
                ProgressView(value: j.fraction) { Text(j.status).font(.subheadline) }
                HStack {
                    Text("Giữ app mở cho tới khi xong.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Dừng") { store.cancel(id) }.font(.subheadline)
                }
            }
            .card()
        } else if store.queue.contains(id) {
            HStack { ProgressView(); Text("Đang chờ bài trước xong…").foregroundStyle(.secondary) }.card()
        } else if n.state == .failed {
            VStack(alignment: .leading, spacing: 10) {
                Label("Chưa chuyển xong", systemImage: "exclamationmark.triangle").font(.headline).foregroundStyle(.orange)
                Text(n.message).font(.subheadline).foregroundStyle(.secondary)
                Button("Thử lại") { start(n.lang) }.glassButton()
            }
            .card()
        } else if n.segments.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(n.message.isEmpty ? "Bài này chưa được chuyển thành chữ." : n.message).foregroundStyle(.secondary)
                ForEach(Lang.allCases) { l in
                    Button("Chuyển thành chữ (\(l.title))") { start(l) }.glassButton(prominent: l == n.lang)
                }
            }
            .card()
        } else {
            Picker("Kiểu xem", selection: $reading) {
                Text("Theo mốc giờ").tag(false)
                Text("Đọc liền mạch").tag(true)
            }
            .pickerStyle(.segmented)
            if !n.engine.isEmpty {
                Text("\(n.lang.title) · \(n.engine)").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func row(_ s: Segment, _ n: Note) -> some View {
        let on = player.current == s.id
        return Button { player.seek(s.start); player.play() } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(Segmenter.clock(s.start)).font(.caption).monospacedDigit()
                    .foregroundStyle(on ? Color.red : Color.secondary).frame(minWidth: 46, alignment: .leading)
                Text(s.text).font(.body).foregroundStyle(.primary).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .background(on ? Color.red.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(s.id)
        .contextMenu {
            Button { editText = s.text; editing = s } label: { Label("Sửa chữ", systemImage: "pencil") }
            Button { UIPasteboard.general.string = s.text; say("Đã sao chép") } label: { Label("Sao chép", systemImage: "doc.on.doc") }
            Button(role: .destructive) {
                store.update(id) { $0.segments.removeAll { $0.id == s.id } }
            } label: { Label("Xoá câu này", systemImage: "trash") }
        }
    }

    private func editor(_ s: Segment) -> some View {
        NavigationStack {
            TextEditor(text: $editText).padding(12)
                .navigationTitle("Câu tại \(Segmenter.clock(s.start))").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Huỷ") { editing = nil } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Lưu") {
                            let t = editText.trimmingCharacters(in: .whitespacesAndNewlines)
                            store.update(id) {
                                if let k = $0.segments.firstIndex(where: { $0.id == s.id }), !t.isEmpty { $0.segments[k].text = t }
                            }
                            editing = nil
                        }
                    }
                }
        }
        .presentationDetents([.medium, .large])
    }

    private func menu(_ n: Note) -> some View {
        Menu {
            Section {
                Button { UIPasteboard.general.string = n.plain; say("Đã sao chép toàn bài") } label: { Label("Sao chép toàn bài", systemImage: "doc.on.doc") }
                Button {
                    UIPasteboard.general.string = "Đây là bản ghi bài giảng “\(n.title)”, chuyển tự động từ giọng nói nên có thể có từ nghe nhầm. Hãy tóm tắt các ý chính, liệt kê khái niệm và công thức quan trọng, và chỉ ra chỗ nào nghi nghe nhầm.\n\n\(n.plain)"
                    say("Đã chép, dán vào app AI để tóm tắt")
                } label: { Label("Chép kèm lời nhờ AI tóm tắt", systemImage: "sparkles") }
            }
            .disabled(n.segments.isEmpty)
            Section {
                Button { export(n, n.plain, "txt") } label: { Label("Xuất văn bản (.txt)", systemImage: "doc.text") }
                Button { export(n, n.timed, "txt", " (mốc giờ)") } label: { Label("Xuất kèm mốc giờ (.txt)", systemImage: "clock") }
                Button { export(n, Segmenter.srt(n.segments), "srt") } label: { Label("Xuất phụ đề (.srt)", systemImage: "captions.bubble") }
            }
            .disabled(n.segments.isEmpty)
            Section {
                Button { exportAudio(n) } label: { Label("Xuất âm thanh (.m4a)", systemImage: "waveform") }
            }
            Section {
                Button { find = ""; with = ""; replacing = true } label: { Label("Thay từ hàng loạt", systemImage: "arrow.left.arrow.right") }
                    .disabled(n.segments.isEmpty)
                Button { redo = true } label: { Label("Chuyển lại thành chữ", systemImage: "arrow.clockwise") }
            }
            .disabled(busy)
        } label: { Image(systemName: "ellipsis.circle") }
        .accessibilityLabel("Thêm")
    }

    private func start(_ l: Lang) {
        store.update(id) { $0.lang = l; $0.state = .idle; $0.message = "" }
        store.transcribe(id)
    }

    private func replaceAll() {
        let f = find.trimmingCharacters(in: .whitespaces)
        guard !f.isEmpty else { return }
        var hits = 0
        store.update(id) { n in
            for k in n.segments.indices {
                let t = n.segments[k].text.replacingOccurrences(of: f, with: with, options: .caseInsensitive)
                if t != n.segments[k].text { hits += 1; n.segments[k].text = t }
            }
        }
        say(hits == 0 ? "Không thấy từ này" : "Đã sửa \(hits) câu")
    }

    private func say(_ t: String) {
        withAnimation { toast = t }
        Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if toast == t { withAnimation { toast = nil } }
        }
    }

    private func outURL(_ n: Note, _ ext: String, _ suffix: String = "") -> URL {
        let safe = n.title.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>\n")).joined(separator: "-")
        return FileManager.default.temporaryDirectory.appendingPathComponent(safe + suffix).appendingPathExtension(ext)
    }

    private func export(_ n: Note, _ text: String, _ ext: String, _ suffix: String = "") {
        let u = outURL(n, ext, suffix)
        do { try text.write(to: u, atomically: true, encoding: .utf8); share = ShareFile(url: u) } catch {
            store.alert = error.localizedDescription
        }
    }

    private func exportAudio(_ n: Note) {
        let u = outURL(n, "m4a")
        try? FileManager.default.removeItem(at: u)
        do { try FileManager.default.copyItem(at: store.audioURL(id), to: u); share = ShareFile(url: u) } catch {
            store.alert = error.localizedDescription
        }
    }
}

private extension View {
    func card() -> some View {
        self.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

struct PlayerBar: View {
    @ObservedObject var player: Player
    @ObservedObject var clock: Clock
    @State private var drag: Double?
    private let rates: [Float] = [0.75, 1, 1.25, 1.5, 1.75, 2]

    private func label(_ r: Float) -> String { String(format: "%g×", r) }

    var body: some View {
        VStack(spacing: 6) {
            Slider(value: Binding(get: { drag ?? clock.time }, set: { drag = $0 }), in: 0...max(1, player.duration)) { editing in
                if !editing, let d = drag { player.seek(d); drag = nil }
            }
            .accessibilityLabel("Vị trí phát")
            HStack {
                Text(Segmenter.clock(drag ?? clock.time))
                Spacer()
                Text(Segmenter.clock(player.duration))
            }
            .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
            HStack {
                Menu {
                    ForEach(rates, id: \.self) { r in Button(label(r)) { player.setRate(r) } }
                } label: { Text(label(player.rate)).font(.subheadline.weight(.semibold)).frame(width: 56, height: 44) }
                Spacer()
                Button { player.skip(-10) } label: { Image(systemName: "gobackward.10").font(.title2).frame(width: 44, height: 44) }
                    .accessibilityLabel("Lùi 10 giây")
                Button { player.toggle() } label: {
                    Image(systemName: player.playing ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 46))
                }
                .padding(.horizontal, 10)
                .accessibilityLabel(player.playing ? "Tạm dừng" : "Phát")
                Button { player.skip(10) } label: { Image(systemName: "goforward.10").font(.title2).frame(width: 44, height: 44) }
                    .accessibilityLabel("Tới 10 giây")
                Spacer()
                Color.clear.frame(width: 56, height: 44)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .glassBackground(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .padding(.horizontal, 12).padding(.bottom, 6)
    }
}
