import SwiftUI
import AVFoundation

@MainActor
final class Recorder: ObservableObject {
    enum Phase { case idle, recording, paused, denied, failed }
    @Published var phase: Phase = .idle
    @Published var time: Double = 0
    @Published var levels: [CGFloat] = Array(repeating: 0, count: 48)
    @Published var marks: [Double] = []

    private(set) var id = UUID()
    private(set) var url: URL?
    private(set) var startDate = Date()
    private var rec: AVAudioRecorder?
    private var timer: Timer?
    private var observer: NSObjectProtocol?

    func start(in dir: URL) async {
        guard phase == .idle else { return }
        let ok: Bool
        if #available(iOS 17.0, *) { ok = await AVAudioApplication.requestRecordPermission() } else {
            ok = await withCheckedContinuation { c in
                AVAudioSession.sharedInstance().requestRecordPermission { c.resume(returning: $0) }
            }
        }
        guard ok else { phase = .denied; return }
        do {
            let s = AVAudioSession.sharedInstance()
            try s.setCategory(.record, mode: .default)
            try s.setActive(true)
            let u = dir.appendingPathComponent("\(id.uuidString).caf")
            // Ghi thô để lỡ app bị tắt đột ngột vẫn có cơ hội cứu; xong mới nén lại.
            let r = try AVAudioRecorder(url: u, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 24_000, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
            ])
            r.isMeteringEnabled = true
            guard r.record() else { phase = .failed; return }
            rec = r; url = u; startDate = Date(); phase = .recording
        } catch { phase = .failed; return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        observer = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let type = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap { AVAudioSession.InterruptionType(rawValue: $0) }
            Task { @MainActor in
                guard let self else { return }
                // Có cuộc gọi: tạm dừng; gọi xong thì ghi tiếp.
                if type == .began, self.phase == .recording { self.rec?.pause(); self.phase = .paused; self.interrupted = true }
                if type == .ended, self.interrupted { self.interrupted = false; self.resume() }
            }
        }
    }
    private var interrupted = false

    private func tick() {
        guard phase == .recording, let r = rec else { return }
        time = r.currentTime
        r.updateMeters()
        let v = max(0, (r.averagePower(forChannel: 0) + 50) / 50)
        levels.removeFirst()
        levels.append(CGFloat(min(1, v)))
    }

    func pause() { rec?.pause(); phase = .paused }
    func resume() {
        try? AVAudioSession.sharedInstance().setActive(true)
        if rec?.record() == true { phase = .recording }
    }
    func mark() { marks.append(time) }

    func stop() {
        timer?.invalidate(); timer = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        rec?.stop(); rec = nil
        phase = .idle
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

struct RecordView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @StateObject private var rec = Recorder()
    @State private var title = Store.defaultTitle()
    @State private var subject = ""
    @State private var confirmDrop = false
    @FocusState private var typing: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 22) {
                VStack(spacing: 0) {
                    TextField("Tên bài", text: $title).font(.title3.weight(.semibold)).padding(14)
                    Divider().padding(.leading, 14)
                    HStack {
                        TextField("Môn học (không bắt buộc)", text: $subject)
                        if !store.subjects.isEmpty {
                            Menu {
                                ForEach(store.subjects, id: \.self) { s in Button(s) { subject = s } }
                            } label: { Image(systemName: "chevron.up.chevron.down") }
                            .accessibilityLabel("Chọn môn đã có")
                        }
                    }
                    .padding(14)
                }
                .focused($typing)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))

                Picker("Ngôn ngữ", selection: $store.lang) {
                    ForEach(Lang.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)

                Spacer(minLength: 0)
                switch rec.phase {
                case .denied:
                    notice("Chưa có quyền micro", "Bật Micro cho Ghi Bài trong Cài đặt của iPhone rồi quay lại.", settings: true)
                case .failed:
                    notice("Không ghi âm được", "Có thể app khác đang dùng micro hoặc máy hết dung lượng. Đóng lại rồi thử lần nữa.", settings: false)
                default: meter
                }
                Spacer(minLength: 0)
                if rec.phase != .denied && rec.phase != .failed { controls }
            }
            .padding(20)
            .background(Color(.systemGroupedBackground).ignoresSafeArea().onTapGesture { typing = false })
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Huỷ") { if rec.url == nil { dismiss() } else { confirmDrop = true } }
                        .confirmationDialog("Bỏ bản ghi này?", isPresented: $confirmDrop, titleVisibility: .visible) {
                            Button("Bỏ bản ghi", role: .destructive) {
                                rec.stop()
                                if let u = rec.url { try? FileManager.default.removeItem(at: u) }
                                dismiss()
                            }
                        }
                }
            }
        }
        .interactiveDismissDisabled()
        .task { await rec.start(in: store.pending) }
    }

    private var meter: some View {
        VStack(spacing: 18) {
            Text(Segmenter.clock(rec.time))
                .font(.system(size: 64, weight: .light, design: .rounded)).monospacedDigit()
            HStack(spacing: 3) {
                ForEach(rec.levels.indices, id: \.self) { k in
                    Capsule().fill(rec.phase == .recording ? Color.red : Color.secondary.opacity(0.4))
                        .frame(height: 4 + rec.levels[k] * 70)
                }
            }
            .frame(height: 78)
            .accessibilityHidden(true)
            Text(rec.phase == .paused ? "Đang tạm dừng" : "Tắt màn hình vẫn ghi tiếp")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var controls: some View {
        HStack(spacing: 36) {
            round("bookmark.fill", rec.marks.isEmpty ? "Đánh dấu" : "Đã đánh dấu \(rec.marks.count)") {
                rec.mark()
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            }
            .disabled(rec.phase != .recording)
            Button { save() } label: {
                RoundedRectangle(cornerRadius: 9).fill(.white).frame(width: 30, height: 30)
                    .frame(width: 84, height: 84).background(.red, in: Circle())
            }
            .accessibilityLabel("Dừng và lưu")
            .disabled(rec.url == nil)
            round(rec.phase == .paused ? "play.fill" : "pause.fill", rec.phase == .paused ? "Ghi tiếp" : "Tạm dừng") {
                rec.phase == .paused ? rec.resume() : rec.pause()
            }
            .disabled(rec.url == nil)
        }
    }

    private func round(_ icon: String, _ text: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            VStack(spacing: 8) {
                Image(systemName: icon).font(.title3).frame(width: 56, height: 56).glassBackground(Circle())
                Text(text).font(.caption).lineLimit(1).fixedSize()
            }
            .frame(width: 80)
        }
        .foregroundStyle(.primary)
    }

    private func notice(_ t: String, _ d: String, settings: Bool) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "mic.slash").font(.largeTitle).foregroundStyle(.secondary)
            Text(t).font(.headline)
            Text(d).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if settings {
                Button("Mở Cài đặt") {
                    if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
                }.glassButton()
            }
        }
    }

    private func save() {
        rec.stop()
        guard let u = rec.url else { return }
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let (id, marks, date) = (rec.id, rec.marks, rec.startDate)
        let sub = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { await store.finish(raw: u, id: id, title: t.isEmpty ? Store.defaultTitle(date) : t, subject: sub, marks: marks, date: date) }
        dismiss()
    }
}
