import Foundation

/// 调试版的事件日志：追加写到 App 数据目录的 Documents/folio-debug.log（自测时从外面读）。正式版什么也不做。
enum DebugLog {
    static func write(_ line: String) {
        #if DEBUG
        guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let url = dir.appendingPathComponent("folio-debug.log")
        let entry = "\(Date().formatted(.iso8601)) \(line)\n"
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(Data(entry.utf8))
            try? h.close()
        } else {
            try? entry.write(to: url, atomically: true, encoding: .utf8)
        }
        #endif
    }
}
