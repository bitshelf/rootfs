#!/usr/bin/env python3
"""本地 Markdown 文档断链、路径大小写与中英文标题锚点校验器（仅依赖 Python 标准库）。

参考 qualcomm/qbox/scripts/check-docs.py 设计：只读不写、不执行外部命令、不访问网络。
"""

from __future__ import annotations

import argparse
import os
import re
import sys
import unicodedata
from dataclasses import dataclass
from pathlib import Path
from urllib.parse import unquote, urlsplit

SKIP_DIRS = {".git", ".tools", ".work", "out", "mkosi.cache", "mkosi.pkgcache", "mkosi.packages"}
DISCOVERY_TREES = ("docs", "tests")
ROOT_DOCS = ("README.md", "CONTRIBUTING.md", "SECURITY.md")

FENCE_RE = re.compile(r"^\s{0,3}(`{3,}|~{3,})")
ATX_HEADING_RE = re.compile(r"^\s{0,3}(#{1,6})[ \t]+(.+?)(?:[ \t]+#+[ \t]*)?$")
REF_DEF_RE = re.compile(r'^\s{0,3}\[([^\]]+)\]:\s*<?([^\s>]+)>?')
INLINE_CODE_RE = re.compile(r"(`+)([^`]*?)\1")
INLINE_LINK_RE = re.compile(r"!?\[([^\]]*)\]\(([^)\n]+)\)")
REF_LINK_RE = re.compile(r"!?\[([^\]]+)\]\[([^\]]*)\]")


@dataclass(frozen=True)
class Problem:
    file: Path
    line: int
    message: str


def inside(path: Path, root: Path) -> bool:
    try:
        path.relative_to(root)
        return True
    except ValueError:
        return False


def discover_markdown(root: Path) -> list[Path]:
    found: set[Path] = set()
    for name in ROOT_DOCS:
        p = root / name
        if p.is_file() and not p.is_symlink():
            found.add(p)
    for tree in DISCOVERY_TREES:
        base = root / tree
        if not base.is_dir():
            continue
        for cur, dirs, files in os.walk(base):
            dirs[:] = sorted(d for d in dirs if d not in SKIP_DIRS)
            for fn in sorted(files):
                if fn.endswith(".md"):
                    p = Path(cur) / fn
                    if p.is_file() and inside(p.resolve(), root):
                        found.add(p)
    return sorted(found)


def strip_inline_code(line: str) -> str:
    return INLINE_CODE_RE.sub(lambda m: " " * len(m.group(0)), line)


def heading_slug(text: str) -> str:
    # 剥离 Markdown 行内修饰（保留行内代码与链接显示文本）
    cleaned = re.sub(r"!\[([^\]]*)\]\([^)]+\)", r"\1", text)
    cleaned = re.sub(r"\[([^\]]+)\]\([^)]+\)", r"\1", cleaned)
    cleaned = cleaned.replace("`", "").replace("*", "").replace("_", "")
    out: list[str] = []
    for ch in cleaned.strip().lower():
        if ch in (" ", "\t", "-"):
            out.append("-")
            continue
        cat = unicodedata.category(ch)
        if cat[0] in ("L", "N"):
            out.append(ch)
    return "".join(out).strip("-")


def collect_headings(md_path: Path) -> set[str]:
    slugs: set[str] = set()
    counts: dict[str, int] = {}
    in_fence = False
    fence_char = ""
    for line in md_path.read_text(encoding="utf-8", errors="replace").splitlines():
        m_fence = FENCE_RE.match(line)
        if m_fence:
            marker = m_fence.group(1)
            if not in_fence:
                in_fence, fence_char = True, marker[0]
            elif marker[0] == fence_char:
                in_fence = False
            continue
        if in_fence:
            continue
        m_h = ATX_HEADING_RE.match(line)
        if not m_h:
            continue
        base = heading_slug(m_h.group(2))
        if not base:
            continue
        idx = counts.get(base, 0)
        counts[base] = idx + 1
        slugs.add(base if idx == 0 else f"{base}-{idx}")
    return slugs


def check_exact_case_path(root: Path, target_rel: Path) -> Path | None:
    cur = root
    for part in target_rel.parts:
        if part in ("", "."):
            continue
        if part == "..":
            cur = cur.parent
            if not inside(cur, root):
                return None
            continue
        try:
            entries = {e.name for e in os.scandir(cur)}
        except OSError:
            return None
        if part not in entries:
            return None
        cur = cur / part
    return cur if cur.exists() else None


def resolve_local_target(root: Path, source_file: Path, raw_path: str) -> Path | None:
    decoded = unquote(raw_path)
    if decoded.startswith("/"):
        rel = Path(decoded.lstrip("/"))
        return check_exact_case_path(root, rel)
    try:
        joined = (source_file.parent / decoded)
        # 逐段检查（先规范化 '..' 再相对 root 核对精确大小写）
        norm = Path(os.path.normpath(joined))
    except OSError:
        return None
    if not inside(norm, root):
        return None
    return check_exact_case_path(root, norm.relative_to(root))


def parse_destination(raw: str) -> str:
    dest = raw.strip()
    if dest.startswith("<") and ">" in dest:
        dest = dest[1:dest.index(">")].strip()
    else:
        dest = dest.split()[0]
    return dest


def scan_file(root: Path, md_path: Path, headings_cache: dict[Path, set[str]]) -> tuple[int, int, list[Problem]]:
    lines = md_path.read_text(encoding="utf-8", errors="replace").splitlines()
    refs: dict[str, tuple[int, str]] = {}
    in_fence = False
    fence_char = ""
    for idx, line in enumerate(lines, 1):
        m_fence = FENCE_RE.match(line)
        if m_fence:
            marker = m_fence.group(1)
            if not in_fence:
                in_fence, fence_char = True, marker[0]
            elif marker[0] == fence_char:
                in_fence = False
            continue
        if in_fence:
            continue
        m_ref = REF_DEF_RE.match(line)
        if m_ref:
            refs[m_ref.group(1).strip().lower()] = (idx, m_ref.group(2).strip())

    local_checked = 0
    external_skipped = 0
    problems: list[Problem] = []

    def verify_target(lineno: int, dest: str) -> None:
        nonlocal local_checked, external_skipped
        if not dest:
            return
        parsed = urlsplit(dest)
        if parsed.scheme in ("http", "https", "mailto", "tel", "irc"):
            external_skipped += 1
            return
        if parsed.scheme:
            external_skipped += 1
            return

        local_checked += 1
        path_part = parsed.path
        fragment = unquote(parsed.fragment)

        if not path_part:
            target_file = md_path
        else:
            resolved = resolve_local_target(root, md_path, path_part)
            if resolved is None:
                problems.append(Problem(md_path, lineno, f"本地路径不存在、大小写不匹配或越出仓库根：{dest}"))
                return
            target_file = resolved

        if fragment and target_file.is_file() and target_file.suffix.lower() == ".md":
            if target_file not in headings_cache:
                headings_cache[target_file] = collect_headings(target_file)
            frag_norm = fragment.lower()
            if frag_norm not in headings_cache[target_file]:
                problems.append(Problem(md_path, lineno, f"找不到标题锚点 '#{fragment}'（目标：{target_file.relative_to(root)}）"))

    in_fence = False
    fence_char = ""
    for idx, raw_line in enumerate(lines, 1):
        m_fence = FENCE_RE.match(raw_line)
        if m_fence:
            marker = m_fence.group(1)
            if not in_fence:
                in_fence, fence_char = True, marker[0]
            elif marker[0] == fence_char:
                in_fence = False
            continue
        if in_fence:
            continue
        if REF_DEF_RE.match(raw_line):
            continue

        line = strip_inline_code(raw_line)
        for m in INLINE_LINK_RE.finditer(line):
            dest = parse_destination(m.group(2))
            verify_target(idx, dest)
        for m in REF_LINK_RE.finditer(line):
            ref_id = (m.group(2) or m.group(1)).strip().lower()
            if ref_id in refs:
                verify_target(idx, refs[ref_id][1])

    for lineno, target in refs.values():
        verify_target(lineno, target)

    return local_checked, external_skipped, problems


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path.cwd(), help="待检查仓库根目录（默认当前目录）")
    args = parser.parse_args()

    try:
        root = args.root.resolve(strict=True)
    except OSError as exc:
        print(f"check-docs: 无法解析根目录 {args.root}: {exc}", file=sys.stderr)
        return 2

    if not (root / "README.md").is_file():
        print(f"check-docs: 根目录下找不到 README.md：{root}", file=sys.stderr)
        return 2

    md_files = discover_markdown(root)
    headings_cache: dict[Path, set[str]] = {}
    total_local = 0
    total_external = 0
    all_problems: list[Problem] = []

    for md_path in md_files:
        local_cnt, ext_cnt, probs = scan_file(root, md_path, headings_cache)
        total_local += local_cnt
        total_external += ext_cnt
        all_problems.extend(probs)

    for p in all_problems:
        print(f"BROKEN {p.file.relative_to(root)}:{p.line}: {p.message}", file=sys.stderr)

    print(
        f"check-docs: 扫描 {len(md_files)} 个 Markdown 文件，"
        f"校验 {total_local} 条本地链接，跳过 {total_external} 条外部链接，"
        f"发现 {len(all_problems)} 处断链"
    )
    print("check-docs: 说明：仅校验仓库本地路径、大小写与 Markdown 标题锚点，不抓取外部 URL。")
    return 1 if all_problems else 0


if __name__ == "__main__":
    raise SystemExit(main())
