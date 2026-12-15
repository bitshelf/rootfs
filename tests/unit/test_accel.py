"""packages/accel/accel.py 与包清单一致性单元测试。"""

from __future__ import annotations

import importlib.util
import json
import tempfile
import tomllib
import unittest
from pathlib import Path
from unittest import mock

REPO = Path(__file__).resolve().parents[2]
ACCEL_PY = REPO / "packages" / "accel" / "accel.py"

SPEC = importlib.util.spec_from_file_location("praxos_accel", ACCEL_PY)
assert SPEC and SPEC.loader
accel = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(accel)


class TestAccel(unittest.TestCase):
    def test_natural_and_elf_checks(self) -> None:
        self.assertLess(accel.natural("2.4.2"), accel.natural("2.4.10"))
        with tempfile.TemporaryDirectory() as d:
            arm_elf = Path(d) / "libfoo.so"
            # 20 字节 ELF64 LE AArch64 (e_machine = 0x00b7 LE -> b"\xb7\x00")
            arm_elf.write_bytes(b"\x7fELF\x02\x01\x01" + b"\x00" * 11 + b"\xb7\x00")
            x86_elf = Path(d) / "libx86.so"
            x86_elf.write_bytes(b"\x7fELF\x02\x01\x01" + b"\x00" * 11 + b"\x3e\x00")
            txt = Path(d) / "readme.txt"
            txt.write_text("not an elf", encoding="utf-8")

            self.assertTrue(accel.is_elf(arm_elf))
            self.assertTrue(accel.is_aarch64(arm_elf))
            self.assertTrue(accel.is_elf(x86_elf))
            self.assertFalse(accel.is_aarch64(x86_elf))
            self.assertFalse(accel.is_elf(txt))

    def test_notice_text_and_depend_problems(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            hdr = Path(d) / "api.h"
            hdr.write_text(
                "/*\n * Copyright 2026 Vendor.\n * All rights reserved.\n */\n#pragma once\n",
                encoding="utf-8",
            )
            self.assertEqual(accel.notice_text(hdr), "Copyright 2026 Vendor. All rights reserved.")

            root = Path(d) / "pkgroot"
            (root / "usr/lib").mkdir(parents=True)
            so = root / "usr/lib/libfoo.so"
            so.write_bytes(b"\x7fELF" + b"\x00" * 16)

            with mock.patch.object(
                accel, "elf_needs", return_value=({"libc.so.6", "libdrm.so.2"}, {"GLIBC_2.34"})
            ):
                # 正常覆盖
                self.assertEqual(
                    accel.depend_problems([so], {"Depends": "libc6 (>= 2.34), libdrm2 (>= 2.4.89)"}, root),
                    [],
                )
                # 负向：glibc 下限过低与缺失 libdrm2
                probs = accel.depend_problems([so], {"Depends": "libc6 (>= 2.17)"}, root)
                self.assertEqual(len(probs), 2)

    def test_packages_toml_controls_and_trial_evidence_consistent(self) -> None:
        comps = tomllib.loads((REPO / "packages/accel/packages.toml").read_text(encoding="utf-8"))["component"]
        self.assertGreaterEqual(len(comps), 5)
        expected = set(accel.expected_packages())
        evidence = json.loads((REPO / "packages/accel/trial-install.json").read_text(encoding="utf-8"))
        self.assertEqual(set(evidence.get("packages", {}).keys()), expected)

        for comp in comps:
            cdir = REPO / "packages/accel" / comp["name"]
            self.assertTrue(cdir.is_dir())
            for ctrl in cdir.glob("*.control"):
                meta = dict(accel.fields(ctrl.read_text(encoding="utf-8")))
                self.assertEqual(meta.get("Architecture"), "arm64", str(ctrl))
                self.assertTrue(meta.get("Package"), str(ctrl))
                self.assertTrue((cdir / f"{meta['Package']}.install").is_file(), str(ctrl))


if __name__ == "__main__":
    unittest.main()
