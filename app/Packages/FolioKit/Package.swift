// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "FolioKit",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [.library(name: "FolioKit", targets: ["FolioKit"])],
    targets: [
        .target(name: "FolioKit"),
        .testTarget(name: "FolioKitTests", dependencies: ["FolioKit"]),
        // 开发用：把一篇 Markdown 按编辑器的样子渲染成 PNG，不开窗口也能看排版
        .executableTarget(name: "folio-snapshot", dependencies: ["FolioKit"]),
    ]
)
