import Foundation
import Testing
@testable import FolioKit

@Suite("打 zip 包")
struct ZipTests {
    @Test func CRC32和zlib一样() {
        #expect(CRC32.checksum(Data("123456789".utf8)) == 0xCBF4_3926)
        #expect(CRC32.checksum(Data()) == 0)
    }

    /// 用系统的 unzip 查包是好的；用 ditto（访达「归档实用工具」同一套）解开，每个文件一字不差、中文文件名不乱码。
    /// （/usr/bin/unzip 不认 UTF-8 文件名标记，中文名会解成乱码；DOCX / ePub 里的文件名都是英文，不受影响。）
    @Test func 系统unzip能解开_内容一样() throws {
        var zip = ZipWriter()
        let long = String(repeating: "她说：明天见。", count: 200)
        zip.add("mimetype", "application/epub+zip", compress: false)
        zip.add("OEBPS/第一章.xhtml", long)
        zip.add("media/空的.txt", Data())
        zip.add("media/图.bin", Data((0..<1000).map { UInt8($0 % 251) }), compress: false)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("folio-zip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("t.zip")
        try zip.archive().write(to: file)

        #expect(try run("/usr/bin/unzip", ["-tq", file.path]).contains("No errors"))
        let out = dir.appendingPathComponent("out")
        _ = try run("/usr/bin/ditto", ["-x", "-k", file.path, out.path])
        #expect(try String(contentsOf: out.appendingPathComponent("OEBPS/第一章.xhtml"), encoding: .utf8) == long)
        #expect(try Data(contentsOf: out.appendingPathComponent("media/空的.txt")).isEmpty)
        #expect(try Data(contentsOf: out.appendingPathComponent("media/图.bin")).count == 1000)
        #expect(try String(contentsOf: out.appendingPathComponent("mimetype"), encoding: .utf8) == "application/epub+zip")
    }

    @Test func mimetype在最前面_不压缩() {
        var zip = ZipWriter()
        zip.add("mimetype", "application/epub+zip", compress: false)
        zip.add("a.txt", String(repeating: "x", count: 500))
        let data = zip.archive()
        // 第一个文件头之后 30 字节是文件名，再往后就是原样的内容（ePub 阅读器靠这个认格式）
        let name = String(decoding: data[30..<38], as: UTF8.self)
        let body = String(decoding: data[38..<58], as: UTF8.self)
        #expect(name == "mimetype")
        #expect(body == "application/epub+zip")
    }

    private func run(_ tool: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        p.waitUntilExit()
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }
}
