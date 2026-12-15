"""scripts/lib.sh 单元测试（env_pairs / env_get / vars / is_offline / offline / load_env）。"""

from __future__ import annotations

import os
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
LIB_SH = REPO / "scripts" / "lib.sh"


def run_lib(script: str, env_extra: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": "/tmp"}
    if env_extra:
        env.update(env_extra)
    cmd = f'. "{LIB_SH}"\n{script}'
    return subprocess.run(["bash", "-euo", "pipefail", "-c", cmd], env=env, text=True, capture_output=True)


class TestLibSh(unittest.TestCase):
    def test_env_pairs_and_env_get(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            env_file = Path(d) / "sample.env"
            env_file.write_text(
                "\n"
                "# comment\n"
                "  RK_CHIP=rk3588\n"
                'export BRAND="PraxOS"\n'
                "SINGLE='hello world'\n"
                "INLINE=val # trailing comment\n"
                "BAD LINE\n",
                encoding="utf-8",
            )
            r = run_lib(
                f'env_pairs "{env_file}"\n'
                f'echo "CHIP=$(env_get "{env_file}" RK_CHIP)"\n'
                f'echo "BRAND=$(env_get "{env_file}" BRAND)"\n'
                f'echo "SINGLE=$(env_get "{env_file}" SINGLE)"\n'
                f'echo "INLINE=$(env_get "{env_file}" INLINE)"\n'
            )
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertIn("CHIP=rk3588", r.stdout)
            self.assertIn("BRAND=PraxOS", r.stdout)
            self.assertIn("SINGLE=hello world", r.stdout)
            self.assertIn("INLINE=val", r.stdout)

            miss = run_lib(f'env_get "{env_file}" NO_SUCH_KEY')
            self.assertNotEqual(miss.returncode, 0)

    def test_vars_precedence_and_validation(self) -> None:
        # 默认值 < 环境变量 < 命令行参数
        r = run_lib(
            'vars LAB=0 REV=1 NAME=default -- REV=2 NAME=cli\n'
            'echo "$LAB:$REV:$NAME"',
            env_extra={"LAB": "1", "REV": "9"},
        )
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout.strip(), "1:2:cli")

        # 负向：未声明变量必须拒绝
        bad_var = run_lib('vars LAB=0 -- UNKNOWN=1')
        self.assertNotEqual(bad_var.returncode, 0)
        self.assertIn("UNKNOWN", bad_var.stderr)

        # 负向：非 NAME=VALUE 位置参数必须拒绝
        bad_fmt = run_lib('vars LAB=0 -- positional')
        self.assertNotEqual(bad_fmt.returncode, 0)

    def test_offline_and_is_offline(self) -> None:
        r = run_lib(
            'for v in "" 0 false no off; do is_offline "$v" && exit 1; done\n'
            'for v in 1 true yes on; do is_offline "$v" || exit 1; done\n'
            'offline\n'
            'echo "$UV_OFFLINE|$HTTPS_PROXY|$https_proxy|$NO_PROXY"'
        )
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(
            r.stdout.strip(),
            "1|http://127.0.0.1:9|http://127.0.0.1:9|localhost,127.0.0.1",
        )


if __name__ == "__main__":
    unittest.main()
