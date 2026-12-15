"""scripts/release-manifest.py 单元测试（build-info.json、SHA256SUMS、合规统计与异常拦截）。"""

from __future__ import annotations

import hashlib
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "scripts" / "release-manifest.py"


class TestReleaseManifest(unittest.TestCase):
    def test_generates_deterministic_manifest_and_checksums(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            rel = Path(d)
            boot = rel / "boot-r1.img"
            boot.write_bytes(b"boot-payload")
            rootfs = rel / "rootfs.img"
            rootfs.write_bytes(b"erofs-payload-1234")
            tsv = rel / "licenses.tsv"
            tsv.write_text(
                "package\tversion\tarchitecture\tlicense\tsource\tproprietary_binary\n"
                "bash\t5.2\tarm64\tGPL-3.0+\tbash\tno\n"
                "libmali-valhall-g610\t1.10\tarm64\tProprietary\tlibmali\tyes\n"
                "mystery\t1.0\tarm64\t-\tmystery\tunknown\n",
                encoding="utf-8",
            )

            args = [
                sys.executable,
                str(SCRIPT),
                "--release-dir",
                str(rel),
                "--kernel-release",
                "6.12.81-rk3588",
                "--build-flag",
                "LAB=0",
                "--build-flag",
                "UBOOT=stock",
                "--source-date-epoch",
                "1700000000",
                "--git-ref",
                "v1.0.0",
                "--git-sha",
                "deadbeef",
            ]
            r1 = subprocess.run(args, text=True, capture_output=True)
            self.assertEqual(r1.returncode, 0, r1.stderr)
            out1 = (rel / "build-info.json").read_text(encoding="utf-8")
            sum1 = (rel / "SHA256SUMS").read_text(encoding="utf-8")

            # 二次执行（目录中已存在 build-info.json 与 SHA256SUMS）应排除它们并输出逐字节一致结果
            r2 = subprocess.run(args, text=True, capture_output=True)
            self.assertEqual(r2.returncode, 0, r2.stderr)
            self.assertEqual((rel / "build-info.json").read_text(encoding="utf-8"), out1)
            self.assertEqual((rel / "SHA256SUMS").read_text(encoding="utf-8"), sum1)

            data = json.loads(out1)
            self.assertEqual(data["schema_version"], 1)
            self.assertEqual(data["project"], "PraxOS")
            self.assertEqual(data["target"], "rk3588")
            self.assertEqual(data["source_date_epoch"], 1700000000)
            self.assertEqual(data["kernel_release"], "6.12.81-rk3588")
            self.assertEqual(data["toolchain"]["mkosi_version"], "27.1")
            self.assertEqual(data["compliance"]["packages_total"], 3)
            self.assertEqual(data["compliance"]["proprietary_packages"], ["libmali-valhall-g610"])
            self.assertEqual(data["compliance"]["unknown_license_count"], 1)

            by_name = {a["name"]: a for a in data["artifacts"]}
            self.assertEqual(set(by_name.keys()), {"boot-r1.img", "licenses.tsv", "rootfs.img"})
            self.assertEqual(by_name["rootfs.img"]["sha256"], hashlib.sha256(b"erofs-payload-1234").hexdigest())
            self.assertIn(f"{by_name['boot-r1.img']['sha256']}  boot-r1.img", sum1)

    def test_negative_missing_or_empty_release_dir(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            empty_dir = Path(d) / "empty"
            empty_dir.mkdir()
            r_empty = subprocess.run(
                [sys.executable, str(SCRIPT), "--release-dir", str(empty_dir)],
                text=True,
                capture_output=True,
            )
            self.assertNotEqual(r_empty.returncode, 0)

            r_miss = subprocess.run(
                [sys.executable, str(SCRIPT), "--release-dir", str(Path(d) / "missing")],
                text=True,
                capture_output=True,
            )
            self.assertNotEqual(r_miss.returncode, 0)


if __name__ == "__main__":
    unittest.main()
