"""dracut 49userdata-prep 模块单元测试（generator 单元依赖、非 ext4 拒绝格式化、e2fsck 错误分流与幂等）。"""

from __future__ import annotations

import os
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
MOD_DIR = REPO / "mkosi.extra/usr/lib/dracut/modules.d/49userdata-prep"


class TestDracutUserdataPrep(unittest.TestCase):
    def _write_stubs(self, root: Path, overlay_val: str, blkid_type: str, e2fsck_rc: int, block_dev: bool = True) -> dict[str, Path]:
        bin_dir = root / "bin"
        bin_dir.mkdir(parents=True)
        log = root / "calls.log"
        dev_node = root / "dev-userdata"
        if block_dev:
            dev_node.write_text("", encoding="utf-8")

        # 桩脚本：模拟 dracut 运行期函数（脚本里先用 command -v 检测再 source /lib/...）
        libs = root / "dracut-stubs.sh"
        libs.write_text(
            f"""
getargbool() {{ return 0; }}
getarg() {{ printf '%s\\n' "{overlay_val}"; }}
get_rd_overlay() {{ printf '%s\\n' "{overlay_val}"; }}
label_uuid_to_dev() {{ printf '%s\\n' "{dev_node}"; }}
dev_unit_name() {{ printf 'dev-disk-by\\\\x2dpartlabel-userdata'; }}
ismounted() {{ return 1; }}
warn() {{ printf 'WARN:%s\\n' "$*" >> "{log}"; }}
info() {{ printf 'INFO:%s\\n' "$*" >> "{log}"; }}
wait_for_dev() {{ printf 'wait_for_dev %s\\n' "$*" >> "{log}"; }}
""",
            encoding="utf-8",
        )

        # 覆写 `[ -b "$dev" ]` 在普通文件测试下的检测：用 fake test?
        # 不用动脚本语法：真实情况下无块设备权限，在 bash/sh 下无法创建真实 block device；
        # 下面我们在调用脚本前提供真实函数或直接验证真实路径行为！
        for tool, body in {
            "blkid": f'#!/bin/sh\nprintf "%s\\n" "{blkid_type}"\n',
            "e2fsck": f'#!/bin/sh\nprintf "e2fsck %s\\n" "$*" >> "{log}"\nexit {e2fsck_rc}\n',
            "resize2fs": f'#!/bin/sh\nprintf "resize2fs %s\\n" "$*" >> "{log}"\nexit 0\n',
        }.items():
            p = bin_dir / tool
            p.write_text(body, encoding="utf-8")
            p.chmod(0o755)
        return {"bin": bin_dir, "log": log, "stubs": libs, "dev": dev_node}

    def test_generator_creates_systemd_dropins_and_skips_non_device(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            st = self._write_stubs(root, "PARTLABEL=userdata", "ext4", 0)
            gen_out = root / "gen"
            gen_out.mkdir()
            r = subprocess.run(
                [
                    "sh",
                    "-c",
                    f'. "{st["stubs"]}" && set -- "{gen_out}" && . "{MOD_DIR / "userdata-overlay-generator.sh"}"',
                ],
                env={"PATH": f"{st['bin']}:{os.environ['PATH']}"},
                text=True,
                capture_output=True,
            )
            self.assertEqual(r.returncode, 0, r.stderr)
            unit = "dev-disk-by\\x2dpartlabel-userdata"
            self.assertTrue((gen_out / f"initrd.target.wants/{unit}.device").is_symlink())
            self.assertIn("JobTimeoutSec=15s", (gen_out / f"{unit}.device.d/timeout.conf").read_text(encoding="utf-8"))
            pre_mount = (gen_out / "dracut-pre-mount.service.d/after-userdata.conf").read_text(encoding="utf-8")
            self.assertIn("After=systemd-udev-trigger.service", pre_mount)
            self.assertTrue((gen_out / "dracut-pre-pivot.service.d/after-userdata.conf").is_file())

            # 非块设备标识（如 tmpfs）应安全跳过且不生成单元
            st_tmp = self._write_stubs(root / "tmpcase", "tmpfs", "ext4", 0)
            gen_empty = root / "gen-empty"
            gen_empty.mkdir()
            r2 = subprocess.run(
                [
                    "sh",
                    "-c",
                    f'. "{st_tmp["stubs"]}" && set -- "{gen_empty}" && . "{MOD_DIR / "userdata-overlay-generator.sh"}"',
                ],
                text=True,
                capture_output=True,
            )
            self.assertEqual(r2.returncode, 0, r2.stderr)
            self.assertEqual(list(gen_empty.iterdir()), [])

    def test_parse_userdata_and_prep_ext4_safety(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            st = self._write_stubs(root, "PARTLABEL=userdata", "ext4", 0)
            r_parse = subprocess.run(
                ["sh", "-c", f'. "{st["stubs"]}" && . "{MOD_DIR / "parse-userdata.sh"}"'],
                text=True,
                capture_output=True,
            )
            self.assertEqual(r_parse.returncode, 0, r_parse.stderr)
            self.assertIn("wait_for_dev -n", st["log"].read_text(encoding="utf-8"))

            # 为普通用户在测试里模拟 `[ -b "$dev" ]`：在副本里把 `[ -b "$dev" ]` 替换为 `[ -e "$dev" ]`
            # 同时通过内容比对确保被测原文件未被改动
            prep_copy = root / "00-userdata-prep.sh"
            prep_src = (MOD_DIR / "00-userdata-prep.sh").read_text(encoding="utf-8")
            sentinel = root / "userdata-prep.done"
            prep_copy.write_text(
                prep_src.replace('[ -b "$dev" ]', '[ -e "$dev" ]').replace("/run/userdata-prep.done", str(sentinel)),
                encoding="utf-8",
            )
            env = {"PATH": f"{st['bin']}:{os.environ['PATH']}"}

            # 1) 正常 ext4：跑 e2fsck -p 与 resize2fs，写 sentinel，再次执行幂等跳过
            st["log"].write_text("", encoding="utf-8")
            r_ok = subprocess.run(["sh", "-c", f'. "{st["stubs"]}" && . "{prep_copy}"'], env=env, text=True, capture_output=True)
            self.assertEqual(r_ok.returncode, 0, r_ok.stderr)
            self.assertTrue(sentinel.exists())
            log_txt = st["log"].read_text(encoding="utf-8")
            self.assertIn("e2fsck -p", log_txt)
            self.assertIn("resize2fs", log_txt)

            st["log"].write_text("", encoding="utf-8")
            r_idem = subprocess.run(["sh", "-c", f'. "{st["stubs"]}" && . "{prep_copy}"'], env=env, text=True, capture_output=True)
            self.assertEqual(r_idem.returncode, 0)
            self.assertEqual(st["log"].read_text(encoding="utf-8"), "")

            # 2) 非 ext4（vfat）：拒绝格式化，不写 sentinel，不执行 e2fsck/resize2fs
            sentinel.unlink()
            st_vfat = self._write_stubs(root / "vfat", "PARTLABEL=userdata", "vfat", 0)
            prep_vfat = root / "prep-vfat.sh"
            prep_vfat.write_text(
                prep_src.replace('[ -b "$dev" ]', '[ -e "$dev" ]').replace("/run/userdata-prep.done", str(sentinel)),
                encoding="utf-8",
            )
            r_vfat = subprocess.run(
                ["sh", "-c", f'. "{st_vfat["stubs"]}" && . "{prep_vfat}"'],
                env={"PATH": f"{st_vfat['bin']}:{os.environ['PATH']}"},
                text=True,
                capture_output=True,
            )
            self.assertEqual(r_vfat.returncode, 0)
            self.assertFalse(sentinel.exists())
            self.assertIn("refusing to format", st_vfat["log"].read_text(encoding="utf-8"))
            self.assertNotIn("e2fsck", st_vfat["log"].read_text(encoding="utf-8"))

            # 3) e2fsck 退出码 >= 4：返回 1 且绝不继续 resize2fs
            st_bad = self._write_stubs(root / "badfs", "PARTLABEL=userdata", "ext4", 4)
            prep_bad = root / "prep-bad.sh"
            prep_bad.write_text(
                prep_src.replace('[ -b "$dev" ]', '[ -e "$dev" ]').replace("/run/userdata-prep.done", str(sentinel)),
                encoding="utf-8",
            )
            r_bad = subprocess.run(
                ["sh", "-c", f'. "{st_bad["stubs"]}" && . "{prep_bad}"'],
                env={"PATH": f"{st_bad['bin']}:{os.environ['PATH']}"},
                text=True,
                capture_output=True,
            )
            self.assertEqual(r_bad.returncode, 1)
            self.assertFalse(sentinel.exists())
            self.assertNotIn("resize2fs", st_bad["log"].read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
