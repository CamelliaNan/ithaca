import Foundation

/// iCloud 云盘里还只是占位、没下载到这台设备的文件（「文件」App 里带云朵的）。
/// 手机第一次打开文稿库时几乎全是这样：读它们会等下载，等在主线程上界面就卡住。所以打开文稿库时全部请求下载（不等），后台下。
///
/// 认占位文件用文件系统上的「无数据」标记（SF_DATALESS，lstat 一下）：问系统要「下载状态」（ubiquitousItemDownloadingStatus）
/// 一篇要一毫秒多（一个 1669 个文件的 iCloud 文稿库 1.8 秒，模拟器里十几秒），lstat 0.03 秒，两者在 Mac 上逐个对得上（实测）。
/// 万一哪台设备不打这个标记：头一轮请求下载时两种都看，对不上就一直用慢的，并记下慢的那种认出来的占位文件。
public enum CloudDownloads {
    /// 下载进度：文稿库里一共几个文件（文稿、图片、.folio.json 都算），还剩几个没下好。
    public struct Progress: Equatable, Sendable {
        public var pending: Int
        public var total: Int
        public init(pending: Int, total: Int) {
            self.pending = pending
            self.total = total
        }
        public var done: Int { total - pending }
        public static let none = Progress(pending: 0, total: 0)
    }

    /// 只读这台设备上已有的：为 true 时，列表、侧栏读 .folio.json 碰到还没下载的就当它是空的，不等下载，也不走文件协调
    /// （「全部」要等全库下完才出来就是因为一个个等）。只在显示用的读取里打开，改写 .folio.json 时总是等它下好、协调着读。
    @TaskLocal public static var localOnly = false

    /// 请求下载 root 下所有还没下载的文件，返回进度。
    @discardableResult
    public static func requestAll(under root: URL) -> Progress {
        let accurate = state.needsAccurateCheck
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: accurate ? Array(keys) : []) else { return .none }
        var progress = Progress.none
        var found: Set<String> = []
        var mismatch = false
        for case let url as URL in walker {
            guard url.lastPathComponent != ".DS_Store", isRegularFile(url.path) else { continue }
            progress.total += 1
            let dataless = isDataless(url.path)
            var placeholder = dataless
            if accurate {
                let v = try? url.resourceValues(forKeys: keys)
                let notDownloaded = v?.isUbiquitousItem == true && v?.ubiquitousItemDownloadingStatus == .notDownloaded
                if notDownloaded != dataless { mismatch = true }
                placeholder = placeholder || notDownloaded
            }
            if placeholder {
                progress.pending += 1
                found.insert(key(url))
                try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            }
        }
        state.update(found: accurate ? found : [], reliable: accurate ? !mismatch : nil)
        return progress
    }

    /// 还只是占位、一个字都没下载下来（读它会等下载）。不在 iCloud 里的文件总是 false。
    public static func isPlaceholder(_ url: URL) -> Bool {
        isDataless(url.path) || state.contains(key(url))
    }

    /// 无数据标记的可靠性：nil 还没核对过（头一轮两种都看），false 对不上（一直用慢的）
    public static var datalessFlagReliable: Bool? { state.reliable }

    // MARK: -

    private static let SF_DATALESS: UInt32 = 0x4000_0000

    private static func isDataless(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && st.st_flags & SF_DATALESS != 0
    }

    private static func isRegularFile(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
    }

    private static func key(_ url: URL) -> String { url.standardizedFileURL.path }

    private static let state = State()

    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var known: Set<String> = []
        private(set) var reliable: Bool?

        var needsAccurateCheck: Bool {
            lock.lock(); defer { lock.unlock() }
            return reliable != true
        }

        func contains(_ path: String) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return known.contains(path)
        }

        func update(found: Set<String>, reliable: Bool?) {
            lock.lock(); defer { lock.unlock() }
            known = found
            if let reliable, self.reliable != false { self.reliable = reliable }
        }
    }
}
