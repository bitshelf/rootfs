#!/usr/bin/env python3
"""生成或核对 licenses.tsv：包名、版本、架构、许可证、来源、是否含专有二进制。

数据来源只有两样：dpkg 的 status（包名、版本、架构）和 usr/share/doc/<包名>/copyright（许可证、来源）。
镜像树直接读文件；mkosi.packages/ 里的本地 deb 用 dpkg-deb 取同两样——解压交给 dpkg-deb 和 tar，
因为本地 deb 多半是 zstd 压缩，Python 自带的 tarfile 在旧版本上读不了。

只收集和整理，不下合规结论。proprietary_binary 一栏的取值：
  yes      许可证短名称里自称专有，或包名登记在 compliance/proprietary-packages.txt
  no       有许可证声明，且没有命中上面两条
  unknown  找不到 copyright 或其中的 License 字段
"""

import argparse
import fnmatch
import os
import re
import subprocess
import sys
from pathlib import Path

HEADER = ("package", "version", "architecture", "license", "source", "proprietary_binary")
PROPRIETARY = re.compile(r"proprietary|non[- ]?free|\bclosed\b", re.IGNORECASE)
NONE = "-"
REPO = Path(__file__).resolve().parent.parent


def fail(message):
    print(f"licenses: {message}", file=sys.stderr)
    sys.exit(2)


def fields(text):
    """解析 RFC822 风格文本，返回段落列表，每个段落是 [(字段名, 首行值), …]。续行是正文，不参与。"""
    paragraphs, current = [], []
    for line in text.splitlines() + [""]:
        if not line.strip():
            if current:
                paragraphs.append(current)
            current = []
        elif line[0].isspace():
            if current and not current[-1][1]:
                current[-1][1] = line.strip()
        elif ":" in line:
            key, _, value = line.partition(":")
            current.append([key.strip(), value.strip()])
    return paragraphs


def installed_packages(status):
    """dpkg 的 status 里只取真正装着的包。"""
    for paragraph in fields(status):
        entry = dict(paragraph)
        if entry.get("Status", "").endswith(" installed"):
            yield entry


def read_in_tree(tree, relative):
    """按镜像树自己的根解析符号链接后再读文件。
    不能用 realpath：树里的绝对链接指向的是树内路径，在宿主机上会被解析到宿主机的根。"""
    path = tree / relative
    for _ in range(40):
        if not path.is_symlink():
            return path.read_text(errors="replace") if path.is_file() else None
        target = os.readlink(path)
        path = path.parent / target if not os.path.isabs(target) else tree / target.lstrip("/")
    fail(f"符号链接嵌套过深：{tree / relative}")


def describe(package, version, arch, copyright_text, fallback_source, known):
    licenses, source = [], NONE
    for paragraph in fields(copyright_text or ""):
        for key, value in paragraph:
            if key == "Source" and source == NONE:
                source = value
            if key == "License" and value not in licenses:
                licenses.append(value)
    if source == NONE and fallback_source:
        source = re.sub(r"\s*\(.*\)\s*$", "", fallback_source)
    if not licenses:
        proprietary = "unknown"
    elif any(PROPRIETARY.search(name) for name in licenses) or any(fnmatch.fnmatchcase(package, p) for p in known):
        proprietary = "yes"
    else:
        proprietary = "no"
    return (package, version, arch, "; ".join(licenses) or NONE, source, proprietary)


def run(*command, stdin=None):
    result = subprocess.run(command, input=stdin, stdout=subprocess.PIPE, check=False)
    if result.returncode:
        fail(f"命令失败：{' '.join(command)}")
    return result.stdout


def deb_row(deb, known):
    """本地 deb：控制字段用 dpkg-deb -f，copyright 从数据包里按成员名取出来。"""
    control = dict(sum(fields(run("dpkg-deb", "-f", str(deb)).decode(errors="replace")), []))
    members = [line.split()[-1] for line in run("dpkg-deb", "-c", str(deb)).decode(errors="replace").splitlines()]
    copyrights = [m for m in members if re.fullmatch(r"\./usr/share/doc/[^/]+/copyright", m)]
    package = control.get("Package", deb.stem)
    wanted = f"./usr/share/doc/{package}/copyright"
    if wanted not in copyrights and len(copyrights) != 1:
        copyrights = []
    text = None
    if copyrights:
        data = run("dpkg-deb", "--fsys-tarfile", str(deb))
        text = run("tar", "-xOf", "-", copyrights[0], stdin=data).decode(errors="replace")
    return describe(package, control.get("Version", NONE), control.get("Architecture", NONE),
                    text, control.get("Source", ""), known)


def collect(trees, package_dirs, known):
    rows = {}
    for tree in trees:
        status = tree / "var/lib/dpkg/status"
        if not status.is_file():
            fail(f"{status} 不存在：这不是一棵装好 dpkg 的镜像树")
        for entry in installed_packages(status.read_text(errors="replace")):
            package = entry["Package"]
            copyright_text = read_in_tree(tree, f"usr/share/doc/{package}/copyright")
            row = describe(package, entry["Version"], entry["Architecture"], copyright_text,
                           entry.get("Source", ""), known)
            rows[row[:3]] = row
    for directory in package_dirs:
        for deb in sorted(directory.glob("*.deb")):
            row = deb_row(deb, known)
            rows.setdefault(row[:3], row)
    return sorted(rows.values())


def render(rows):
    def clean(value):
        return re.sub(r"[\t\r\n]+", " ", value)

    return "".join("\t".join(map(clean, row)) + "\n" for row in (HEADER, *rows))


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument("--output", type=Path, help="写入 TSV")
    action.add_argument("--check", type=Path, help="核对已有 TSV 的表头和行数")
    # 两个列表型选项都允许“一个选项带多个值”或“重复写”：配方把空格分隔的多棵树作为同一个 --tree 的值传下来。
    parser.add_argument("--tree", type=Path, action="append", nargs="+", default=[], help="镜像树，可重复，也可空格分隔多棵")
    parser.add_argument("--packages", type=Path, action="append", nargs="+", default=[], help="放本地 deb 的目录，可重复，也可空格分隔多个")
    parser.add_argument("--known", type=Path, default=REPO / "compliance/proprietary-packages.txt",
                        help="登记了含专有二进制的包名模式")
    args = parser.parse_args()
    # append 加 nargs 会得到二维列表，压平成一层
    args.tree = [tree for group in args.tree for tree in group]
    args.packages = [directory for group in args.packages for directory in group]
    if not args.tree:
        fail("至少要给一棵镜像树（--tree）")
    known = [line.strip() for line in args.known.read_text().splitlines()
             if line.strip() and not line.startswith("#")]
    expected = render(collect(args.tree, args.packages, known))

    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(expected)
        print(f"{args.output}：{len(expected.splitlines()) - 1} 个包")
        return

    # 核对分三步报错：表头、行数、内容。行数是别人核对的依据，所以单独说清楚。
    have = args.check.read_text().splitlines() if args.check.is_file() else []
    want = expected.splitlines()
    if not have or have[0] != want[0]:
        reason = "文件不存在" if not have else "表头与约定的不符"
    elif len(have) != len(want):
        reason = f"行数不符，实际 {len(have) - 1} 行，应为 {len(want) - 1} 行"
    elif have != want:
        reason = "行数一致，但内容与当前镜像树对不上"
    else:
        print(f"{args.check}：表头与行数一致（{len(want) - 1} 行）")
        return
    print(f"{args.check}：{reason}", file=sys.stderr)
    sys.exit(1)


if __name__ == "__main__":
    main()
