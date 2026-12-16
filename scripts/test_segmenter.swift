import Foundation

func check(_ ok: Bool, _ m: String) { print(ok ? "ok  " : "FAIL", m); if !ok { exit(1) } }
func words(_ s: String, at t: Double) -> [Word] {
    s.split(separator: " ").enumerated().map { Word(text: " " + $1, start: t + Double($0) * 0.3, end: t + Double($0) * 0.3 + 0.25) }
}
let a = Segmenter.make(words("Hôm nay chúng ta học bê tông cốt thép. Phần đầu là cấu tạo dầm chính.", at: 1))
check(a.count == 2, "ngắt theo dấu chấm")
check(a[0].text == "Hôm nay chúng ta học bê tông cốt thép.", "giữ nguyên chữ")
check(a[0].start == 1, "mốc giờ đầu")
let b = Segmenter.make(words("một hai ba", at: 0) + words("bốn năm sáu", at: 5))
check(b.count == 2 && b[1].start == 5, "ngắt khi dừng lâu")
let c = Segmenter.make(words(Array(repeating: "từ", count: 100).joined(separator: " "), at: 0))
check(c.count == 3, "ngắt khi quá dài")
check(c.map { $0.text.split(separator: " ").count }.reduce(0, +) == 100, "không mất từ")
check(Segmenter.make([]).isEmpty, "rỗng")
let e = Segmenter.sentences(words("đầu tiên là dầm chính", at: 0) + words("sau đó là cột", at: 2.5))
check(e.map(\.text) == ["Đầu tiên là dầm chính.", "Sau đó là cột."], "thêm hoa và dấu chấm")
let g = Segmenter.sentences(words(Array(repeating: "từ", count: 100).joined(separator: " "), at: 0))
check(g.map { $0.text.split(separator: " ").count }.reduce(0, +) == 100 && g.count == 3, "câu dài không mất từ")
check(Segmenter.clock(3725) == "1:02:05" && Segmenter.clock(65) == "01:05", "đồng hồ")
check(Segmenter.srt(b).contains("00:00:05,000 --> 00:00:05,850"), "srt")
check(Segmenter.paragraphs(b) == "một hai ba\n\nbốn năm sáu", "đoạn văn")
