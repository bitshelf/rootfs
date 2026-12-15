#!/usr/bin/env bash
# 仓库卫生与防泄漏门禁：检查全部受控文件，防止板卡厂商名、本机路径、内网地址、凭据与二进制误入仓库。
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
cd "$REPO"

python3 - <<'PY'
import re
import subprocess
import sys
from pathlib import Path

repo = Path(".").resolve()
tracked = [
    p for p in subprocess.check_output(["git", "ls-files", "-z"], text=False).split(b"\x00")
    if p
]
paths = [p.decode("utf-8", errors="surrogateescape") for p in tracked]

# 用拼接构造敏感匹配正则，避免本校验脚本自身触发误报
vendor_re = re.compile(r"(myd[-_]?" + r"yr3588|" + r"yr3588)", re.IGNORECASE)
home_re = re.compile(r"/home/([a-z][a-z0-9_-]*)/")
private_ip_re = re.compile(r"192\.168\.")
account_re = re.compile(r"linaro" + r"@")
secret_re = re.compile(r"(BEGIN [A-Z ]*PRIVATE KEY|ghp_[A-Za-z0-9]{10,}|github_pat_[A-Za-z0-9_]{10,})")
banned_ext_re = re.compile(r"(^\.env$|\.(deb|img|tar|tar\.gz|tar\.xz|zst|qcow2|raw)$)", re.IGNORECASE)

# 以下路径用于自测或实现防泄漏匹配规则本身，仅豁免对测试用规则字面量的内容扫描
regex_self_files = {"scripts/lint/hygiene.sh", "tests/unit/test_repo_invariants.py"}

exec_required_dirs = (
    "scripts/lint/",
    "tests/ci/",
    "tests/dut/",
    "mkosi.finalize.d/",
)
exec_required_files = {
    "scripts/check-docs.py",
    "scripts/release-manifest.py",
}
sourced_shell_files = {
    "scripts/lib.sh",
    "boards/rk3588/common.sh",
    "packages/robot/bsp-ros2/files/etc/profile.d/ros2-rockchip.sh",
    "mkosi.extra/usr/lib/dracut/modules.d/49userdata-prep/00-userdata-prep.sh",
    "mkosi.extra/usr/lib/dracut/modules.d/49userdata-prep/parse-userdata.sh",
}

errors: list[str] = []

for rel in paths:
    if vendor_re.search(rel):
        errors.append(f"文件名包含禁止的厂商板名: {rel}")
    if banned_ext_re.search(rel):
        errors.append(f"受控文件包含禁止的二进制/本机文件类型: {rel}")

    full = repo / rel
    if not full.is_file() or full.is_symlink():
        continue
    raw = full.read_bytes()
    if b"\x00" in raw:
        continue  # 如 GPG keyring 等已知二进制元数据

    if b"\r\n" in raw:
        errors.append(f"检测到 CRLF 行尾（需改为 LF）: {rel}")

    text = raw.decode("utf-8", errors="replace")
    if rel not in regex_self_files:
        if m := vendor_re.search(text):
            errors.append(f"{rel}: 包含禁止的厂商名 ({m.group(0)})")
        for m in home_re.finditer(text):
            if m.group(1) != "builder":
                errors.append(f"{rel}: 包含硬编码宿主机路径 ({m.group(0)})")
        if private_ip_re.search(text):
            errors.append(f"{rel}: 包含内网 192.168.* 地址")
        if account_re.search(text):
            errors.append(f"{rel}: 包含开发机账号引用")
        if secret_re.search(text):
            errors.append(f"{rel}: 疑似包含私钥或令牌")

    is_exec_dir = rel in exec_required_files or any(rel.startswith(d) for d in exec_required_dirs) or (
        rel.startswith("mkosi.profiles/") and "/mkosi.finalize.d/" in rel
    )
    if is_exec_dir and rel not in sourced_shell_files:
        if not text.startswith("#!"):
            errors.append(f"{rel}: 缺少 #! shebang")
        if (full.stat().st_mode & 0o111) == 0:
            errors.append(f"{rel}: 缺少可执行权限 (+x)")

if errors:
    print("\n".join(f"FAIL  {e}" for e in errors), file=sys.stderr)
    sys.exit(1)

print(f"hygiene: 已扫描 {len(paths)} 个受控文件，零泄漏、零禁用二进制、行尾与权限规范。")
PY
