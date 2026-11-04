# Ithaca

**A native, open-source Markdown writing app for Mac and iPhone — for writers coming home from Ulysses.**

**原生、开源的 Markdown 写作 App（Mac + iPhone），给从 Ulysses 出发、想回家的写作者。**

[English](#english) · [中文](#中文)

> Personal project, shared as is. Issues and pull requests may not get a reply.
> 个人项目，原样分享。Issue 和 PR 不保证回复。

---

## English

Ulysses taught a lot of us how good a writing app can feel: a three-pane library, markup that fades into the background, goals, export styles. Ithaca keeps that feel and drops the lock-in.

- **Your words are plain `.md` files** in a folder you choose (iCloud Drive works across devices). No database, no private format — quit Ithaca and every file still opens anywhere.
- **Native SwiftUI + TextKit**, built for Mac and iPhone (iPad works too).
- **Bring your old Ulysses library**: an importer turns it into folders of `.md`, keeping groups, order, keywords, notes, goals and material marks; a second script restores links between sheets. The original library is only read, never changed.
- **AI as a co-writer, optional**: bring your own API key (Anthropic, or any OpenAI-compatible endpoint). Edits land in your text with a faint tint and undo in one step; you can mark sheets as background, plot line and characters so long works stay consistent. A local MCP server lets AI assistants on your Mac read and edit with you.

### What's in it

| | |
|---|---|
| **Library** | Library / list / editor panes, groups and projects, inbox, trash, sort orders, external folders, favorites, materials, filters, keywords with colors, private (locked) groups |
| **Editor** | Markup fading with hanging headings, smart lists, tables drawn as grids, footnotes, LaTeX math, images, internal links and backlinks, typewriter mode, focus highlighting, second editor, smart quotes, find & replace |
| **Writing** | Sheet and group goals with deadlines and daily history, glue sheets into one long text, merge / split, statistics dashboard and outline |
| **Export** | PDF, Word (DOCX), ePub, HTML, RTF, Markdown, TextBundle — with styles (fonts, page size, TOC, page numbers) and a live preview |
| **Also** | Opens web pages and PDFs in the same window (Mac: find, zoom, links stay in the app; edit HTML source side by side with a live preview), import from Word / HTML / RTF, Shortcuts actions, `folio://` x-callback URLs, widgets, share extension, Quick Look, local automatic backups |

### Build

Requirements: Xcode 26, macOS 26 / iOS 26, [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
cd app
xcodegen generate
open Folio.xcodeproj
```

Set your own signing team and bundle identifiers in `app/project.yml` (`DEVELOPMENT_TEAM`, `com.ethanys.*`, and the shared keychain group in `Sharing.swift` / the entitlements). The editor core is a Swift package with its own tests:

```bash
cd app/Packages/FolioKit && swift test
```

The code still uses the project's code name **Folio** (the `Folio` target, `FolioKit`, the `folio://` URL scheme).

Import a Ulysses library (reads only; output folder must be empty):

```bash
python3 tools/ulysses-import/import.py --out <empty folder>
```

### License

[GPL-3.0](LICENSE). Uses [SwiftMath](https://github.com/mgriebling/SwiftMath) (MIT).

Ithaca is an independent project and is not affiliated with Ulysses or its makers. "Ulysses" is a trademark of its owner.

---

## 中文

Ulysses 让很多人知道写作 App 可以有多好用：三栏文库、写着写着就淡下去的标记、目标、导出样式。Ithaca 留下这份手感，去掉被锁住的那部分。

- **文字就是纯 `.md` 文件**，放在你自己选的文件夹里（放 iCloud 云盘就能多台设备同步）。没有数据库、没有私有格式，不用 Ithaca 了，每篇照样在哪都能打开。
- **原生 SwiftUI + TextKit**，Mac 和 iPhone 都有（iPad 也能用）。
- **旧的 Ulysses 文库能搬过来**：导入工具把它变成一个个装着 `.md` 的文件夹，分组、顺序、关键词、附注、目标、素材标记都带上，另一个脚本把篇与篇之间的链接恢复回来。原库只读，一个字不改。
- **AI 一起写，可开可不开**：用你自己的 API Key（Anthropic，或任何兼容 OpenAI 的接口）。AI 改过的地方淡淡标一层底色，一步就能撤回；可以把几篇标成背景设定、剧情线、角色设定，长篇写下去前后不乱。Mac 上还有一个本机的 MCP 服务，让你电脑上的 AI 助手能一起读、一起改。

### 有什么

| | |
|---|---|
| **文库** | 文稿库 / 列表 / 编辑器三栏，分组和项目，收件箱，废纸篓，排序，外部文件夹，收藏，素材，过滤器，带颜色的关键词，上锁的私密组 |
| **编辑器** | 标记淡化、标题井号挂在左边，智能列表，表格画成格子，脚注，LaTeX 公式，图片，内部链接和反向链接，打字机模式，聚焦高亮，第二编辑器，弯引号，查找替换 |
| **写作** | 单篇和分组目标（截止日期、每日记录），几篇黏成一长篇，合并 / 拆分，统计面板和大纲 |
| **导出** | PDF、Word（DOCX）、电子书（ePub）、网页、RTF、Markdown、TextBundle，带导出样式（字体、纸张、目录、页码）和实时预览 |
| **还有** | 网页和 PDF 在同一个窗口里看（Mac：查找、缩放、点链接不跳出去；网页还能左边改源码、右边看效果），导入 Word / 网页 / RTF，快捷指令，`folio://` 链接，小组件，分享扩展，快速预览，本机自动备份 |

### 编译

要 Xcode 26、macOS 26 / iOS 26，和 [XcodeGen](https://github.com/yonaskolb/XcodeGen)。

```bash
cd app
xcodegen generate
open Folio.xcodeproj
```

在 `app/project.yml` 里换成你自己的签名团队和 Bundle ID（`DEVELOPMENT_TEAM`、`com.ethanys.*`，还有 `Sharing.swift` 和 entitlements 里的共享钥匙串组）。编辑器核心是一个单独的 Swift 包，自带测试：

```bash
cd app/Packages/FolioKit && swift test
```

代码里还用着项目代号 **Folio**（`Folio` 这个 target、`FolioKit`、`folio://` 链接）。

导入 Ulysses 文库（只读；输出文件夹要是空的）：

```bash
python3 tools/ulysses-import/import.py --out <空文件夹>
```

### 许可

[GPL-3.0](LICENSE)。用到了 [SwiftMath](https://github.com/mgriebling/SwiftMath)（MIT）。

Ithaca 是独立项目，和 Ulysses 及其开发者没有关系。「Ulysses」是其所有者的商标。
