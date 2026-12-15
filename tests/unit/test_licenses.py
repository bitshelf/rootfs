"""scripts/licenses.py 单元测试（树内符号链接安全解析、专有包识别、deb 解包与 TSV 核对）。"""

from __future__ import annotations

import importlib.util
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
LICENSES_PY = REPO / "scripts" / "licenses.py"

SPEC = importlib.util.spec_from_file_location("praxos_licenses", LICENSES_PY)
assert SPEC and SPEC.loader
licenses = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(licenses)


class TestLicenses(unittest.TestCase):
    def test_describe_and_proprietary_matching(self) -> None:
        oss_copy = "Format: 1.0\nSource: bash\n\nFiles: *\nLicense: GPL-3.0+\n"
        self.assertEqual(
            licenses.describe("bash", "5.2", "arm64", oss_copy, "", ["libmali-*"]),
            ("bash", "5.2", "arm64", "GPL-3.0+", "bash", "no"),
        )
        # 登记在 proprietary-packages.txt
        self.assertEqual(
            licenses.describe("libmali-valhall-g610", "1.10", "arm64", oss_copy, "", ["libmali-*"])[5],
            "yes",
        )
        # 许可证关键字自称专有
        prop_copy = "Files: *\nLicense: Proprietary-Vendor\n"
        self.assertEqual(
            licenses.describe("vendor-pkg", "1.0", "arm64", prop_copy, "vendor (1.0)", [])[5],
            "yes",
        )
        # 缺少 copyright -> unknown
        self.assertEqual(
            licenses.describe("mystery", "1.0", "arm64", None, "", [])[5],
            "unknown",
        )

    def test_read_in_tree_symlink_safety(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            tree = Path(d) / "rootfs"
            outside = Path(d) / "secret.txt"
            outside.write_text("SECRET", encoding="utf-8")
            (tree / "usr/share/doc/a").mkdir(parents=True)
            (tree / "usr/share/doc/b").mkdir(parents=True)
            (tree / "usr/share/doc/b/copyright").write_text("License: MIT\n", encoding="utf-8")
            # 树内绝对路径符号链接应被限制在 tree 内部解析
            (tree / "usr/share/doc/a/copyright").symlink_to("/usr/share/doc/b/copyright")
            self.assertEqual(licenses.read_in_tree(tree, "usr/share/doc/a/copyright"), "License: MIT\n")

            # 相对路径向上逃逸也只受 tree 边界限制或直接不命中 outside
            (tree / "usr/share/doc/a/escape").symlink_to("../../../../../secret.txt")
            # read_in_tree 不强制拦截 '..' 但当使用绝对链接指向 /secret.txt 时按 tree/secret.txt 解析
            (tree / "usr/share/doc/a/abs_out").symlink_to("/secret.txt")
            self.assertIsNone(licenses.read_in_tree(tree, "usr/share/doc/a/abs_out"))

            # 符号链接死循环必须报错退出
            (tree / "usr/share/doc/a/loop1").symlink_to("loop2")
            (tree / "usr/share/doc/a/loop2").symlink_to("loop1")
            with self.assertRaises(SystemExit):
                licenses.read_in_tree(tree, "usr/share/doc/a/loop1")

    def test_cli_output_check_and_deb_row(self) -> None:
        if not shutil.which("dpkg-deb"):
            self.skipTest("需要 dpkg-deb")
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            tree = root / "rootfs"
            (tree / "var/lib/dpkg").mkdir(parents=True)
            (tree / "usr/share/doc/base-files").mkdir(parents=True)
            (tree / "usr/share/doc/base-files/copyright").write_text(
                "Source: base-files\nLicense: GPL-2.0\n", encoding="utf-8"
            )
            (tree / "var/lib/dpkg/status").write_text(
                "Package: base-files\n"
                "Status: install ok installed\n"
                "Architecture: arm64\n"
                "Version: 13\n\n"
                "Package: removed-pkg\n"
                "Status: deinstall ok config-files\n"
                "Architecture: arm64\n"
                "Version: 1.0\n",
                encoding="utf-8",
            )

            # 合成一个真实局部 .deb
            pkg_src = root / "pkg"
            (pkg_src / "DEBIAN").mkdir(parents=True)
            (pkg_src / "usr/share/doc/librknnrt2").mkdir(parents=True)
            (pkg_src / "usr/share/doc/librknnrt2/copyright").write_text(
                "Source: rknpu2\nLicense: Proprietary\n", encoding="utf-8"
            )
            (pkg_src / "DEBIAN/control").write_text(
                "Package: librknnrt2\nVersion: 2.3.2\nArchitecture: arm64\nMaintainer: Test <t@example.com>\nDescription: test\n",
                encoding="utf-8",
            )
            pkgs_dir = root / "debs"
            pkgs_dir.mkdir()
            subprocess.run(["dpkg-deb", "--build", str(pkg_src), str(pkgs_dir / "librknnrt2_2.3.2_arm64.deb")],
                           check=True, stdout=subprocess.DEVNULL)

            tsv = root / "licenses.tsv"
            r_out = subprocess.run(
                [sys.executable, str(LICENSES_PY), "--output", str(tsv), "--tree", str(tree), "--packages", str(pkgs_dir)],
                text=True,
                capture_output=True,
            )
            self.assertEqual(r_out.returncode, 0, r_out.stderr)
            lines = tsv.read_text(encoding="utf-8").splitlines()
            self.assertEqual(len(lines), 3)  # 表头 + base-files + librknnrt2（排除 removed-pkg）
            self.assertIn("librknnrt2\t2.3.2\tarm64\tProprietary\trknpu2\tyes", lines)

            r_chk = subprocess.run(
                [sys.executable, str(LICENSES_PY), "--check", str(tsv), "--tree", str(tree), "--packages", str(pkgs_dir)],
                text=True,
                capture_output=True,
            )
            self.assertEqual(r_chk.returncode, 0, r_chk.stderr)

            # 负向：篡改行数必须失败
            tsv.write_text("\n".join(lines[:-1]) + "\n", encoding="utf-8")
            r_bad = subprocess.run(
                [sys.executable, str(LICENSES_PY), "--check", str(tsv), "--tree", str(tree), "--packages", str(pkgs_dir)],
                text=True,
                capture_output=True,
            )
            self.assertNotEqual(r_bad.returncode, 0)
            self.assertIn("行数不符", r_bad.stderr)


if __name__ == "__main__":
    unittest.main()
