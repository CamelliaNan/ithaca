#!/usr/bin/env python3
"""把导入时降成纯文字的 Ulysses 内部链接（链到别的篇 / 标题的）恢复成 Folio 的标准 Markdown 链接。

用法：
    python3 tools/ulysses-import/restore_links.py --lib <Folio 文稿库> [--src <Ulysses Documents>] [--apply] [--backup <备份目录>]

- Ulysses 原库只读：只读 Content.xml。
- 不带 --apply 只列出要改什么；带了才写，写之前把原文件复制到 --backup，修改时间保持原样（改链接不算改稿）。
- 按 .folio.json 里的 ulysses_id 找到导出的那篇；导入后没改过的整篇重新生成（逐字一样，只多了链接），
  改过的只在链接文字在全篇里只出现一次时替换，其余跳过并列出来。
- 链到目标第一段（就是那篇的标题）的，写成链到整篇；链到中间某个标题的，带上 #小标题。
"""

import argparse
import importlib.util
import json
import os
import shutil
import sys
import xml.etree.ElementTree as ET

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("ulysses_import", os.path.join(HERE, "import.py"))
imp = importlib.util.module_from_spec(spec)
spec.loader.exec_module(imp)

UNSAFE = set(' ()<>#?%[]\\"`^{}|')


def encode(s):
    """和 Folio 的 SheetLinks.encode 一样：只编码会弄坏链接的字符，中文原样。"""
    out = []
    for ch in s:
        if ord(ch) < 0x20 or ord(ch) == 0x7F or ch in UNSAFE or ch.isspace():
            out.append("".join(f"%{b:02X}" for b in ch.encode("utf-8")))
        else:
            out.append(ch)
    return "".join(out)


def relative(from_file, to_file):
    rel = os.path.relpath(to_file, os.path.dirname(from_file))
    return "/".join(encode(p) for p in rel.split(os.sep))


def library_map(lib):
    """ulysses_id → 导出的 .md 路径。"""
    m = {}
    for dp, _, fn in os.walk(lib):
        if ".folio.json" not in fn or "/.folio-trash" in dp:
            continue
        man = json.load(open(os.path.join(dp, ".folio.json"), encoding="utf-8"))
        for name, meta in (man.get("sheets") or {}).items():
            if isinstance(meta, dict) and meta.get("ulysses_id"):
                m[meta["ulysses_id"]] = os.path.join(dp, name)
    return m


def ulysses_sheets(src):
    """Ulysses 库里所有篇（不含废纸篓）：id → 目录。"""
    out = {}
    for dp in imp.walk_sheets(src):
        if "Trash-ultrash" in dp:
            continue
        out[os.path.basename(dp)[: -len(".ulysses")]] = dp
    return out


def anchor_heading(sdir, anchor):
    """目标里带这个 anchor 的那段：(是不是第一段, 去掉 # 的标题文字)。"""
    root = ET.parse(os.path.join(sdir, "Content.xml")).getroot()
    paras = [p for p in root.iter("p")]
    first = next((p for p in paras if "".join(p.itertext()).strip()), None)
    for p in paras:
        if p.get("anchor") == anchor:
            sh = imp.Sheet(sdir)
            text = sh.inline(p).strip()
            return p is first, text
    return None, None


class LinkingSheet(imp.Sheet):
    """和导入时一样转换，只是链到别的篇的链接写成 [文字](相对路径#小标题)。"""

    def __init__(self, sdir, md_path, ids, sheets):
        super().__init__(sdir)
        self.md_path, self.ids, self.sheets = md_path, ids, sheets
        self.made = []

    def element(self, e):
        if e.get("kind") == "link":
            at = self.attrs(e)
            ref = self.attr_text(at.get("sheetRef"))
            if ref and not self.attr_text(at.get("URL")):
                target_id = ref[: -len(".ulysses")] if ref.endswith(".ulysses") else ref
                target_md = self.ids.get(target_id)
                if target_md:
                    inner = self.inline(e)
                    dest = relative(self.md_path, target_md)
                    anchor = self.attr_text(at.get("anchorRef"))
                    if anchor and target_id in self.sheets:
                        is_first, heading = anchor_heading(self.sheets[target_id], anchor)
                        if heading and not is_first:
                            dest += "#" + encode(heading)
                    self.made.append((inner, dest))
                    return f"[{inner}]({dest})"
        return super().element(e)


def main():
    ap = argparse.ArgumentParser(description="恢复 Ulysses 内部链接（只读原库）")
    ap.add_argument("--src", default=imp.DEFAULT_SRC)
    ap.add_argument("--lib", required=True, help="Folio 文稿库（iCloud 云盘里的 Folio 文件夹）")
    ap.add_argument("--apply", action="store_true")
    ap.add_argument("--backup", help="改之前的原文件放这（--apply 时必填，放在文稿库外面）")
    args = ap.parse_args()
    if args.apply and not args.backup:
        sys.exit("--apply 时要给 --backup")
    src, lib = os.path.abspath(args.src), os.path.abspath(args.lib)

    ids = library_map(lib)
    sheets = ulysses_sheets(src)
    changes = []
    for sid, sdir in sheets.items():
        xml_path = os.path.join(sdir, "Content.xml")
        if 'identifier="sheetRef"' not in open(xml_path, encoding="utf-8").read():
            continue
        md = ids.get(sid)
        if not md or not os.path.exists(md):
            print(f"跳过（文稿库里找不到这篇）：{sdir}")
            continue
        root = ET.parse(xml_path).getroot()
        old = imp.Sheet(sdir).convert(root)
        ls = LinkingSheet(sdir, md, ids, sheets)
        new = ls.convert(ET.parse(xml_path).getroot())
        current = open(md, encoding="utf-8").read()
        if current == old:
            result = new
        else:
            # 导入后改过：只换全篇唯一的那几处
            result = current
            for inner, dest in ls.made:
                if result.count(inner) == 1:
                    result = result.replace(inner, f"[{inner}]({dest})")
                else:
                    print(f"跳过（「{inner}」在 {md} 里不止一处或已经没了）")
        if result != current:
            changes.append((md, current, result, ls.made))

    for md, _, _, made in changes:
        print(os.path.relpath(md, lib))
        for inner, dest in made:
            print(f"   [{inner}]({dest})")
    if not changes:
        print("没有要恢复的链接")
        return
    if not args.apply:
        print(f"\n共 {len(changes)} 篇。加 --apply --backup <目录> 才会写。")
        return
    os.makedirs(args.backup, exist_ok=True)
    for md, _, result, _ in changes:
        st = os.stat(md)
        shutil.copy2(md, os.path.join(args.backup, os.path.basename(md)))
        with open(md, "w", encoding="utf-8") as f:
            f.write(result)
        os.utime(md, (st.st_atime, st.st_mtime))
    print(f"\n已写 {len(changes)} 篇，原文件在 {args.backup}")


if __name__ == "__main__":
    main()
