"""仓库级契约、工业配置、Justfile 宿主边界与文档断链校验器自测。"""

from __future__ import annotations

import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
CHECK_DOCS = REPO / "scripts" / "check-docs.py"


class TestRepoInvariants(unittest.TestCase):
    def test_10_os_release_default_and_custom_brand(self) -> None:
        script = REPO / "mkosi.finalize.d" / "10-os-release"
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            (root / "etc").mkdir()
            r1 = subprocess.run(
                ["bash", str(script)],
                env={"PATH": os.environ["PATH"], "BUILDROOT": str(root)},
                text=True,
                capture_output=True,
            )
            self.assertEqual(r1.returncode, 0, r1.stderr)
            os_rel = (root / "etc/os-release").read_text(encoding="utf-8")
            self.assertIn('NAME="PraxOS"', os_rel)
            self.assertIn("ID=praxos", os_rel)
            self.assertIn('ID_LIKE="ubuntu debian"', os_rel)
            self.assertIn("UBUNTU_CODENAME=resolute", os_rel)

            r2 = subprocess.run(
                ["bash", str(script)],
                env={"PATH": os.environ["PATH"], "BUILDROOT": str(root), "BRAND_NAME": "CustomOS"},
                text=True,
                capture_output=True,
            )
            self.assertEqual(r2.returncode, 0, r2.stderr)
            self.assertIn('NAME="CustomOS"', (root / "etc/os-release").read_text(encoding="utf-8"))

    def test_15_permissions_creates_overlay_dir_and_modes(self) -> None:
        script = REPO / "mkosi.finalize.d" / "15-permissions"
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            r = subprocess.run(
                ["bash", str(script)],
                env={"PATH": os.environ["PATH"], "BUILDROOT": str(root)},
                text=True,
                capture_output=True,
            )
            self.assertEqual(r.returncode, 0, r.stderr)
            overlay_dir = root / "var/lib/overlay-root"
            self.assertTrue(overlay_dir.is_dir())
            self.assertEqual(overlay_dir.stat().st_mode & 0o777, 0o755)

    def test_excluded_prefs_cover_core_banned_packages(self) -> None:
        def normalize(path: Path) -> str:
            lines = [
                line.strip()
                for line in path.read_text(encoding="utf-8").splitlines()
                if line.strip() and not line.lstrip().startswith("#")
            ]
            return "\n".join(lines)

        pref_text = normalize(REPO / "mkosi.extra/etc/apt/preferences.d/10-excluded.pref")
        sandbox_pref = normalize(REPO / "mkosi.sandbox/etc/apt/preferences.d/10-excluded.pref")
        self.assertEqual(pref_text, sandbox_pref, "运行时与沙箱期 APT 屏蔽策略必须一致")
        for pkg in ("snapd", "firefox", "thunderbird", "cloud-init", "yaru-*", "whoopsie", "unattended-upgrades"):
            self.assertIn(pkg, pref_text)

    def test_industrial_and_desktop_dropins(self) -> None:
        self.assertIn(
            "RuntimeWatchdogSec=30s",
            (REPO / "mkosi.extra/etc/systemd/system.conf.d/90-watchdog.conf").read_text(encoding="utf-8"),
        )
        self.assertIn(
            "IdleAction=ignore",
            (REPO / "mkosi.extra/etc/systemd/logind.conf.d/90-no-idle-suspend.conf").read_text(encoding="utf-8"),
        )
        self.assertFalse((REPO / "mkosi.extra/etc/systemd/sleep.conf.d/90-no-suspend.conf").exists())
        power = (REPO / "mkosi.profiles/desktop/mkosi.extra/usr/share/glib-2.0/schemas/90-rk3588-power.gschema.override").read_text(encoding="utf-8")
        self.assertIn("idle-dim=false", power)
        screenlock = (REPO / "mkosi.profiles/desktop/mkosi.extra/usr/share/glib-2.0/schemas/90-rk3588-screenlock.gschema.override").read_text(encoding="utf-8")
        self.assertIn("idle-delay=uint32 0", screenlock)
        self.assertIn("disable-lock-screen=true", screenlock)

    def test_justfile_host_recipes_not_wrapped_in_container(self) -> None:
        justfile = (REPO / "Justfile").read_text(encoding="utf-8")
        self.assertNotIn("just in-container just robot-debs", justfile)
        self.assertNotIn("just in-container just chromium-deb", justfile)

    def test_nfpm_templates_render_cleanly(self) -> None:
        for path in sorted((REPO / "packages").rglob("nfpm.yaml")):
            rendered = re.sub(r"@[A-Z0-9_]+@", "placeholder", path.read_text(encoding="utf-8"))
            for key in ("name:", "arch:", "version:", "maintainer:", "description:", "contents:"):
                self.assertRegex(rendered, rf"(?m)^{key}", f"{path} 缺少 {key}")

    def test_check_docs_positive_and_negative(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            (root / "docs").mkdir()
            (root / "README.md").write_text(
                "# PraxOS 主页\n\n"
                "## 快速开始\n\n"
                "- [指南](docs/Guide.md#安装步骤)\n"
                "- [同页锚点](#快速开始)\n"
                "- [外部链接](https://example.com/ok)\n"
                "- `忽略行内代码 [坏](missing.md)`\n",
                encoding="utf-8",
            )
            (root / "docs/Guide.md").write_text(
                "# 指南\n\n## 安装步骤\n\n### 重复标题\n\n### 重复标题\n\n[返回](../README.md)\n[重复](#重复标题-1)\n",
                encoding="utf-8",
            )
            ok = subprocess.run([sys.executable, str(CHECK_DOCS), "--root", str(root)], text=True, capture_output=True)
            self.assertEqual(ok.returncode, 0, ok.stderr + ok.stdout)

            # 负向 1：大小写错误
            (root / "README.md").write_text("# 根\n[坏大小写](docs/guide.md)\n", encoding="utf-8")
            bad_case = subprocess.run([sys.executable, str(CHECK_DOCS), "--root", str(root)], text=True, capture_output=True)
            self.assertEqual(bad_case.returncode, 1)

            # 负向 2：锚点不存在
            (root / "README.md").write_text("# 根\n[坏锚点](docs/Guide.md#不存在)\n", encoding="utf-8")
            bad_anchor = subprocess.run([sys.executable, str(CHECK_DOCS), "--root", str(root)], text=True, capture_output=True)
            self.assertEqual(bad_anchor.returncode, 1)

            # 负向 3：路径越出仓库根目录
            (root / "README.md").write_text("# 根\n[越界](../outside.md)\n", encoding="utf-8")
            bad_escape = subprocess.run([sys.executable, str(CHECK_DOCS), "--root", str(root)], text=True, capture_output=True)
            self.assertEqual(bad_escape.returncode, 1)


if __name__ == "__main__":
    unittest.main()
