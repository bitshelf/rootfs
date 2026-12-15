"""boards/rk3588/uboot/patch-{bootcmd,bootdev}.py 单元测试（幂等性与异常拦截）。"""

from __future__ import annotations

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
PATCH_BOOTCMD = REPO / "boards" / "rk3588" / "uboot" / "patch-bootcmd.py"
PATCH_BOOTDEV = REPO / "boards" / "rk3588" / "uboot" / "patch-bootdev.py"

SAMPLE_HEADER = """\
#ifndef __BOARD_H
#define __BOARD_H

#define BOARD_ENV_VERSION "3"
#define CFG_EXTRA_ENV_SETTINGS \\
    "bootcmd=" \\
    "bootflow scan -lbH;" \\
    "run boot_fit;"

#endif
"""

SAMPLE_BOOTDEV_C = """\
static int bootdev_find_in_blk(struct bootflow_iter *iter)
{
\tif (iter->flags & BOOTFLOWIF_SINGLE_PARTITION) {
\t\t/* skip */
\t} else if (!iter->part) {
\t\titer->cur_part = 0;
\t} else if (iter->first_bootable > 0 && !info.bootable) {
\t\treturn -EINVAL;
\t}
\treturn fs_set_blk_dev_with_part();
}
"""


class TestUBootPatches(unittest.TestCase):
    def test_patch_bootcmd_happy_and_preserves_fallback(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            hdr = Path(d) / "board.h"
            hdr.write_text(SAMPLE_HEADER, encoding="utf-8")

            r1 = subprocess.run([sys.executable, str(PATCH_BOOTCMD), str(hdr), "8"], text=True, capture_output=True)
            self.assertEqual(r1.returncode, 0, r1.stderr)
            patched = hdr.read_text(encoding="utf-8")
            self.assertIn('"bootflow scan -lb ${devtype}${devnum}:8;"', patched)
            self.assertNotIn("-H", patched)
            self.assertIn('#define BOARD_ENV_VERSION "4"', patched)
            self.assertIn('"run boot_fit;"', patched)

            # 即使没有 ENV_VERSION 的简洁头文件也应正常替换而不崩溃
            hdr_no_ver = Path(d) / "board-nover.h"
            hdr_no_ver.write_text('"bootflow scan -H;"\n"run boot_fit;"\n', encoding="utf-8")
            r2 = subprocess.run([sys.executable, str(PATCH_BOOTCMD), str(hdr_no_ver), "8"], text=True, capture_output=True)
            self.assertEqual(r2.returncode, 0, r2.stderr)
            self.assertIn('"bootflow scan -b ${devtype}${devnum}:8;"', hdr_no_ver.read_text(encoding="utf-8"))

    def test_patch_bootcmd_negative_zero_or_multi_hits(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            none_h = Path(d) / "none.h"
            none_h.write_text("#define X 1\n", encoding="utf-8")
            r0 = subprocess.run([sys.executable, str(PATCH_BOOTCMD), str(none_h), "8"], text=True, capture_output=True)
            self.assertNotEqual(r0.returncode, 0)
            self.assertEqual(none_h.read_text(encoding="utf-8"), "#define X 1\n")

            multi_h = Path(d) / "multi.h"
            multi_text = '"bootflow scan -lb;"\n"bootflow scan -lb;"\n'
            multi_h.write_text(multi_text, encoding="utf-8")
            r2 = subprocess.run([sys.executable, str(PATCH_BOOTCMD), str(multi_h), "8"], text=True, capture_output=True)
            self.assertNotEqual(r2.returncode, 0)
            self.assertEqual(multi_h.read_text(encoding="utf-8"), multi_text)

    def test_patch_bootdev_happy_idempotent_and_negative(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            cfile = Path(d) / "bootdev-uclass.c"
            cfile.write_text(SAMPLE_BOOTDEV_C, encoding="utf-8")

            r1 = subprocess.run([sys.executable, str(PATCH_BOOTDEV), str(cfile)], text=True, capture_output=True)
            self.assertEqual(r1.returncode, 0, r1.stderr)
            patched = cfile.read_text(encoding="utf-8")
            self.assertIn("} else if (!(iter->flags & BOOTFLOWIF_SINGLE_PARTITION) &&", patched)
            self.assertNotIn("if (iter->flags & BOOTFLOWIF_SINGLE_PARTITION) {", patched)

            r2 = subprocess.run([sys.executable, str(PATCH_BOOTDEV), str(cfile)], text=True, capture_output=True)
            self.assertEqual(r2.returncode, 0, r2.stderr)
            self.assertEqual(cfile.read_text(encoding="utf-8"), patched)

            # 负向：结构不匹配不改写文件且返回非 0
            bad = Path(d) / "bad.c"
            bad.write_text("int f(void) { return 0; }\n", encoding="utf-8")
            r_bad = subprocess.run([sys.executable, str(PATCH_BOOTDEV), str(bad)], text=True, capture_output=True)
            self.assertNotEqual(r_bad.returncode, 0)
            self.assertEqual(bad.read_text(encoding="utf-8"), "int f(void) { return 0; }\n")


if __name__ == "__main__":
    unittest.main()
