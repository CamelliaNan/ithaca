import Foundation

/// 导出 TextBundle / TextPack（Ulysses §5.1）：一个文件夹（TextPack 是压成 zip 的），里面 text.md、info.json，图片放 assets/。
/// 别的写作 App（Bear、iA Writer、Ulysses）都认；Folio 自己也能导回来（Importer）。
public enum TextBundleWriter {
    /// 正文里本机图片（绝对路径 / file://，导出时已经换好）换成 assets/ 里的名字，图片一起带上。网络图片不动。
    public static func files(markdown: String) -> [String: Data] {
        let ns = markdown as NSString
        var text = markdown
        var assets: [String: Data] = [:]
        var named: [String: String] = [:]
        for m in MarkdownExport.imageLink.matches(in: markdown, range: NSRange(location: 0, length: ns.length)).reversed() {
            let src = ns.substring(with: m.range(at: 2))
            guard !src.hasPrefix("http://"), !src.hasPrefix("https://"), !src.hasPrefix("data:") else { continue }
            let path: String
            if let name = named[src] {
                path = name
            } else {
                guard let image = ExportImage.file(src) else { continue }
                let original = (URL(string: src)?.lastPathComponent ?? (src as NSString).lastPathComponent).removingPercentEncoding ?? "image"
                var name = original.replacingOccurrences(of: " ", with: "-")
                if (name as NSString).pathExtension.isEmpty { name += "." + image.ext }
                var n = 2
                while assets["assets/" + name] != nil {
                    name = "\((original as NSString).deletingPathExtension)-\(n).\(image.ext)"
                    n += 1
                }
                assets["assets/" + name] = image.data
                path = "assets/" + name
                named[src] = path
            }
            text = (text as NSString).replacingCharacters(in: m.range(at: 2), with: path)
        }
        var files = assets
        files["text.md"] = Data(text.utf8)
        files["info.json"] = Data(#"{"version":2,"type":"net.daringfireball.markdown","transient":false,"creatorIdentifier":"com.ethanys.folio"}"#.utf8)
        return files
    }

    /// TextPack：把「name.textbundle/」整个压起来
    public static func textPack(markdown: String, name: String) -> Data {
        var zip = ZipWriter()
        for (path, data) in files(markdown: markdown).sorted(by: { $0.key < $1.key }) {
            zip.add(name + ".textbundle/" + path, data, compress: !path.hasPrefix("assets/"))
        }
        return zip.archive()
    }
}
