#!/usr/bin/env python3
"""修复 U-Boot bootdev_find_in_blk() 在单分区扫描模式下跳过 fs_set_blk_dev_with_part() 的问题。

用法：patch-bootdev.py <u-boot/boot/bootdev-uclass.c>

原逻辑把 BOOTFLOWIF_SINGLE_PARTITION 放在 `if ... else if ... else { fs_set_blk_dev_with_part(); }`
最顶层，导致单分区扫描（如 `bootflow scan -b mmc0:8`）跳过 fs_set_blk_dev_with_part()，当设备树配置单一
filename-prefixes 时首次 extlinux_read_bootflow() 因当前块设备未挂载而失败。
改动只让 BOOTFLOWIF_SINGLE_PARTITION 跳过 first_bootable 过滤，照常进入 fs_set_blk_dev_with_part()。
"""

import difflib
import re
import sys
from pathlib import Path

OLD_BLOCK = re.compile(
    r"""(?m)^(?P<ind>[ \t]*)if \(iter->flags & BOOTFLOWIF_SINGLE_PARTITION\) \{\n"""
    r"""[ \t]*/\*[^\n]*\*/\n"""
    r"""(?P=ind)\} else if \(!iter->part\) \{\n"""
    r"""(?P<mid>(?:.*\n)*?)"""
    r"""(?P=ind)\} else if \(iter->first_bootable > 0 && !info\.bootable\) \{\n"""
)

ALREADY = re.compile(
    r"""(?m)^[ \t]*\} else if \(!\(iter->flags & BOOTFLOWIF_SINGLE_PARTITION\) &&\n"""
    r"""[ \t]*iter->first_bootable > 0 && !info\.bootable\) \{"""
)


def main() -> int:
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    path = Path(sys.argv[1])
    text = path.read_text(encoding="utf-8")

    if ALREADY.search(text) and not OLD_BLOCK.search(text):
        print(f"{path}: bootdev_find_in_blk 已是目标状态，未改动")
        return 0

    matches = list(OLD_BLOCK.finditer(text))
    if len(matches) != 1:
        sys.exit(f"{path}: 期望恰好匹配 1 处 BOOTFLOWIF_SINGLE_PARTITION 分支，实际匹配 {len(matches)} 处")

    m = matches[0]
    ind = m.group("ind")
    mid = m.group("mid")
    replacement = (
        f"{ind}if (!iter->part) {{\n"
        f"{mid}"
        f"{ind}}} else if (!(iter->flags & BOOTFLOWIF_SINGLE_PARTITION) &&\n"
        f"{ind}\t   iter->first_bootable > 0 && !info.bootable) {{\n"
    )
    patched = text[: m.start()] + replacement + text[m.end() :]
    path.write_text(patched, encoding="utf-8")
    sys.stdout.writelines(
        difflib.unified_diff(
            text.splitlines(keepends=True),
            patched.splitlines(keepends=True),
            fromfile=f"{path.name} (SDK)",
            tofile=f"{path.name} (patched)",
        )
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
