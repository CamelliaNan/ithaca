import Foundation

/// 把几个文件打成一个 zip（DOCX、ePub 都是 zip 包）。文件名按 UTF-8 存。
/// 文字类的用 DEFLATE 压缩（系统自带的 zlib 算法就是原始 DEFLATE），图片这种本来就压过的直接存；
/// ePub 要求 mimetype 是第一个文件、不压缩。
public struct ZipWriter {
    private struct Entry {
        var path: String
        var data: Data
        var compress: Bool
    }

    private var entries: [Entry] = []

    public init() {}

    public mutating func add(_ path: String, _ data: Data, compress: Bool = true) {
        entries.append(Entry(path: path, data: data, compress: compress))
    }

    public mutating func add(_ path: String, _ text: String, compress: Bool = true) {
        add(path, Data(text.utf8), compress: compress)
    }

    public var paths: [String] { entries.map(\.path) }

    /// 打好的 zip。
    public func archive(date: Date = Date()) -> Data {
        let (time, day) = Self.dosDateTime(date)
        var out = Data()
        var central = Data()
        for e in entries {
            let crc = CRC32.checksum(e.data)
            var method: UInt16 = 0
            var body = e.data
            if e.compress, !e.data.isEmpty,
               let deflated = try? (e.data as NSData).compressed(using: .zlib) as Data, deflated.count < e.data.count {
                method = 8
                body = deflated
            }
            let name = Data(e.path.utf8)
            let offset = UInt32(out.count)
            // 本地文件头
            out.append(le32: 0x0403_4b50)
            out.append(le16: 20)               // 解压要的版本
            out.append(le16: 0x0800)           // 文件名是 UTF-8
            out.append(le16: method)
            out.append(le16: time)
            out.append(le16: day)
            out.append(le32: crc)
            out.append(le32: UInt32(body.count))
            out.append(le32: UInt32(e.data.count))
            out.append(le16: UInt16(name.count))
            out.append(le16: 0)
            out.append(name)
            out.append(body)
            // 中央目录里的这一项
            central.append(le32: 0x0201_4b50)
            central.append(le16: 20)           // 谁做的
            central.append(le16: 20)
            central.append(le16: 0x0800)
            central.append(le16: method)
            central.append(le16: time)
            central.append(le16: day)
            central.append(le32: crc)
            central.append(le32: UInt32(body.count))
            central.append(le32: UInt32(e.data.count))
            central.append(le16: UInt16(name.count))
            central.append(le16: 0)            // 扩展字段
            central.append(le16: 0)            // 注释
            central.append(le16: 0)            // 磁盘号
            central.append(le16: 0)            // 内部属性
            central.append(le32: 0)            // 外部属性
            central.append(le32: offset)
            central.append(name)
        }
        let centralOffset = UInt32(out.count)
        out.append(central)
        // 中央目录结尾
        out.append(le32: 0x0605_4b50)
        out.append(le16: 0)
        out.append(le16: 0)
        out.append(le16: UInt16(entries.count))
        out.append(le16: UInt16(entries.count))
        out.append(le32: UInt32(central.count))
        out.append(le32: centralOffset)
        out.append(le16: 0)
        return out
    }

    /// zip 里的时间是 DOS 格式（本地时间，精确到 2 秒）。
    static func dosDateTime(_ date: Date) -> (time: UInt16, date: UInt16) {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, c.year ?? 1980)
        let time = UInt16((c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | (c.second ?? 0) / 2)
        let day = UInt16((year - 1980) << 9 | (c.month ?? 1) << 5 | (c.day ?? 1))
        return (time, day)
    }
}

/// 解开 zip（从 zip 导入项目用）：读中央目录，认「不压缩」和 DEFLATE 两种，每个文件对一遍 CRC。
/// 访达「压缩」打的包也认（大小写在中央目录里，本地头里是 0 也没关系）；ZIP64（单个文件 4 GB 以上）不认。
/// 文件名先按 UTF-8 读，读不出来按 GB18030（Windows 中文系统打的包）。
public enum ZipReader {
    public struct Entry: Sendable {
        /// 包里的路径（目录以 / 结尾）
        public var path: String
        public var data: Data
        public var isDirectory: Bool { path.hasSuffix("/") }
    }

    public enum Failure: Error, Equatable {
        case notZip
        case unsupported(String)
        case corrupt(String)
    }

    public static func entries(_ data: Data) throws -> [Entry] {
        let bytes = [UInt8](data)
        func le16(_ i: Int) throws -> Int {
            guard i >= 0, i + 2 <= bytes.count else { throw Failure.corrupt("越界") }
            return Int(bytes[i]) | Int(bytes[i + 1]) << 8
        }
        func le32(_ i: Int) throws -> Int { try le16(i) | le16(i + 2) << 16 }

        // 中央目录结尾：从文件末尾往前找（后面可能跟着最多 64K 的注释）
        guard bytes.count >= 22 else { throw Failure.notZip }
        var end = -1
        var i = bytes.count - 22
        while i >= max(0, bytes.count - 22 - 0xFFFF) {
            if bytes[i] == 0x50, bytes[i + 1] == 0x4B, bytes[i + 2] == 0x05, bytes[i + 3] == 0x06 { end = i; break }
            i -= 1
        }
        guard end >= 0 else { throw Failure.notZip }
        let count = try le16(end + 10)
        var p = try le32(end + 16)
        guard p != 0xFFFF_FFFF, count != 0xFFFF else { throw Failure.unsupported("ZIP64") }

        var result: [Entry] = []
        for _ in 0..<count {
            guard try le32(p) == 0x0201_4B50 else { throw Failure.corrupt("中央目录") }
            let flags = try le16(p + 8)
            let method = try le16(p + 10)
            let crc = UInt32(try le32(p + 16))
            let packed = try le32(p + 20)
            let size = try le32(p + 24)
            let nameLength = try le16(p + 28)
            let next = try p + 46 + nameLength + le16(p + 30) + le16(p + 32)
            let local = try le32(p + 42)
            guard packed != 0xFFFF_FFFF, size != 0xFFFF_FFFF, local != 0xFFFF_FFFF else { throw Failure.unsupported("ZIP64") }
            guard p + 46 + nameLength <= bytes.count else { throw Failure.corrupt("文件名") }
            let nameBytes = Data(bytes[(p + 46)..<(p + 46 + nameLength)])
            let path = (flags & 0x800 != 0 ? String(data: nameBytes, encoding: .utf8) : nil)
                ?? String(data: nameBytes, encoding: .utf8)
                ?? String(data: nameBytes, encoding: gb18030)
                ?? String(decoding: nameBytes, as: UTF8.self)
            guard flags & 0x1 == 0 else { throw Failure.unsupported("加了密码的 zip") }

            guard try le32(local) == 0x0403_4B50 else { throw Failure.corrupt("本地头 \(path)") }
            let start = try local + 30 + le16(local + 26) + le16(local + 28)
            guard start + packed <= bytes.count else { throw Failure.corrupt("\(path) 不完整") }
            let body = Data(bytes[start..<(start + packed)])
            let content: Data
            switch method {
            case 0: content = body
            case 8:
                guard size > 0 else { content = Data(); break }
                guard let inflated = try? (body as NSData).decompressed(using: .zlib) as Data else { throw Failure.corrupt("\(path) 解不开") }
                content = inflated
            default: throw Failure.unsupported("压缩方式 \(method)")
            }
            guard content.count == size, CRC32.checksum(content) == crc else { throw Failure.corrupt("\(path) 校验不对") }
            result.append(Entry(path: path, data: content))
            p = next
        }
        return result
    }

    private static let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
}

/// zip 用的 CRC-32（和 zlib 的一样）。
enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func checksum(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for b in bytes { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        }
        return c ^ 0xFFFF_FFFF
    }
}

private extension Data {
    mutating func append(le16 v: UInt16) {
        append(contentsOf: [UInt8(v & 0xFF), UInt8(v >> 8)])
    }

    mutating func append(le32 v: UInt32) {
        append(contentsOf: [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8(v >> 24)])
    }
}
