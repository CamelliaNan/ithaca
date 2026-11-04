#!/usr/bin/env python3
"""修正早先导入时没拆开的关键词。

Ulysses 把一篇的关键词存成一串、用英文逗号隔开（「甲,乙,丙」是三个关键词），
早先的导入脚本没拆，导出来成了一个长关键词。这里只改各文件夹 .folio.json 里的 keywords，
正文和别的附注都不动。

用法：
    python3 tools/ulysses-import/fix_keywords.py <文稿库> [--apply]
不加 --apply 只列出要改的，不写。
"""

import json
import os
import sys


def split(keywords):
    out = []
    for k in keywords:
        for part in k.split(","):
            part = part.strip()
            if part and part not in out:
                out.append(part)
    return out


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    root = os.path.abspath(sys.argv[1])
    apply = "--apply" in sys.argv
    changed = 0
    for d, dirs, files in os.walk(root):
        dirs[:] = [x for x in dirs if not x.startswith(".")]
        if ".folio.json" not in files:
            continue
        path = os.path.join(d, ".folio.json")
        with open(path, encoding="utf-8") as f:
            m = json.load(f)
        touched = False
        for name, meta in (m.get("sheets") or {}).items():
            ks = meta.get("keywords")
            if not ks or not any("," in k for k in ks):
                continue
            new = split(ks)
            print(f"{os.path.relpath(os.path.join(d, name), root)}: {ks} → {new}")
            meta["keywords"] = new
            touched = True
            changed += 1
        if touched and apply:
            tmp = path + ".tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(m, f, ensure_ascii=False, indent=1, sort_keys=True)
            os.replace(tmp, path)
    print(f"{'改了' if apply else '要改'} {changed} 篇")


if __name__ == "__main__":
    main()
