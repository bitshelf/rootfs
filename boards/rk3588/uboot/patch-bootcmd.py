#!/usr/bin/env python3
"""把板级 U-Boot 头文件里的启动扫描命令改成“只查启动介质的 userdata 分区”。

用法：patch-bootcmd.py <板级头文件> <userdata 分区号>

为什么不是一份补丁文件：补丁里的路径和包含卫哨都带厂商板名，仓库里不许出现；所以只在运行时
对 SDK 源码的副本动手。要改的只有两处（扫描命令、环境版本号），按内容定位、要求恰好命中一次，
比按行号打补丁稳；重复执行时命令已是目标状态，不再改动，也不再加版本号。

新命令相对旧命令增加 "<介质><编号>:<分区>" 标签，且不加 -H（no_hunter）：
bootdev_setup_iter() 见到带分区号的标签会置 BOOTFLOWIF_SINGLE_PARTITION 并只对
"<devtype><devnum>" 调用 bootdev_hunt()（仅初始化 mmc 块设备与分区表，跳过 USB、NVMe、
网络等无关总线），再只在这一个分区上找 /boot/extlinux/extlinux.conf；实测若加 -H 会跳过
bootdev_hunt() 导致 part_get_info 返回 -EPERM。扫描命令后面的回落命令（boot_fit 等）原样保留。
"""

import difflib
import re
import sys
from pathlib import Path

# 一行 C 字符串字面量："bootflow scan [-选项];"，前后可以有缩进和续行符
SCAN = re.compile(r'(?m)^(?P<ind>[ \t]*)"(?P<cmd>bootflow scan)(?P<flags> -[A-Za-z]+)?;"(?P<tail>[ \t]*\\?)$')
# 环境版本号：板级代码用它判断保存过的环境里是不是还留着旧的 bootcmd
VERSION = re.compile(r'(?m)^(?P<ind>[ \t]*)#define[ \t]+(?P<name>[A-Z0-9_]*ENV_VERSION)[ \t]+"(?P<num>\d+)"(?P<tail>[ \t]*)$')


def main() -> int:
    if len(sys.argv) != 3 or not sys.argv[2].isdigit():
        sys.exit(__doc__)
    path, part = Path(sys.argv[1]), sys.argv[2]
    text = path.read_text(encoding="utf-8")

    hits = list(SCAN.finditer(text))
    if len(hits) != 1:
        sys.exit(f"{path}: 要恰好有一行 bootflow scan 命令，找到 {len(hits)} 行")
    old = hits[0]
    letters = "".join(c for c in (old["flags"] or "-b") if c.isalpha() and c != "H")
    if "b" not in letters:
        letters += "b"
    flags = "-" + letters
    new_line = f'{old["ind"]}"bootflow scan {flags} ${{devtype}}${{devnum}}:{part};"{old["tail"]}'
    if new_line == old.group(0):
        print(f"{path}: 启动命令已是目标状态，未改动")
        return 0
    patched = text[: old.start()] + new_line + text[old.end() :]

    # 环境版本号加一：板级代码只在版本号对不上时才把 bootcmd 重置成新值，
    # 不加的话保存过旧环境的板子会继续用旧命令。
    ver = list(VERSION.finditer(patched))
    if len(ver) > 1:
        sys.exit(f"{path}: 环境版本号定义不止一处（{len(ver)}），不敢改")
    if ver:
        v = ver[0]
        patched = (
            patched[: v.start()]
            + f'{v["ind"]}#define {v["name"]} "{int(v["num"]) + 1}"{v["tail"]}'
            + patched[v.end() :]
        )

    path.write_text(patched, encoding="utf-8")
    sys.stdout.writelines(difflib.unified_diff(
        text.splitlines(keepends=True), patched.splitlines(keepends=True),
        fromfile=f"{path.name} (SDK)", tofile=f"{path.name} (patched)"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
