#!/usr/bin/env python3
"""重建 Mac 侧栏拖放用的测试文库（在 Folio 的容器 Documents 里，Mac 调试版沙盒读得到）。

    python3 tools/sidebar-test/make-test-library.py

建出来：
  SidebarTest/  收件箱、甲（甲一、甲二/甲二子）、乙、己、三个项目丙（蓝）丁（绿叶）戊（月亮，带戊一）
  SidebarExt/   外一、外二（当外部文件夹挂：-FolioExternalFolder，会记进外部文件夹列表，测完右键「从侧栏移除」）
  ImportTest/   导入测试.md（从访达拖进侧栏测导入）
打开：-FolioLibraryPath ~/Library/Containers/com.ethanys.folio/Data/Documents/SidebarTest
已有的这三个文件夹会先删掉。
"""
import json
import os
import shutil

D = os.path.expanduser('~/Library/Containers/com.ethanys.folio/Data/Documents')
root, ext, imp = (os.path.join(D, n) for n in ('SidebarTest', 'SidebarExt', 'ImportTest'))


def sheet(folder, name):
    os.makedirs(folder, exist_ok=True)
    with open(os.path.join(folder, name + '.md'), 'w') as f:
        f.write(f'# {name}\n\n测试文稿 {name}。\n')


def meta(folder, d):
    with open(os.path.join(folder, '.folio.json'), 'w') as f:
        json.dump(d, f, ensure_ascii=False, indent=1)


for p in (root, ext, imp):
    shutil.rmtree(p, ignore_errors=True)
for group, subs in [('收件箱', []), ('甲', ['甲一', '甲二']), ('乙', []), ('丙', []), ('丁', []), ('戊', ['戊一']), ('己', [])]:
    folder = os.path.join(root, group)
    sheet(folder, group + '的第一篇')
    sheet(folder, group + '的第二篇')
    for sub in subs:
        sheet(os.path.join(folder, sub), sub + '的稿')
sheet(os.path.join(root, '甲', '甲二', '甲二子'), '最里面')
meta(root, {'order': ['收件箱/', '甲/', '乙/', '丙/', '丁/', '戊/', '己/'], 'projectOrder': ['丙', '丁', '戊'], 'sheets': {}})
meta(os.path.join(root, '丙'), {'order': [], 'project': {'icon': 'book.closed', 'color': 'blue'}, 'sheets': {}})
meta(os.path.join(root, '丁'), {'order': [], 'project': {'icon': 'leaf', 'color': 'green'}, 'sheets': {}})
meta(os.path.join(root, '戊'), {'order': ['戊一/'], 'project': {'icon': 'moon.stars'}, 'sheets': {}})
for g in ('外一', '外二'):
    sheet(os.path.join(ext, g), g + '的稿')
sheet(ext, '外部根上的稿')
os.makedirs(imp)
with open(os.path.join(imp, '导入测试.md'), 'w') as f:
    f.write('# 导入测试\n\n从访达拖进来的。\n')
print('建好了：', root)
