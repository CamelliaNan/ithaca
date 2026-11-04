import Foundation

/// Folio 自己搬了东西之后，把链接和图片引用改对。
extension LibraryStore {
    /// 改了链接的那几篇（userInfo["urls"]: [URL]）：开着的编辑器据此重读，缓存据此作废。
    public static let referencesRewritten = Notification.Name("FolioReferencesRewritten")

    /// 搬了家之后（改名、移到别的组、组改名、合并、从废纸篓放回别处）：把全库里指向它们的链接和图片改过来，
    /// 搬了家的文稿自己的相对链接也重算。只写要改的那几篇，并保留它们原来的修改时间——改链接不算改稿。
    /// moves：旧绝对路径 → 新的（文件或文件夹，文件夹连里面的一起算）。skipping：已经改好的，不再动。
    @discardableResult
    func updateReferences(after moves: [(from: URL, to: URL)], skipping: Set<URL> = []) -> [URL] {
        let moves = moves.map { ($0.from.standardizedFileURL, $0.to.standardizedFileURL) }.filter { $0.0 != $0.1 }
        guard !moves.isEmpty else { return [] }
        let back = moves.map { ($0.1, $0.0) }
        let skip = Set(skipping.map(\.standardizedFileURL))
        var changed: [URL] = []
        for sheet in LinkIndex.sheets(in: root) {
            let s = sheet.standardizedFileURL
            if skip.contains(s) { continue }
            let old = Self.map(s, back) ?? s
            let links = LinkIndex.shared.links(of: sheet)
            if links.isEmpty { continue }
            // 没搬家的篇：只有链到搬了家的东西才要改（索引里的目标是按它现在的位置算的，没搬家就是对的）
            if old == s && !links.contains(where: { Self.map($0.target, moves) != nil }) { continue }
            guard let text = try? CoordinatedText.read(sheet),
                  let new = SheetLinks.rewrite(text, from: old, to: s, moved: { Self.map($0, moves) }) else { continue }
            do {
                try FileOps.write(Data(new.utf8), to: sheet, keepingModificationDate: true)
                changed.append(sheet)
            } catch {
                continue  // 这一篇写不进去（iCloud 冲突之类）：链接先断着，点的时候还能按名字找回来
            }
        }
        announce(changed)
        return changed
    }

    /// target 这篇里的小标题改了名：把链到这些小标题的链接改成新名字。
    @discardableResult
    public func retargetHeadings(of target: URL, renames: [String: String]) -> [URL] {
        guard !renames.isEmpty else { return [] }
        var changed: [URL] = []
        let sources = Set(LinkIndex.shared.backlinks(to: target, in: root).filter { $0.link.fragment != nil }.map(\.source))
            .union([target])  // 这篇里链到自己小标题的也要改
        for sheet in sources {
            guard let text = try? CoordinatedText.read(sheet),
                  let new = SheetLinks.retargetHeadings(text, in: sheet, target: target, renames: renames) else { continue }
            if (try? FileOps.write(Data(new.utf8), to: sheet, keepingModificationDate: sheet.standardizedFileURL != target.standardizedFileURL)) != nil {
                changed.append(sheet)
            }
        }
        announce(changed)
        return changed
    }

    private func announce(_ changed: [URL]) {
        guard !changed.isEmpty else { return }
        LinkIndex.shared.invalidate(changed)
        NotificationCenter.default.post(name: Self.referencesRewritten, object: root, userInfo: ["urls": changed])
    }

    /// 按搬家表换路径；不在表里（也不在搬走的文件夹里）返回 nil。
    static func map(_ url: URL, _ moves: [(URL, URL)]) -> URL? {
        let p = url.standardizedFileURL.path
        for (from, to) in moves {
            if p == from.path { return to }
            if p.hasPrefix(from.path + "/") { return URL(fileURLWithPath: to.path + p.dropFirst(from.path.count)) }
        }
        return nil
    }

    // MARK: - 图片跟着文稿搬

    /// 一篇要从 source 组搬到 folder 组：它用到的、在 source 的 assets/ 里的图片一起过去（别的篇也在用的就复制一份）。
    /// 返回：这篇的图片旧 → 新（搬的和复制的都有），和真正搬走了的（别的篇里的引用也要跟着改）。
    func carryImages(of sheet: URL, text: String, to folder: URL) throws -> (forSheet: [(URL, URL)], moved: [(URL, URL)]) {
        let assets = sheet.deletingLastPathComponent().appendingPathComponent(ImageAssets.folderName, isDirectory: true).standardizedFileURL
        var seen: Set<URL> = []
        var images: [URL] = []
        for o in SheetLinks.occurrences(in: text) where o.isImage {
            guard let (url, _) = SheetLinks.resolve(o.destination, from: sheet),
                  url.deletingLastPathComponent() == assets, !seen.contains(url),
                  FileManager.default.fileExists(atPath: url.path) else { continue }
            seen.insert(url)
            images.append(url)
        }
        guard !images.isEmpty else { return ([], []) }
        let others = LinkIndex.sheets(in: root).filter { $0.standardizedFileURL != sheet.standardizedFileURL }
        let destFolder = folder.appendingPathComponent(ImageAssets.folderName, isDirectory: true)
        try FileOps.createDirectory(destFolder)
        var forSheet: [(URL, URL)] = []
        var moved: [(URL, URL)] = []
        for image in images {
            let stem = image.deletingPathExtension().lastPathComponent
            let dest = destFolder.appendingPathComponent(ImageAssets.uniqueName(stem, ext: image.pathExtension, in: destFolder))
            let shared = others.contains { other in LinkIndex.shared.links(of: other).contains { $0.isImage && $0.target == image } }
            if shared {
                try FileOps.write(FileOps.read(image), to: dest)
            } else {
                try FileOps.move(image, to: dest)
                moved.append((image, dest))
            }
            forSheet.append((image, dest))
        }
        return (forSheet, moved)
    }
}

extension FileOps {
    /// 写进去；keepingModificationDate 时修改时间保持原样（改链接不算改稿，不会跳到「近 7 天」最前）。
    static func write(_ data: Data, to url: URL, keepingModificationDate keep: Bool) throws {
        guard keep, let old = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else {
            try write(data, to: url)
            return
        }
        var result: Result<Void, Error> = .success(())
        var coordError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordError) { u in
            result = Result {
                try data.write(to: u, options: .atomic)
                try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: u.path)
            }
        }
        if let coordError { throw coordError }
        try result.get()
    }
}
