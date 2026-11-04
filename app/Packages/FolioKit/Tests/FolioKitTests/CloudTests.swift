import Foundation
import Testing
@testable import FolioKit

/// iCloud 占位文件（还没下载到这台设备）：列表读取不等下载。要真的 iCloud 云盘，平时跳过。
/// 跑法：在 iCloud 云盘里放一个小文稿库，等它传上去，`brctl evict` 把里面的文件都退回云端，然后
/// `FOLIO_CLOUD_TEST=<那个文件夹> swift test --filter CloudTests`。跑完它会请求把文件下载回来。
@Suite("iCloud 占位文件", .enabled(if: ProcessInfo.processInfo.environment["FOLIO_CLOUD_TEST"] != nil))
struct CloudTests {
    let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FOLIO_CLOUD_TEST"] ?? "/", isDirectory: true)

    @Test func 列表读取不等下载_下载请求有进度() throws {
        let sheets = LibraryScanner.allSheets(in: root)
        #expect(!sheets.isEmpty)
        let placeholders = sheets.filter(CloudDownloads.isPlaceholder)
        #expect(placeholders.count == sheets.count, "先把文件都退回云端（brctl evict）")
        let manifest = root.appendingPathComponent("第一卷/.folio.json")
        #expect(CloudDownloads.isPlaceholder(manifest))
        // 组的设置还没下下来：是不是归档了的项目还不知道
        #expect(LibraryStore(root: root).foldersAwaitingSettings().map(\.lastPathComponent).contains("第一卷"))

        let start = Date()
        let entries = CloudDownloads.$localOnly.withValue(true) { LibraryIndex.entries(in: root) }
        let tree = CloudDownloads.$localOnly.withValue(true) { try? LibraryScanner.contents(of: root) }
        let elapsed = Date().timeIntervalSince(start)
        #expect(elapsed < 2, "读了 \(elapsed) 秒，应该是没等下载")
        #expect(entries.count == sheets.count)
        #expect(entries.allSatisfy { $0.inCloudOnly })
        #expect(tree?.folders.count == 2)
        // 读完还是占位：没有顺手把它们下下来
        #expect(sheets.filter(CloudDownloads.isPlaceholder).count == sheets.count)
        #expect(CloudDownloads.isPlaceholder(manifest))

        // 头一轮两种都看：无数据标记和系统的下载状态对得上
        let progress = CloudDownloads.requestAll(under: root)
        #expect(progress.total >= sheets.count + 3)
        #expect(progress.pending > 0 && progress.pending <= progress.total)
        #expect(CloudDownloads.datalessFlagReliable == true)
    }
}
