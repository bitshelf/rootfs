"""boards/rk3588/common.sh 单元测试（分区表扩容、幂等与异常拒绝、内核命令行拼装）。"""

from __future__ import annotations

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
LIB_SH = REPO / "scripts" / "lib.sh"
COMMON_SH = REPO / "boards" / "rk3588" / "common.sh"

SAMPLE_PARAMETER = """\
FIRMWARE_VER: 1.0
MACHINE_MODEL: RK3588
CMDLINE: mtdparts=rk29xxnand:0x00002000@0x00004000(uboot),0x00002000@0x00006000(misc),0x00020000@0x00008000(boot),0x00040000@0x00028000(recovery),0x00010000@0x00068000(backup),0x00040000@0x00078000(oem),0x01c00000@0x000b8000(rootfs),0x00000000@0x01cb8000(userdata:grow)
uuid:rootfs=614e0000-0000-4b53-8000-1d28000054a9
"""

# 注意最后一项在官方 parameter.txt 里使用 '-' 表示自动增长
SAMPLE_PARAMETER_GROW = SAMPLE_PARAMETER.replace("0x00000000@0x01cb8000(userdata:grow)", "-@0x01cb8000(userdata:grow)")


def run_common(script: str, sdk_root: Path | None = None) -> subprocess.CompletedProcess[str]:
    env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": "/tmp"}
    if sdk_root is not None:
        env["sdk_root"] = str(sdk_root)
    cmd = f'. "{LIB_SH}"\nsdk_root="${{sdk_root:-$REPO/..}}"\n. "{COMMON_SH}"\n{script}'
    return subprocess.run(["bash", "-euo", "pipefail", "-c", cmd], env=env, text=True, capture_output=True)


class TestBoardCommon(unittest.TestCase):
    def test_param_load_and_grow_boot_idempotent(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "parameter.txt"
            p.write_text(SAMPLE_PARAMETER_GROW, encoding="utf-8")

            r = run_common(
                f'param_load "{p}"\n'
                'echo "UD=$(part_index userdata)"\n'
                'echo "BOOT_SEC=$(part_sectors boot)"\n'
                f'param_grow_boot "{p}" 0x40000 rootfs > "{d}/p2.txt"\n'
                f'param_grow_boot "{d}/p2.txt" 0x40000 rootfs > "{d}/p3.txt"\n'
                f'cmp -s "{d}/p2.txt" "{d}/p3.txt" || exit 1\n'
                f'param_load "{d}/p2.txt"\n'
                'echo "NEW_BOOT=$(part_sectors boot)"\n'
                'echo "NEW_ROOTFS=$(part_sectors rootfs)"\n'
                'echo "UD_START=${PART_START[$(($(part_index userdata) - 1))]}"\n'
            )
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertIn("UD=8", r.stdout)
            self.assertIn("BOOT_SEC=131072", r.stdout)
            self.assertIn("NEW_BOOT=262144", r.stdout)
            # rootfs 原 0x01c00000 (29360128) - 0x20000 (131072) = 29229056
            self.assertIn("NEW_ROOTFS=29229056", r.stdout)
            self.assertIn("UD_START=0x01cb8000", r.stdout)

            # 自动增长分区调 part_sectors 应报错
            grow_err = run_common(f'param_load "{p}" && part_sectors userdata')
            self.assertNotEqual(grow_err.returncode, 0)

    def test_param_grow_boot_negative_cases(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            # 1. 分区存在空洞必须拒绝挪动
            gap = Path(d) / "gap.txt"
            gap.write_text(
                SAMPLE_PARAMETER_GROW.replace("0x00040000@0x00028000(recovery)", "0x00040000@0x00029000(recovery)"),
                encoding="utf-8",
            )
            r_gap = run_common(f'param_grow_boot "{gap}" 0x40000 rootfs')
            self.assertNotEqual(r_gap.returncode, 0)

            # 2. donor 空间不足必须拒绝
            small = Path(d) / "small.txt"
            small.write_text(
                SAMPLE_PARAMETER_GROW.replace("0x01c00000@0x000b8000(rootfs)", "0x00010000@0x000b8000(rootfs)"),
                encoding="utf-8",
            )
            r_small = run_common(f'param_grow_boot "{small}" 0x40000 rootfs')
            self.assertNotEqual(r_small.returncode, 0)

            # 3. 缩小 boot 必须拒绝
            p = Path(d) / "normal.txt"
            p.write_text(SAMPLE_PARAMETER_GROW, encoding="utf-8")
            r_shrink = run_common(f'param_grow_boot "{p}" 0x10000 rootfs')
            self.assertNotEqual(r_shrink.returncode, 0)

    def test_board_cmdline_and_missing_uuid(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "parameter.txt"
            p.write_text(SAMPLE_PARAMETER_GROW, encoding="utf-8")
            r = run_common(f'board_cmdline "bootimg=1" "{p}"')
            self.assertEqual(r.returncode, 0, r.stderr)
            tokens = r.stdout.strip().split()
            self.assertIn("systemd.gpt_auto=0", tokens)
            self.assertIn("rd.overlay=PARTLABEL=userdata", tokens)
            self.assertIn("root=PARTUUID=614e0000-0000-4b53-8000-1d28000054a9", tokens)
            self.assertIn("rootfstype=erofs", tokens)
            self.assertIn("bootimg=1", tokens)
            self.assertNotIn("ro", tokens)

            # 缺少 uuid:rootfs 必须失败
            no_uuid = Path(d) / "nouuid.txt"
            no_uuid.write_text(SAMPLE_PARAMETER_GROW.splitlines()[0] + "\n", encoding="utf-8")
            r_fail = run_common(f'board_cmdline "bootimg=1" "{no_uuid}"')
            self.assertNotEqual(r_fail.returncode, 0)

    def test_bootargs_has_ro_with_dtc(self) -> None:
        if not (shutil.which("dtc") and shutil.which("fdtget") and shutil.which("fdtput")):
            self.skipTest("需要 dtc/fdtget/fdtput 工具")
        with tempfile.TemporaryDirectory() as d:
            dts = Path(d) / "t.dts"
            dtb = Path(d) / "t.dtb"
            dts.write_text('/dts-v1/;\n/ {\n  chosen {\n    bootargs = "console=ttyFIQ0 rw";\n  };\n};\n', encoding="utf-8")
            subprocess.run(["dtc", "-I", "dts", "-O", "dtb", "-o", str(dtb), str(dts)], check=True)
            r_rw = run_common(f'bootargs_has_ro "{dtb}"')
            self.assertNotEqual(r_rw.returncode, 0)

            subprocess.run(["fdtput", "-t", "s", str(dtb), "/chosen", "bootargs", "console=ttyFIQ0 ro rw"], check=True)
            r_ro = run_common(f'bootargs_has_ro "{dtb}"')
            self.assertEqual(r_ro.returncode, 0)


if __name__ == "__main__":
    unittest.main()
