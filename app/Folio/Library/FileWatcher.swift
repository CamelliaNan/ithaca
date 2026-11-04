import Foundation

#if os(macOS)
import CoreServices
#endif

/// 盯着文稿库和外部文件夹：别处改了（另一台设备经 iCloud 同步、别的程序在 Mac 上改、git pull）就告诉文稿库。
/// Mac 用 FSEvents（任何程序的改动都收得到）；手机用 NSFilePresenter（iCloud 同步走文件协调，收得到）。
@MainActor
final class FileWatcher {
    private let handler: @MainActor ([URL]) -> Void
    #if os(macOS)
    private var stream: FSEventStreamRef?
    #else
    private var presenters: [FolderPresenter] = []
    #endif

    init(handler: @escaping @MainActor ([URL]) -> Void) {
        self.handler = handler
    }

    func watch(_ folders: [URL]) {
        stop()
        guard !folders.isEmpty else { return }
        #if os(macOS)
        let paths = folders.map(\.path) as CFArray
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, eventPaths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FileWatcher>.fromOpaque(info).takeUnretainedValue()
            let array = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as? [String] ?? []
            let urls = array.prefix(count).map { URL(fileURLWithPath: $0) }
            MainActor.assumeIsolated { watcher.handler(urls) }
        }
        guard let s = FSEventStreamCreate(nil, callback, &context, paths, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.4,
                                          FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents)) else { return }
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
        stream = s
        #else
        presenters = folders.map { url in
            let p = FolderPresenter(url: url) { [weak self] changed in
                Task { @MainActor in self?.handler(changed) }
            }
            NSFileCoordinator.addFilePresenter(p)
            return p
        }
        #endif
    }

    func stop() {
        #if os(macOS)
        if let s = stream {
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
            stream = nil
        }
        #else
        presenters.forEach(NSFileCoordinator.removeFilePresenter)
        presenters = []
        #endif
    }
}

#if os(iOS)
/// 一个文件夹的文件协调观察者：里面有东西被改、搬、删时回调。
final class FolderPresenter: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    private let onChange: @Sendable ([URL]) -> Void

    init(url: URL, onChange: @escaping @Sendable ([URL]) -> Void) {
        presentedItemURL = url
        self.onChange = onChange
        presentedItemOperationQueue.maxConcurrentOperationCount = 1
    }

    func presentedSubitemDidChange(at url: URL) { onChange([url]) }
    func presentedSubitemDidAppear(at url: URL) { onChange([url]) }
    func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) { onChange([oldURL, newURL]) }
    func accommodatePresentedSubitemDeletion(at url: URL, completionHandler: @escaping (Error?) -> Void) {
        onChange([url])
        completionHandler(nil)
    }
    func presentedItemDidChange() { if let u = presentedItemURL { onChange([u]) } }
}
#endif
