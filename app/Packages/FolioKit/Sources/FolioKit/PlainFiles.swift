import Foundation

/// 外部文件夹里只动文件本身的操作。外部文件夹和文稿库一样写 .folio.json（和 Ulysses 一样灵活），
/// 这里剩下的是不走 Folio 废纸篓的那几件：删进系统废纸篓、新建空白文稿不登记。
public enum PlainFiles {
    public static func createSheet(in folder: URL, text: String = "") throws -> URL {
        let url = folder.appendingPathComponent(Naming.unique(LibraryStore.untitled, ext: "md", in: folder))
        try FileOps.write(Data(text.utf8), to: url)
        return url
    }

    /// 只给 Folio 自己新建的文稿用；已有的文件不改名。
    @discardableResult
    public static func renameToTitle(_ url: URL, title: String) throws -> URL {
        let folder = url.deletingLastPathComponent()
        let base = Naming.safe(title, fallback: LibraryStore.untitled)
        let stem = url.deletingPathExtension().lastPathComponent
        if stem == base || Naming.isNumbered(stem, of: base) { return url }
        let dest = folder.appendingPathComponent(Naming.unique(base, ext: url.pathExtension.isEmpty ? "md" : url.pathExtension, in: folder))
        try FileOps.move(url, to: dest)
        return dest
    }

    /// 移到系统废纸篓（Mac 的废纸篓、iCloud 云盘的「最近删除」），能找回来。
    public static func trash(_ url: URL) throws {
        var coordError: NSError?
        var result: Result<Void, Error> = .success(())
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &coordError) { u in
            result = Result { try FileManager.default.trashItem(at: u, resultingItemURL: nil) }
        }
        if let coordError { throw coordError }
        try result.get()
    }
}

/// 读写一篇文稿的全文，走文件协调：iCloud 云盘里还没下载的文件读的时候会先下载，写的时候不和同步进程打架。
public enum CoordinatedText {
    public static func read(_ url: URL) throws -> String {
        let data = try FileOps.read(url)
        guard let s = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        return s
    }

    public static func write(_ text: String, to url: URL) throws {
        try FileOps.write(Data(text.utf8), to: url)
    }

    /// 不是文字的文件（从 zip 导入项目时读那个 zip）。
    public static func data(_ url: URL) throws -> Data {
        try FileOps.read(url)
    }
}
