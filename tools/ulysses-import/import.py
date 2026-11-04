#!/usr/bin/env python3
"""Ulysses 文库 → 纯 .md（只读原库）。

用法：
    python3 tools/ulysses-import/import.py --out <目标目录> [--report <报告.md>] [--src <Ulysses Documents>] [--include-trash]

- 原库只读：只读 Content.xml / Info.ulgroup / Metadata.plist / Media，不写任何东西回去。
- 每篇 → 一个 .md，文件名取第一行；正文尽量还原作者在 Ulysses 里打的原样（每段一行）。
- 项目 / 分组 → 文件夹；项目的「内容」放项目根，「其他 / 待定 / 模板」各成一个分组（和内容里的分组重名时自动编号）。
- Ulysses 里的顺序、关键字、附注、写作目标、素材标记 → 每个文件夹一份 .folio.json（不进正文）。
- 图片 → 同文件夹 assets/。
- 跑完写导入报告：默认 <目标目录>/_导入报告.md；正式导入用 --report 放到文稿库外面（不然它会变成库里的一篇）。
"""

import argparse
import datetime as dt
import json
import os
import plistlib
import re
import shutil
import sys
import unicodedata
import xml.etree.ElementTree as ET
from collections import Counter

DEFAULT_SRC = os.path.expanduser(
    "~/Library/Mobile Documents/X5AZV975AG~com~soulmen~ulysses3/Documents"
)
SECTIONS = [("Main", None), ("Extras", "其他"), ("Imported", "待定"), ("Templates", "模板")]
LIBRARY_ROOT = "笔记（iCloud）"
NS_EPOCH = dt.datetime(2001, 1, 1, tzinfo=dt.timezone.utc)
ASCII_WS = " \t\r\n"

stats = Counter()
problems = []


# ---------- 读 Ulysses ----------

def load_plist(path):
    try:
        with open(path, "rb") as f:
            return plistlib.load(f)
    except Exception:
        return {}


def group_info(gdir):
    for name in ("Info.ulgroup", "Info.ultrash"):
        p = os.path.join(gdir, name)
        if os.path.exists(p):
            return load_plist(p)
    return {}


def ordered_children(gdir, info):
    """返回 (子分组目录列表, 篇目簇列表)，按 Ulysses 里的顺序。"""
    entries = os.listdir(gdir)
    groups = [e for e in entries if e.endswith("-ulgroup")]
    sheets = [e for e in entries if e.endswith(".ulysses")]
    filters = [e for e in entries if e.endswith("-ulfilter")]
    stats["filters_skipped"] += len(filters)

    order = [c for c in info.get("childOrder", []) if c in groups]
    order += sorted(g for g in groups if g not in order)

    clusters = [[s for s in c if s in sheets] for c in info.get("sheetClusters", [])]
    clusters = [c for c in clusters if c]
    listed = {s for c in clusters for s in c}
    rest = [s for s in sheets if s not in listed]
    rest.sort(key=lambda s: sheet_mtime(os.path.join(gdir, s)), reverse=True)
    clusters += [[s] for s in rest]
    return order, clusters


def sheet_mtime(sdir):
    meta = load_plist(os.path.join(sdir, "Metadata.plist"))
    d = meta.get("lastEditingDate")
    if isinstance(d, dt.datetime):
        return d.replace(tzinfo=dt.timezone.utc).timestamp() if d.tzinfo is None else d.timestamp()
    if isinstance(d, (int, float)):
        return (NS_EPOCH + dt.timedelta(seconds=d)).timestamp()
    return os.path.getmtime(os.path.join(sdir, "Content.xml"))


# ---------- Markdown XL → Markdown ----------

class Sheet:
    def __init__(self, sdir):
        self.sdir = sdir
        self.footnotes = []
        self.images = []  # (源文件, 输出名)

    def media_file(self, ident):
        mdir = os.path.join(self.sdir, "Media")
        if os.path.isdir(mdir):
            for fn in os.listdir(mdir):
                if ident in fn:
                    return os.path.join(mdir, fn)
        return None

    # 行内
    def inline(self, node):
        out = [node.text or ""]
        for c in node:
            if c.tag == "element":
                out.append(self.element(c))
            elif c.tag in ("escape", "bookmark"):
                out.append(self.inline(c))
            elif c.tag in ("tags", "attribute"):
                pass  # 块前缀 / 属性由上层处理
            else:
                out.append(self.inline(c))
            out.append(c.tail or "")
        return "".join(out)

    def attrs(self, e):
        return {a.get("identifier"): a for a in e.findall("attribute")}

    def attr_text(self, a):
        if a is None:
            return None
        s = a.find("string")
        if s is not None:
            return " ".join(self.inline(p) for p in s.findall("p")).strip(ASCII_WS)
        return a.text or ""

    def element(self, e):
        kind = e.get("kind")
        inner = self.inline(e)
        start, end = e.get("startTag") or "", e.get("endTag") or ""
        at = self.attrs(e)
        stats["el_" + kind] += 1

        if kind in ("strong", "emph", "code", "inlineNative"):
            return start + inner + end
        if kind == "delete":
            return "~~" + inner + "~~"
        if kind == "mark":
            return "==" + inner + "=="
        if kind == "inlineComment":
            return "<!-- " + inner + " -->"
        if kind == "link":
            url = self.attr_text(at.get("URL"))
            if not url:
                stats["link_internal_to_text"] += 1
                return inner
            title = self.attr_text(at.get("title"))
            t = f' "{title}"' if title else ""
            return f"[{inner}]({url}{t})"
        if kind == "image":
            desc = self.attr_text(at.get("description")) or self.attr_text(at.get("title")) or ""
            if "image" in at:
                src = self.media_file(self.attr_text(at["image"]))
                if not src:
                    stats["image_missing"] += 1
                    problems.append(f"图片找不到：{self.sdir}")
                    return f"![{desc}]()"
                name = os.path.basename(src)
                self.images.append((src, name))
                return f"![{desc}](assets/{name.replace(' ', '%20')})"
            url = self.attr_text(at.get("URL")) or ""
            return f"![{desc}]({url})"
        if kind in ("footnote", "annotation"):
            self.footnotes.append(self.attr_text(at.get("text")) or "")
            return inner + f"[^{len(self.footnotes)}]"
        if kind == "math":
            return "$" + (self.attr_text(at.get("code")) or "") + "$"
        stats["el_unknown"] += 1
        problems.append(f"没见过的元素 {kind}：{self.sdir}")
        return start + inner + end

    # 块
    def prefix_tags(self, p):
        tg = p.find("tags")
        return list(tg) if tg is not None else []

    def line(self, p):
        """一段 = 块前缀 + 行内内容（表格单元格、附注里用）。"""
        return "".join(t.text or "" for t in self.prefix_tags(p)) + self.inline(p)

    def table(self, p):
        a = self.attrs(p).get("table")
        t = a.find("table") if a is not None else None
        if t is None:
            return ["<!-- 表格读取失败 -->"]
        cols = t.findall("column")
        rows = []
        for r in t.findall("row"):
            cells = []
            for c in r.findall("cell"):
                s = c.find("string")
                text = "<br>".join(self.line(x) for x in s.findall("p")) if s is not None else ""
                cells.append(text.replace("|", "\\|").replace("\n", " "))
            rows.append(cells)
        n = max([len(cols)] + [len(r) for r in rows]) or 1
        rows = [r + [""] * (n - len(r)) for r in rows]
        align = {"left": ":---", "center": ":---:", "right": "---:"}
        sep = [align.get(c.get("alignment"), "---") for c in cols] + ["---"] * (n - len(cols))
        if not rows:
            rows = [[""] * n]
        lines = ["| " + " | ".join(rows[0]) + " |", "| " + " | ".join(sep) + " |"]
        lines += ["| " + " | ".join(r) + " |" for r in rows[1:]]
        stats["tables"] += 1
        return lines

    def convert(self, root):
        string = root.find("string")
        lines = []
        code = None  # 正在收集的代码块 [语言, 行...]

        def flush_code():
            nonlocal code
            if code is not None:
                lines.append("```" + code[0])
                lines.extend(code[1:])
                lines.append("```")
                stats["codeblocks"] += 1
                code = None

        def blank_before():
            if lines and lines[-1].strip():
                lines.append("")

        for p in (string.findall("p") if string is not None else []):
            tags = self.prefix_tags(p)
            kinds = [t.get("kind") for t in tags]
            body = self.inline(p)

            if "codeblock" in kinds:
                if code is None:
                    lang = ""
                    syn = self.attrs(p).get("syntax")
                    if syn is not None and (syn.text or "").strip():
                        lang = syn.text.strip()
                    code = [lang]
                code.append(body)
                continue
            flush_code()

            if "table" in kinds:
                blank_before()
                lines.extend(self.table(p))
                lines.append("")
                continue

            if "comment" in kinds:
                lines.append("<!-- " + body + " -->")
                stats["comment_lines"] += 1
                continue

            prefix = ""
            for t in tags:
                txt = t.text or ""
                k = t.get("kind") or ""
                if k.startswith("heading") and not txt.endswith(" "):
                    txt += " "
                prefix += txt
            if "divider" in kinds:
                blank_before()
                lines.append(prefix.strip(ASCII_WS) + body)
                continue
            lines.append(prefix + body)
        flush_code()

        while lines and not lines[-1].strip(ASCII_WS):  # 全角空格是作者的缩进，不算空白
            lines.pop()
        if self.footnotes:
            lines.append("")
            for i, fn in enumerate(self.footnotes, 1):
                lines.append(f"[^{i}]: {fn}")
        return "\n".join(lines) + "\n"


def sheet_meta(root):
    meta = {}
    for a in root.findall("attachment"):
        t = a.get("type")
        if t == "keywords":
            # Ulysses 把一篇的关键词存成一串，用英文逗号隔开：<attachment type="keywords">甲,乙,丙</attachment>
            raw = [k.text for k in a.findall("keyword")] or ([a.text] if a.text else [])
            kws = []
            for r in raw:
                for k in (r or "").split(","):
                    k = k.strip()
                    if k and k not in kws:
                        kws.append(k)
            meta["keywords"] = kws
        elif t == "note":
            s = a.find("string")
            note = "\n".join(Sheet("").line(p) for p in s.findall("p")) if s is not None else ""
            meta.setdefault("notes", []).append(note)
        elif t == "goal":
            meta["goal"] = {k: v for k, v in a.attrib.items() if k != "type"}
    for s in root.findall("setting"):
        if s.get("name") == "material" and s.get("value") == "YES":
            meta["material"] = True
    return meta


# ---------- 文件名 ----------

def title_of(md_text):
    for line in md_text.splitlines():
        s = re.sub(r"^\s*(#{1,6}|>|[-*+]|\d+\.)\s*", "", line)
        s = re.sub(r"<!--.*?-->|!\[[^\]]*\]\([^)]*\)|\[\^\d+\]", "", s)
        s = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", s)
        s = re.sub(r"[*_`~=|]", "", s).strip()
        if s and not s.startswith("```"):
            return s
    return "无标题"


def safe_name(s, limit=60):
    s = unicodedata.normalize("NFC", s)
    s = "".join(ch for ch in s if unicodedata.category(ch)[0] != "C")
    s = s.replace("/", "／").replace(":", "：").replace("\\", "＼")
    s = re.sub(r"\s+", " ", s).strip().lstrip(".")
    if len(s) > limit:
        s = s[:limit].rstrip()
    return s or "无标题"


def unique(name, used, ext=""):
    cand, n = name, 2
    while (cand + ext).lower() in used:
        cand = f"{name} ({n})"
        n += 1
    used.add((cand + ext).lower())
    return cand + ext


# ---------- 导出 ----------

def export_sheet(sdir, outdir, used):
    root = ET.parse(os.path.join(sdir, "Content.xml")).getroot()
    sh = Sheet(sdir)
    md = sh.convert(root)
    fname = unique(safe_name(title_of(md)), used, ".md")
    path = os.path.join(outdir, fname)
    with open(path, "w", encoding="utf-8") as f:
        f.write(md)
    if sh.images:
        adir = os.path.join(outdir, "assets")
        os.makedirs(adir, exist_ok=True)
        for src, name in sh.images:
            dst = os.path.join(adir, name)
            if not os.path.exists(dst):
                shutil.copy2(src, dst)
                stats["images"] += 1
    t = sheet_mtime(sdir)
    os.utime(path, (t, t))
    stats["sheets"] += 1
    meta = sheet_meta(root)
    meta["ulysses_id"] = os.path.basename(sdir)[: -len(".ulysses")]
    for k in ("keywords", "notes", "goal", "material"):
        if k in meta:
            stats["meta_" + k] += 1
    return fname, meta, root


def export_group(gdir, outdir, sections=None, verify=None):
    """导出一个分组（递归）。sections: [(子目录绝对路径, 输出子文件夹名)] 只给项目根用。"""
    os.makedirs(outdir, exist_ok=True)
    info = group_info(gdir)
    order, clusters = ordered_children(gdir, info)
    used = {"assets", ".folio.json"}
    manifest = {"order": [], "sheets": {}}
    if len(order) + len(clusters) == 0 and not sections:
        stats["empty_groups"] += 1
    for k in ("countingGoal", "userIconName", "userTintColor"):
        if k in info:
            manifest.setdefault("group", {})[k] = info[k]

    for cluster in clusters:
        names = []
        for s in cluster:
            sdir = os.path.join(gdir, s)
            try:
                fname, meta, root = export_sheet(sdir, outdir, used)
            except Exception as e:  # 一篇坏了不拦整库
                problems.append(f"转换失败 {sdir}：{e}")
                stats["failed"] += 1
                continue
            names.append(fname)
            manifest["sheets"][fname] = meta
            if verify is not None:
                verify.append((root, os.path.join(outdir, fname)))
        if len(names) > 1:
            stats["glued_clusters"] += 1
            manifest.setdefault("glued", []).append(names)
        manifest["order"].extend(names)

    for g in order:
        sub = os.path.join(gdir, g)
        name = unique(safe_name(group_info(sub).get("displayName") or "未命名分组"), used)
        export_group(sub, os.path.join(outdir, name), verify=verify)
        manifest["order"].append(name + "/")
        stats["groups"] += 1

    for sdir, label in sections or []:
        if os.path.isdir(sdir) and any(True for _ in walk_sheets(sdir)):
            name = unique(label, used)
            export_group(sdir, os.path.join(outdir, name), verify=verify)
            manifest["order"].append(name + "/")

    with open(os.path.join(outdir, ".folio.json"), "w", encoding="utf-8") as f:
        json.dump(manifest, f, ensure_ascii=False, indent=1)


def walk_sheets(d):
    for dp, dn, fn in os.walk(d):
        if dp.endswith(".ulysses"):
            yield dp


# ---------- 核对 ----------

CJK = re.compile(r"[\u3400-\u9fff\uf900-\ufaff\u3000-\u303f\uff00-\uffef]")


def cjk_count(text):
    return Counter(CJK.findall(text))


def verify_all(pairs):
    """中文字符（含全角标点）逐字计数，原库和导出必须一致。"""
    bad = []
    for root, path in pairs:
        s = root.find("string")
        src = cjk_count("".join(_text_without_attr_ids(s))) if s is not None else Counter()
        with open(path, encoding="utf-8") as f:
            out = cjk_count(f.read())
        if src != out:
            diff = (src - out) + (out - src)
            bad.append((path, "".join(sorted(diff.elements()))[:40]))
    return bad


def _text_without_attr_ids(node):
    """原文里的文字：跳过块前缀和属性里的标识 / 链接，保留脚注、表格这类属性里的正文。"""
    if node.tag == "tags" or (
        node.tag == "attribute" and node.get("identifier") in ("image", "anchorRef", "sheetRef", "syntax")
    ):
        if node.tail:
            yield node.tail
        return
    if node.text:
        yield node.text
    for c in node:
        yield from _text_without_attr_ids(c)
    if node.tail:
        yield node.tail


# ---------- 主程序 ----------

def main():
    ap = argparse.ArgumentParser(description="Ulysses 文库 → .md（只读原库）")
    ap.add_argument("--src", default=DEFAULT_SRC)
    ap.add_argument("--out", required=True)
    ap.add_argument("--include-trash", action="store_true")
    ap.add_argument("--report", help="导入报告写到哪（默认 <out>/_导入报告.md）")
    args = ap.parse_args()

    src, out = os.path.abspath(args.src), os.path.abspath(args.out)
    if out.startswith(src):
        sys.exit("输出目录不能放在 Ulysses 库里面")
    if os.path.exists(out) and os.listdir(out):
        sys.exit(f"输出目录不是空的：{out}")
    os.makedirs(out, exist_ok=True)
    verify = []
    top_order = []

    lib = os.path.join(src, "Library")
    if os.path.isdir(lib):
        lout = os.path.join(out, LIBRARY_ROOT)
        os.makedirs(lout, exist_ok=True)
        export_group(os.path.join(lib, "Unfiled-ulgroup"), os.path.join(lout, "收件箱"), verify=verify)
        export_group(os.path.join(lib, "Groups-ulgroup"), os.path.join(lout, "_分组"), verify=verify)
        # 把 _分组 下的东西提上来，和 Ulysses 侧栏一样
        gtmp = os.path.join(lout, "_分组")
        lman = {"order": ["收件箱/"], "sheets": {}}
        gman = json.load(open(os.path.join(gtmp, ".folio.json"), encoding="utf-8"))
        for e in os.listdir(gtmp):
            if e != ".folio.json":
                shutil.move(os.path.join(gtmp, e), os.path.join(lout, e))
        lman["order"] += gman["order"]
        lman["sheets"].update(gman["sheets"])
        os.remove(os.path.join(gtmp, ".folio.json"))
        os.rmdir(gtmp)
        verify = [(r, p.replace(gtmp + os.sep, lout + os.sep)) for r, p in verify]
        json.dump(lman, open(os.path.join(lout, ".folio.json"), "w", encoding="utf-8"), ensure_ascii=False, indent=1)
        top_order.append(LIBRARY_ROOT + "/")
        if args.include_trash:
            export_group(os.path.join(lib, "Trash-ultrash"), os.path.join(lout, "_废纸篓"), verify=verify)

    used = {LIBRARY_ROOT.lower()}
    pdir = os.path.join(src, "Projects")
    for proj in sorted(os.listdir(pdir)) if os.path.isdir(pdir) else []:
        pp = os.path.join(pdir, proj)
        if not proj.endswith("-ulproject"):
            continue
        name = unique(safe_name(group_info(pp).get("displayName") or "未命名项目"), used)
        sections = [(os.path.join(pp, f"{s}-ulgroup"), label) for s, label in SECTIONS[1:]]
        if args.include_trash:
            sections.append((os.path.join(pp, "Trash-ultrash"), "_废纸篓"))
        export_group(os.path.join(pp, "Main-ulgroup"), os.path.join(out, name), sections=sections, verify=verify)
        top_order.append(name + "/")
        stats["projects"] += 1

    for t in [os.path.join(lib, "Trash-ultrash")] + [os.path.join(pdir, p, "Trash-ultrash") for p in os.listdir(pdir)]:
        if not args.include_trash and os.path.isdir(t):
            stats["trash_skipped"] += sum(1 for _ in walk_sheets(t))

    json.dump({"order": top_order, "sheets": {}}, open(os.path.join(out, ".folio.json"), "w", encoding="utf-8"), ensure_ascii=False, indent=1)
    bad = verify_all(verify)
    report = os.path.abspath(args.report) if args.report else os.path.join(out, "_导入报告.md")
    if report.startswith(src):
        sys.exit("报告不能写进 Ulysses 库里面")
    write_report(out, src, bad, args.include_trash, report)
    print(json.dumps({"out": out, **dict(stats), "verify_mismatch": len(bad), "problems": len(problems)}, ensure_ascii=False, indent=1))


def write_report(out, src, bad, include_trash, report):
    now = dt.datetime.now().astimezone().strftime("%Y-%m-%d %H:%M")
    s = stats
    trash_line = "已导入到 _废纸篓" if include_trash else f"跳过 {s['trash_skipped']} 篇"
    L = [
        "# Ulysses 导入报告", "",
        f"- 时间：{now}",
        f"- 来源（只读）：`{src}`",
        f"- 导到：`{out}`",
        f"- 篇数：{s['sheets']}（项目 {s['projects']} 个，分组 {s['groups']} 个）",
        f"- 图片：{s['images']} 张（各文件夹的 assets/）",
        f"- 废纸篓：{trash_line}",
        f"- 智能过滤器：{s['filters_skipped']} 个，没导（它是搜索条件，不是文稿）",
        "",
        "## 核对", "",
        f"- 中文逐字核对（每篇原文和导出的中文字、全角标点一个个数）：{'全部一致' if not bad else f'{len(bad)} 篇对不上，见下'}",
    ]
    for path, diff in bad[:50]:
        L.append(f"  - `{os.path.relpath(path, out)}`：{diff}")
    L += [
        "", "## 转换说明", "",
        "- **每段一行**，和你在 Ulysses 编辑器里看到的一样。别的 Markdown 预览器可能会把相邻两行并成一段，Folio 会按行显示。",
        "- **顺序、关键字、附注、写作目标、素材标记**存在每个文件夹的 `.folio.json` 里，不进正文。",
        f"  - 有关键字的 {s['meta_keywords']} 篇 · 有附注的 {s['meta_notes']} 篇 · 有写作目标的 {s['meta_goal']} 篇 · 标了素材的 {s['meta_material']} 篇",
        f"- 代码块 {s['codeblocks']} 个 → ``` 围起来（Ulysses 里标了语言的带上语言名）",
        f"- 表格 {s['tables']} 个 → 标准 Markdown 表格（单元格里换行用 <br>）",
        f"- 注释段落（%%）{s['comment_lines']} 行 → `<!-- -->`",
        f"- 脚注 / 批注 {s['el_footnote'] + s['el_annotation']} 处 → `[^1]` 脚注",
        f"- `||删除||` {s['el_delete']} 处 → `~~删除~~`；`::高亮::` {s['el_mark']} 处 → `==高亮==`；`++行内注释++` {s['el_inlineComment']} 处 → `<!-- -->`",
        f"- `~原样~`（inlineNative）{s['el_inlineNative']} 处：按你打的原样保留，连 ~ 一起",
        f"- 数学 {s['el_math']} 处：还原成 `$...$`（多半是 Ulysses 把两个 $ 之间的文字误认成公式）",
        f"- 指向文库里其他篇 / 标题的链接 {s['link_internal_to_text']} 处：只留文字（Folio 有了内链再接）",
        f"- 粘在一起的篇（glue）{s['glued_clusters']} 组：分开存，`.folio.json` 的 glued 记着",
    ]
    if problems:
        L += ["", "## 问题", ""] + [f"- {p}" for p in problems[:100]]
    os.makedirs(os.path.dirname(report), exist_ok=True)
    with open(report, "w", encoding="utf-8") as f:
        f.write("\n".join(L) + "\n")


if __name__ == "__main__":
    main()
