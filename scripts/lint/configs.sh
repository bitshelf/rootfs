#!/usr/bin/env bash
# 配置文件、配方、打包模板与 GitHub Actions 工作流静态校验。
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
cd "$REPO"

just_bin="${REPO}/.tools/bin/just"
if [ ! -x "$just_bin" ]; then
    just_bin="$(command -v just || true)"
fi
[ -n "$just_bin" ] || { echo "错误：找不到 just 可执行文件" >&2; exit 1; }
"$just_bin" --summary >/dev/null
echo "just: 配方解析通过"

python3 - <<'PY'
import configparser
import json
import re
import sys
import tomllib
from pathlib import Path

errors: list[str] = []

# 1. packages/accel/packages.toml 与 control/install 一致性
toml_path = Path("packages/accel/packages.toml")
data = tomllib.loads(toml_path.read_text(encoding="utf-8"))
comps = data.get("component", [])
if not comps:
    errors.append("packages/accel/packages.toml 缺少 [[component]]")
for c in comps:
    for key in ("name", "kind", "sdk", "version", "copyright"):
        if key not in c:
            errors.append(f"packages.toml 组件缺少 {key}: {c}")
    cdir = Path("packages/accel") / c["name"]
    controls = list(cdir.glob("*.control"))
    if not controls:
        errors.append(f"组件 {c['name']} 缺少 .control 文件")
    for ctrl in controls:
        txt = ctrl.read_text(encoding="utf-8")
        fields = {}
        for line in txt.splitlines():
            if ":" in line and not line[:1].isspace():
                k, v = line.split(":", 1)
                fields[k.strip()] = v.strip()
        for req in ("Package", "Version", "Architecture", "Maintainer", "Description"):
            if not fields.get(req):
                errors.append(f"{ctrl}: 缺少 {req} 字段")
        if fields.get("Architecture") != "arm64":
            errors.append(f"{ctrl}: Architecture 应为 arm64，实际 {fields.get('Architecture')}")
        pkg_name = fields.get("Package")
        if pkg_name and not (cdir / f"{pkg_name}.install").is_file():
            errors.append(f"{ctrl}: 缺少配套的 {pkg_name}.install")

# 2. trial-install.json
trial = json.loads(Path("packages/accel/trial-install.json").read_text(encoding="utf-8"))
if "packages" not in trial or not trial["packages"]:
    errors.append("packages/accel/trial-install.json 缺少 packages 记录")

# 3. seeds.conf
for lineno, raw in enumerate(Path("boards/rk3588/pack/seeds.conf").read_text(encoding="utf-8").splitlines(), 1):
    line = raw.strip()
    if not line or line.startswith("#"):
        continue
    if not re.fullmatch(r"[A-Za-z0-9_-]+\s+ext4\s+(max|[0-9]+[MK])\s+[A-Za-z0-9_-]+", line):
        errors.append(f"boards/rk3588/pack/seeds.conf:{lineno}: 无法解析的行 '{line}'")

# 4. proprietary-packages.txt
prop_lines = [
    l.strip() for l in Path("compliance/proprietary-packages.txt").read_text(encoding="utf-8").splitlines()
    if l.strip() and not l.strip().startswith("#")
]
if not prop_lines:
    errors.append("compliance/proprietary-packages.txt 不能为空")

# 5. cmdline.d/*.conf 不得含独立 ro
for conf in sorted(Path("boards/rk3588/cmdline.d").glob("*.conf")):
    tokens = re.sub(r"#.*", "", conf.read_text(encoding="utf-8")).split()
    if "ro" in tokens:
        errors.append(f"{conf}: 内核命令行片段不得包含单独的 ro")
    if not tokens:
        errors.append(f"{conf}: 内容为空")

# 6. mkosi 配置节格式检查（mkosi 允许同键多行如 Packages= 与重复配置文件段落）
mkosi_files = [Path("mkosi.conf")] + sorted(Path("mkosi.conf.d").glob("*.conf")) + sorted(
    Path("mkosi.profiles").glob("*/mkosi.conf")
)
for mf in mkosi_files:
    parser = configparser.ConfigParser(interpolation=None, strict=False, allow_no_value=True)
    # 兼容 mkosi 的续行列表
    try:
        parser.read_string(mf.read_text(encoding="utf-8"))
    except configparser.Error as exc:
        errors.append(f"{mf}: 配置语法错误: {exc}")

# 7. nfpm.yaml 模板校验（替换 @...@ 后校验 YAML/必需字段）
try:
    import yaml  # type: ignore
except ImportError:
    yaml = None

for nfpm in sorted(Path("packages").rglob("nfpm.yaml")):
    rendered = re.sub(r"@[A-Z0-9_]+@", "placeholder", nfpm.read_text(encoding="utf-8"))
    if yaml is not None:
        try:
            doc = yaml.safe_load(rendered)
        except Exception as exc:
            errors.append(f"{nfpm}: YAML 解析失败: {exc}")
            continue
        for req in ("name", "arch", "version", "maintainer", "description", "contents"):
            if req not in doc:
                errors.append(f"{nfpm}: 缺少必要字段 {req}")
    else:
        for req in ("name:", "arch:", "version:", "maintainer:", "description:", "contents:"):
            if not re.search(rf"^{req}", rendered, re.M):
                errors.append(f"{nfpm}: 缺少必要字段 {req[:-1]}")

# 8. GitHub Actions 工作流防插值注入安全检查（不可在 run: 内直接出现 github.event / inputs 等表达式）
wf_dir = Path(".github/workflows")
if wf_dir.is_dir():
    unsafe_expr = re.compile(r"\$\{\{\s*(github\.event\.|inputs\.|github\.head_ref|github\.ref_name)")
    for wf in sorted(wf_dir.glob("*.yml")) + sorted(wf_dir.glob("*.yaml")):
        raw_wf = wf.read_text(encoding="utf-8")
        if yaml is not None:
            try:
                wf_doc = yaml.safe_load(raw_wf)
            except Exception as exc:
                errors.append(f"{wf}: YAML 解析失败: {exc}")
                continue
            jobs = (wf_doc or {}).get("jobs", {})
            for jname, jbody in (jobs or {}).items():
                for idx, step in enumerate((jbody or {}).get("steps", []) or []):
                    run_cmd = (step or {}).get("run", "")
                    if isinstance(run_cmd, str) and (m := unsafe_expr.search(run_cmd)):
                        errors.append(f"{wf} ({jname} step {idx}): run 内不得直接插值 {m.group(0)}，请通过 env: 传递")

if errors:
    print("\n".join(f"FAIL  {e}" for e in errors), file=sys.stderr)
    sys.exit(1)

print("configs: packages.toml / mkosi / nfpm / seeds / cmdline / workflows 静态检查通过")
PY

if [ -d ".github/workflows" ]; then
    if command -v actionlint >/dev/null 2>&1; then
        actionlint
        echo "actionlint: GitHub Actions 工作流校验通过"
    else
        if [ "${REQUIRE_ACTIONLINT:-0}" = "1" ]; then
            echo "错误：REQUIRE_ACTIONLINT=1，但 actionlint 未安装" >&2
            exit 1
        fi
        echo "提示：未安装 actionlint，跳过工作流深度校验"
    fi
fi
