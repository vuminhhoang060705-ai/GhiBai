import SwiftUI
import UniformTypeIdentifiers

@main
struct GhiBaiApp: App {
    @StateObject private var store = Store()

    init() {
        #if targetEnvironment(simulator)
        SelfTest.runIfAsked()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environmentObject(store)
                .tint(.red)
                .onOpenURL { u in Task { await store.importFile(u) } }
        }
    }
}

func shows<T>(_ b: Binding<T?>) -> Binding<Bool> {
    Binding(get: { b.wrappedValue != nil }, set: { if !$0 { b.wrappedValue = nil } })
}

struct LibraryView: View {
    @EnvironmentObject var store: Store
    @State private var query = ""
    @State private var subject: String?
    @State private var recording = false
    @State private var picking = false
    @State private var settings = false
    @State private var renaming: Note?
    @State private var name = ""
    @State private var newSubject = ""
    @State private var deleting: Note?

    private var shown: [Note] {
        let q = vnFold(query.trimmingCharacters(in: .whitespaces))
        return store.notes.filter { n in
            (subject == nil || n.subject == subject) &&
            (q.isEmpty || vnFold(n.title).contains(q) || vnFold(n.subject).contains(q)
             || n.segments.contains { vnFold($0.text).contains(q) })
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if !store.subjects.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            chip("Tất cả", nil)
                            ForEach(store.subjects, id: \.self) { chip($0, $0) }
                        }
                        .padding(.horizontal, 20)
                    }
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
                if store.importing {
                    HStack(spacing: 12) { ProgressView(); Text("Đang lưu âm thanh…").foregroundStyle(.secondary) }
                }
                ForEach(shown) { n in
                    NavigationLink(value: n.id) { NoteRow(note: n, query: query) }
                        .swipeActions {
                            Button { deleting = n } label: { Label("Xoá", systemImage: "trash") }.tint(.red)
                            Button { edit(n) } label: { Label("Sửa", systemImage: "pencil") }.tint(.blue)
                        }
                        .contextMenu {
                            Button { edit(n) } label: { Label("Đổi tên, môn học", systemImage: "pencil") }
                            Button(role: .destructive) { deleting = n } label: { Label("Xoá", systemImage: "trash") }
                        }
                }
            }
            .listStyle(.insetGrouped)
            .overlay { if shown.isEmpty && !store.importing { empty } }
            .navigationTitle("Ghi Bài")
            .navigationDestination(for: UUID.self) { NoteView(id: $0) }
            .searchable(text: $query, prompt: "Tìm trong mọi bài giảng")
            .safeAreaInset(edge: .bottom) {
                Button { recording = true } label: {
                    Label("Ghi âm", systemImage: "mic.fill").font(.headline).padding(.horizontal, 22).padding(.vertical, 8)
                }
                .glassButton(prominent: true)
                .padding(.bottom, 8)
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { settings = true } label: { Image(systemName: "gearshape") }.accessibilityLabel("Cài đặt")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { picking = true } label: { Image(systemName: "square.and.arrow.down") }
                        .accessibilityLabel("Nhập file âm thanh")
                }
            }
            .sheet(isPresented: $picking) {
                DocumentPicker { urls in Task { for u in urls { await store.importFile(u) } } }
                    .ignoresSafeArea()
            }
            .fullScreenCover(isPresented: $recording) { RecordView() }
            .sheet(isPresented: $settings) { SettingsView() }
            .alert("Sửa thông tin", isPresented: shows($renaming)) {
                TextField("Tên bài", text: $name)
                TextField("Môn học", text: $newSubject)
                Button("Lưu") {
                    if let n = renaming {
                        store.update(n.id) {
                            let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !t.isEmpty { $0.title = t }
                            $0.subject = newSubject.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                        if let s = subject, !store.subjects.contains(s) { subject = nil }
                    }
                }
                Button("Huỷ", role: .cancel) {}
            }
            .confirmationDialog("Xoá “\(deleting?.title ?? "")”?",
                                isPresented: shows($deleting),
                                titleVisibility: .visible) {
                Button("Xoá cả âm thanh và chữ", role: .destructive) {
                    if let n = deleting { store.delete(n.id) }
                    if let s = subject, !store.subjects.contains(s) { subject = nil }
                }
            }
        }
        .alert("Có lỗi", isPresented: shows($store.alert)) {
            Button("OK") {}
        } message: { Text(store.alert ?? "") }
    }

    private func edit(_ n: Note) { name = n.title; newSubject = n.subject; renaming = n }

    private func chip(_ t: String, _ v: String?) -> some View {
        Button { subject = v } label: {
            Text(t).font(.subheadline.weight(.medium)).padding(.horizontal, 14).padding(.vertical, 8)
                .foregroundStyle(subject == v ? Color.white : Color.primary)
                .background(subject == v ? Color.red : Color(.secondarySystemGroupedBackground), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: store.notes.isEmpty ? "waveform" : "magnifyingglass").font(.system(size: 44)).foregroundStyle(.secondary)
            Text(store.notes.isEmpty ? "Chưa có bài nào" : "Không tìm thấy").font(.headline)
            if store.notes.isEmpty {
                Text("Bấm Ghi âm khi vào lớp, hoặc nhập file âm thanh, video có sẵn.")
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .padding(40)
    }
}

/// asCopy: iOS tự chép file vào app. Kiểu mở tại chỗ bị kẹt nút Mở khi app cài ngoài App Store.
struct DocumentPicker: UIViewControllerRepresentable {
    let onPick: ([URL]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let p = UIDocumentPickerViewController(forOpeningContentTypes: [.audio, .movie], asCopy: true)
        p.allowsMultipleSelection = true
        p.shouldShowFileExtensions = true
        p.delegate = context.coordinator
        return p
    }

    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        init(onPick: @escaping ([URL]) -> Void) { self.onPick = onPick }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }
    }
}

struct NoteRow: View {
    let note: Note
    let query: String
    @EnvironmentObject var store: Store

    private var snippet: String {
        let q = vnFold(query.trimmingCharacters(in: .whitespaces))
        if !q.isEmpty, let s = note.segments.first(where: { vnFold($0.text).contains(q) }) {
            return "[\(Segmenter.clock(s.start))] \(s.text)"
        }
        return note.segments.prefix(3).map(\.text).joined(separator: " ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(note.title).font(.headline).lineLimit(2)
            HStack(spacing: 6) {
                if !note.subject.isEmpty { Text(note.subject).foregroundStyle(.red) }
                Text(note.date, format: .dateTime.day().month().year())
                Text(Segmenter.clock(note.duration)).monospacedDigit()
            }
            .font(.caption).foregroundStyle(.secondary)
            if let j = store.job, j.id == note.id {
                ProgressView(value: j.fraction) { Text(j.status).font(.caption) }
            } else if store.queue.contains(note.id) {
                Text("Đang chờ chuyển chữ").font(.caption).foregroundStyle(.secondary)
            } else if note.state == .failed {
                Label("Chưa chuyển được chữ", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            } else if !snippet.isEmpty {
                Text(snippet).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(.vertical, 4)
    }
}

struct SettingsView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss

    @State private var key = ""

    static let building = ["bê tông cốt thép", "cốt thép đai", "cốt thép dọc", "mô men uốn", "lực cắt", "lực dọc", "ứng suất",
                           "biến dạng", "giới hạn chảy", "dầm chính", "dầm phụ", "gối tựa", "nhịp dầm", "ván khuôn", "cốp pha", "đà giáo",
                           "móng cọc", "móng băng", "đài cọc", "cọc khoan nhồi", "tường vây", "tải trọng", "tĩnh tải", "hoạt tải",
                           "tổ chức thi công", "tiến độ thi công", "mặt bằng thi công", "nghiệm thu", "dưỡng hộ", "mạch ngừng", "cần trục tháp"]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Ngôn ngữ mặc định", selection: $store.lang) { ForEach(Lang.allCases) { Text($0.title).tag($0) } }
                    Toggle("Tự chuyển thành chữ sau khi ghi", isOn: $store.auto)
                }
                Section {
                    Toggle("Chỉ xử lý trên máy", isOn: $store.localOnly)
                } footer: {
                    Text("Tiếng Việt chạy ngay trên iPhone, không cần mạng. Tiếng Anh dùng bộ nhận dạng của Apple; nếu máy không xử lý được tại chỗ thì âm thanh sẽ được gửi tới Apple. Bật mục này để không bao giờ gửi đi.")
                }
                Section {
                    SecureField("Dán API key", text: $key)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onSubmit { store.setKey(key) }
                    if key != store.geminiKey { Button("Lưu key") { store.setKey(key) } }
                    else if !key.isEmpty { Button("Xoá key", role: .destructive) { key = ""; store.setKey("") } }
                    Link("Lấy key miễn phí ở Google AI Studio", destination: URL(string: "https://aistudio.google.com/apikey")!)
                } header: { Text("Gemini") } footer: {
                    Text("Key chỉ lưu trong máy này. App chỉ gửi dữ liệu tới Google khi bạn bấm một nút Gemini trong bài. Với gói miễn phí, Google được dùng nội dung bạn gửi để cải thiện sản phẩm.")
                }
                Section {
                    TextField("bê tông cốt thép, mô men uốn, ván khuôn", text: $store.vocab, axis: .vertical).lineLimit(3...8)
                    Button("Thêm bộ từ ngành xây dựng") {
                        let have = Set(store.vocab.lowercased().components(separatedBy: CharacterSet(charactersIn: ",\n")).map { $0.trimmingCharacters(in: .whitespaces) })
                        let add = SettingsView.building.filter { !have.contains($0) }
                        store.vocab = ([store.vocab.trimmingCharacters(in: CharacterSet(charactersIn: ", \n"))] + add).filter { !$0.isEmpty }.joined(separator: ", ")
                    }
                } header: { Text("Từ chuyên ngành") } footer: {
                    Text("Ngăn cách bằng dấu phẩy, chỉ dùng chữ cái. App ưu tiên các từ này để giảm nghe nhầm.")
                }
                Section {
                    LabeledContent("Số bài", value: "\(store.notes.count)")
                    LabeledContent("Dung lượng âm thanh", value: ByteCountFormatter.string(fromByteCount: store.totalSize, countStyle: .file))
                    LabeledContent("Phiên bản", value: "Ghi Bài \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")")
                } footer: {
                    Text("Bản ghi chỉ nằm trong app. Xoá app là mất hết, nên hãy xuất các bài quan trọng ra ngoài.")
                }
            }
            .navigationTitle("Cài đặt").navigationBarTitleDisplayMode(.inline)
            .onAppear { key = store.geminiKey }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Xong") { if key != store.geminiKey { store.setKey(key) }; dismiss() } } }
        }
    }
}
