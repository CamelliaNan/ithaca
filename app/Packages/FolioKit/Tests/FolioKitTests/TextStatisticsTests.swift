import Foundation
import Testing
@testable import FolioKit

@Suite("统计")
struct TextStatisticsTests {
    @Test func 字符不算标记和换行_链接只算显示的字() {
        let s = TextStatistics(markdown: "# 标题\n**加粗**的[链接](https://a.b)。")
        // 标题 + 加粗的链接。 = 2 + 6 = 8
        #expect(s.characters == 8)
    }

    @Test func 不含空格的字符() {
        #expect(TextStatistics(markdown: "a b  c").charactersWithoutSpaces == 3)
        #expect(TextStatistics(markdown: "a b  c").characters == 6)
    }

    @Test func 字数_汉字一个算一个_英文数字按词() {
        let s = TextStatistics(markdown: "她用 Fable 5.1 写了三句话。")
        // 她用写了三句话 = 7 个汉字；Fable、5、1 = 3 个词
        #expect(s.words == 10)
    }

    @Test func 字数不算标记() {
        #expect(TextStatistics(markdown: "## **你好** `code`").words == 3)
    }

    @Test func 段落是有字的行() {
        #expect(TextStatistics(markdown: "第一段\n\n第二段\n第三段\n").paragraphs == 3)
    }

    @Test func 句子按句末标点() {
        #expect(TextStatistics(markdown: "第一句。第二句！第三句？Fourth. Fifth").sentences == 5)
    }

    @Test func 标准页_每行60字每页30行() {
        let s = TextStatistics(markdown: String(repeating: "字", count: 61) + "\n" + "短")
        #expect(s.lines == 3)  // 61 字折成 2 行 + 1 行
        #expect(TextStatistics(markdown: String(repeating: "字\n", count: 31)).pages == 2)
    }

    @Test func 阅读时间_中速每秒4个字() {
        let s = TextStatistics(markdown: String(repeating: "字", count: 1756))
        #expect(s.readingTime(.medium) == 439)  // 7 分 19 秒（Ulysses 截图里的那篇）
        #expect(s.readingTime(.slow) == 585)
        #expect(s.readingTime(.fast) == 351)
        #expect(s.readingTime(.aloud) == 878)
    }

    @Test func 分隔线_三个减号算字符_四个以上不算_和Ulysses一样() {
        #expect(TextStatistics(markdown: "---").characters == 3)
        #expect(TextStatistics(markdown: "----").characters == 0)
        #expect(TextStatistics(markdown: "---").words == 0)
    }

    @Test func 表格只算格子里的字() {
        let s = TextStatistics(markdown: "| 甲 | 乙 |\n| --- | --- |")
        #expect(s.characters == 3)  // 甲 乙（中间一个空格）
        #expect(s.words == 2)
        #expect(s.paragraphs == 1)
    }

    @Test func 注释不算() {
        #expect(TextStatistics(markdown: "正文<!-- 批注 -->\n<!-- 整行批注 -->").words == 2)
    }

    @Test func 代码块里的字照算() {
        #expect(TextStatistics(markdown: "```\nlet a\n```").words == 2)
    }

    @Test func 目标进度() {
        let g = SheetGoal(target: 100, metric: .words, kind: .atLeast)
        #expect(TextStatistics(markdown: String(repeating: "字", count: 50)).progress(toward: g) == 0.5)
        #expect(TextStatistics(markdown: String(repeating: "字", count: 120)).progress(toward: g) == 1.2)
        #expect(TextStatistics(markdown: String(repeating: "字", count: 120)).goalState(g) == .reached)
        let most = SheetGoal(target: 100, metric: .words, kind: .atMost)
        #expect(TextStatistics(markdown: String(repeating: "字", count: 120)).goalState(most) == .exceeded)
        #expect(TextStatistics(markdown: String(repeating: "字", count: 80)).goalState(most) == .inProgress)
    }
}
