#!/usr/bin/env python3
"""生成发布溯源清单 build-info.json 与标准 SHA256SUMS 校验文件（仅依赖 Python 标准库）。"""

from __future__ import annotations

import argparse
import csv
import hashlib
import json
import os
import re
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
TOOLCHAIN_KEYS = ("uv_version", "python_version", "mkosi_version", "just_version", "nfpm_version")
EXCLUDED_ARTIFACTS = {"build-info.json", "SHA256SUMS"}


def fail(message: str) -> None:
    print(f"release-manifest: 错误：{message}", file=sys.stderr)
    sys.exit(2)


def run_git(repo: Path, *args: str) -> str | None:
    res = subprocess.run(
        ["git", "-C", str(repo), *args],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
        check=False,
    )
    return res.stdout.strip() if res.returncode == 0 else None


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def parse_toolchain(justfile: Path) -> dict[str, str]:
    if not justfile.is_file():
        return {}
    text = justfile.read_text(encoding="utf-8", errors="replace")
    found: dict[str, str] = {}
    for key in TOOLCHAIN_KEYS:
        m = re.search(rf'^export\s+{re.escape(key)}\s*:=\s*"([^"]+)"', text, re.M)
        if m:
            found[key] = m.group(1)
    return found


def parse_licenses(path: Path) -> dict[str, object] | None:
    if not path.is_file():
        return None
    with path.open("r", encoding="utf-8", newline="") as f:
        reader = csv.DictReader(f, delimiter="\t")
        if reader.fieldnames != [
            "package",
            "version",
            "architecture",
            "license",
            "source",
            "proprietary_binary",
        ]:
            fail(f"licenses.tsv 表头不符：{reader.fieldnames}")
        total = 0
        proprietary: list[str] = []
        unknown = 0
        for row in reader:
            total += 1
            flag = (row.get("proprietary_binary") or "").strip()
            if flag == "yes":
                proprietary.append(row["package"])
            elif flag == "unknown":
                unknown += 1
    return {
        "licenses_file": path.name,
        "packages_total": total,
        "proprietary_packages": sorted(set(proprietary)),
        "unknown_license_count": unknown,
    }


def parse_flags(items: list[str]) -> dict[str, str]:
    flags: dict[str, str] = {}
    for item in items:
        if "=" not in item:
            fail(f"--build-flag 格式应为 KEY=VALUE：{item}")
        key, value = item.split("=", 1)
        if not key:
            fail(f"--build-flag 键不能为空：{item}")
        flags[key] = value
    return flags


def resolve_source_date_epoch(explicit: int | None, repo: Path) -> int:
    if explicit is not None:
        return explicit
    env_val = os.environ.get("SOURCE_DATE_EPOCH")
    if env_val and env_val.isdigit():
        return int(env_val)
    git_ts = run_git(repo, "log", "-1", "--format=%ct")
    if git_ts and git_ts.isdigit():
        return int(git_ts)
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--release-dir", type=Path, required=True, help="发布产物目录（如 out/release）")
    parser.add_argument("--output", type=Path, help="输出的 JSON 路径（默认 <release-dir>/build-info.json）")
    parser.add_argument("--checksums", type=Path, help="输出的校验和文件（默认 <release-dir>/SHA256SUMS）")
    parser.add_argument("--licenses", type=Path, help="licenses.tsv 路径（默认 <release-dir>/licenses.tsv）")
    parser.add_argument("--justfile", type=Path, default=REPO / "Justfile", help="提取钉死工具链版本的 Justfile")
    parser.add_argument("--kernel-release", default="", help="内核版本字符串（可选）")
    parser.add_argument("--build-flag", action="append", default=[], help="构建开关 KEY=VALUE，可重复")
    parser.add_argument("--source-date-epoch", type=int, default=None, help="确定性构建时间戳")
    parser.add_argument("--git-ref", default="", help="覆盖 Git 分支或标签名")
    parser.add_argument("--git-sha", default="", help="覆盖 Git 提交 SHA")
    args = parser.parse_args()

    release_dir: Path = args.release_dir
    if not release_dir.is_dir():
        fail(f"发布目录不存在：{release_dir}")

    output_path = args.output or (release_dir / "build-info.json")
    checksums_path = args.checksums or (release_dir / "SHA256SUMS")
    licenses_path = args.licenses or (release_dir / "licenses.tsv")

    excluded_names = set(EXCLUDED_ARTIFACTS) | {output_path.name, checksums_path.name}
    files = sorted(
        p for p in release_dir.iterdir()
        if p.is_file() and p.name not in excluded_names
    )
    if not files:
        fail(f"发布目录下没有可用产物文件：{release_dir}")

    artifacts = []
    checksum_lines = []
    for artifact in files:
        digest = sha256_file(artifact)
        artifacts.append({
            "name": artifact.name,
            "sha256": digest,
            "size_bytes": artifact.stat().st_size,
        })
        checksum_lines.append(f"{digest}  {artifact.name}\n")

    git_sha = args.git_sha or run_git(REPO, "rev-parse", "HEAD") or "unknown"
    git_ref = (
        args.git_ref
        or run_git(REPO, "describe", "--tags", "--exact-match")
        or run_git(REPO, "rev-parse", "--abbrev-ref", "HEAD")
        or "unknown"
    )
    git_dirty = bool(run_git(REPO, "status", "--porcelain"))

    manifest = {
        "schema_version": 1,
        "project": "PraxOS",
        "target": "rk3588",
        "git": {
            "dirty": git_dirty,
            "ref": git_ref,
            "sha": git_sha,
        },
        "source_date_epoch": resolve_source_date_epoch(args.source_date_epoch, REPO),
        "toolchain": parse_toolchain(args.justfile),
        "kernel_release": args.kernel_release or None,
        "build_flags": parse_flags(args.build_flag),
        "compliance": parse_licenses(licenses_path),
        "artifacts": artifacts,
    }

    checksums_path.parent.mkdir(parents=True, exist_ok=True)
    checksums_path.write_text("".join(checksum_lines), encoding="utf-8")
    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    print(f"已生成 {output_path} 与 {checksums_path}（共 {len(artifacts)} 个产物）")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
