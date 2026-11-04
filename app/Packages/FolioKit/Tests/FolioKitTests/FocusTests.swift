import Foundation
import Testing
@testable import FolioKit

@Suite("聚焦范围")
struct FocusTests {
    let text = "第一句。第二句！第三句\n下一段。"

    @Test func 当前段_就是光标所在的这一行() {
        #expect(FocusRange.paragraph(in: text, at: 5) == NSRange(location: 0, length: 11))
        #expect(FocusRange.paragraph(in: text, at: 13) == NSRange(location: 12, length: 4))
    }

    @Test func 当前句_按句末标点切_标点算在句子里() {
        #expect(FocusRange.sentence(in: text, at: 1) == NSRange(location: 0, length: 4))
        #expect(FocusRange.sentence(in: text, at: 5) == NSRange(location: 4, length: 4))
        #expect(FocusRange.sentence(in: text, at: 9) == NSRange(location: 8, length: 3))
    }

    @Test func 光标在文末也有范围() {
        #expect(FocusRange.paragraph(in: text, at: 16) == NSRange(location: 12, length: 4))
        #expect(FocusRange.paragraph(in: "", at: 0) == NSRange(location: 0, length: 0))
    }

    @Test func 英文句点后面是空格才算句末() {
        #expect(FocusRange.sentence(in: "It is 5.1 now. Next", at: 2) == NSRange(location: 0, length: 14))
    }
}
