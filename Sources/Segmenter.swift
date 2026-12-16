import Foundation

/// Một câu/đoạn trong bản ghi, có mốc giờ.
struct Segment: Codable, Identifiable, Hashable {
    var id = UUID()
    var start: Double
    var end: Double
    var text: String
}

/// Một từ (hoặc cụm) nhận dạng được. Giữ nguyên khoảng trắng đầu/cuối.
struct Word {
    var text: String
    var start: Double
    var end: Double
}

enum Segmenter {
    static let pause = 1.2
    static let maxWords = 45
    static let minWords = 6

    /// Gom từ thành câu: ngắt khi hết câu, khi người nói dừng lâu, hoặc khi đoạn quá dài.
    static func make(_ words: [Word]) -> [Segment] {
        var out: [Segment] = []
        var text = "", start = 0.0, end = 0.0, count = 0

        func flush() {
            let t = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            if !t.isEmpty { out.append(Segment(start: start, end: max(end, start), text: t)) }
            text = ""; count = 0
        }
        for w in words {
            let n = w.text.split(whereSeparator: { $0.isWhitespace }).count
            if count > 0, n > 0, w.start - end > pause || count >= maxWords { flush() }
            if count == 0 { start = w.start; end = w.start }
            text += w.text
            end = max(end, w.end)
            count += n
            if count >= minWords, let c = text.trimmingCharacters(in: .whitespacesAndNewlines).last,
               ".?!…".contains(c) { flush() }
        }
        flush()
        return out
    }

    /// Cho mô hình không có dấu câu: ngắt theo quãng nghỉ, viết hoa đầu câu và thêm dấu chấm.
    static func sentences(_ words: [Word]) -> [Segment] {
        var out: [Segment] = [], cur: [Word] = [], fresh = true

        func flush(_ full: Bool) {
            guard let a = cur.first, let z = cur.last else { return }
            var t = cur.map { $0.text.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
            if fresh { t = t.prefix(1).uppercased() + t.dropFirst() }
            if full { t += "." }
            out.append(Segment(start: a.start, end: z.end, text: t))
            fresh = full; cur = []
        }
        for w in words {
            if let z = cur.last {
                let gap = w.start - z.end
                if gap > pause || (gap > 0.6 && cur.count >= 4) { flush(true) }
                else if cur.count >= maxWords || (gap > 0.3 && cur.count >= 28) { flush(false) }
            }
            cur.append(w)
        }
        flush(true)
        return out
    }

    static func clock(_ t: Double) -> String {
        let s = Int(max(0, t.isFinite ? t : 0))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%02d:%02d", s / 60, s % 60)
    }

    static func srt(_ segs: [Segment]) -> String {
        func ts(_ t: Double) -> String {
            let ms = Int((max(0, t) * 1000).rounded())
            return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
        }
        return segs.enumerated()
            .map { "\($0 + 1)\n\(ts($1.start)) --> \(ts(max($1.end, $1.start + 0.5)))\n\($1.text)\n" }
            .joined(separator: "\n")
    }

    /// Các câu liền nhau thành đoạn văn; xuống dòng khi dừng lâu hoặc đoạn đã dài.
    static func paragraphs(_ segs: [Segment]) -> String {
        var out = "", len = 0, last: Segment?
        for s in segs {
            if let l = last {
                if s.start - l.end > 2.5 || len > 500 { out += "\n\n"; len = 0 } else { out += " " }
            }
            out += s.text; len += s.text.count; last = s
        }
        return out
    }
}
