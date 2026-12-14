#!/usr/bin/env python3
"""加速包：把 Rockchip SDK 的 GPU、NPU、媒体库做成 arm64 deb，并核对它们。

只依赖 Python 标准库和构建容器里已有的命令（dpkg-deb、readelf、git、rsync，以及 uv 装的 cmake/ninja/meson）。
不用 debhelper：accel-debs 在构建容器里以普通用户运行，装不了 debhelper，
所以 debhelper 常做的几件事（按 ELF 依赖写 Depends、md5sums、ldconfig 触发器）这里各用几行自己做。

子命令，都由 just/accel.just 调用：
  build     按 packages.toml 构建组件，deb 写到 --packages 目录
  check     check-accel 的核对：架构、可读、copyright、ELF、依赖覆盖、与试装记录一致
  evidence  把一次试装的输出连同当前 deb 的指纹写成试装记录
"""

import argparse
import hashlib
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import textwrap
import tomllib
from datetime import datetime, timezone
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
ACCEL = REPO / "packages" / "accel"
WORK = REPO / ".work" / "accel"
SDK = Path(os.environ.get("SDK_ROOT", ""))
TRIPLET = "aarch64-linux-gnu"
# 打进 deb 的固定时间戳：同样的输入得到逐字节相同的包
EPOCH = "0"
# 影响几个包能不能装在一起的控制字段。试装记录只认这些字段和文件清单，不认版本号。
RELATIONS = ("Package", "Depends", "Pre-Depends", "Conflicts", "Breaks", "Replaces", "Provides")

# ELF 的 NEEDED → Ubuntu 里提供它的包。出现表外的库名就报错：那说明 SDK 的依赖变了，要人看一眼。
SONAME_PACKAGE = {
    "libc.so.6": "libc6", "libm.so.6": "libc6", "libmvec.so.1": "libc6", "libpthread.so.0": "libc6",
    "libdl.so.2": "libc6", "librt.so.1": "libc6", "libutil.so.1": "libc6", "libresolv.so.2": "libc6",
    "ld-linux-aarch64.so.1": "libc6",
    "libstdc++.so.6": "libstdc++6", "libgcc_s.so.1": "libgcc-s1", "libdrm.so.2": "libdrm2",
    "librockchip_mpp.so.1": "librockchip-mpp1",
}
# GLIBCXX_3.4.N 的 N → 首次带它的 GCC 版本，写成 libstdc++6 的版本下限。N 超出这张表就报错，让人补表。
GLIBCXX_GCC = {30: "12", 31: "13", 32: "13.2", 33: "14", 34: "15"}
FLOOR = {"libdrm2": "2.4.89", "librockchip-mpp1": "1.5.0"}  # Ubuntu 26.04 的 libdrm2 及 MPP 最低 ABI 下限

NEEDED = re.compile(r"\(NEEDED\)\s+Shared library: \[(.+?)\]")
VERSIONS = re.compile(r"^\s*(?:0x[0-9a-f]+:\s+)?Name: (\S+)\s+Flags:", re.M)


def die(message):
    sys.exit(f"accel: 错误：{message}")


def run(*cmd, env=None):
    """跑一条命令，返回 (退出码, 标准输出)；标准错误原样透传。"""
    result = subprocess.run([str(c) for c in cmd], env=env, text=True, stdout=subprocess.PIPE)
    return result.returncode, result.stdout


def sh(*cmd, env=None):
    """同 run()，但退出码非 0 就报错退出。"""
    code, out = run(*cmd, env=env)
    if code:
        die(f"命令失败（{code}）：{' '.join(map(str, cmd))}\n{out.strip()}")
    return out


def fresh(path):
    shutil.rmtree(path, ignore_errors=True)
    path.mkdir(parents=True)
    return path


def natural(text):
    """把 '2.4.10'、'14.3.rel1' 这类版本串拆成可比较的键。"""
    return [(0, int(t)) if t.isdigit() else (1, t) for t in re.split(r"[.\-_]", str(text))]


def sha256(path):
    with open(path, "rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


# ---------- ELF ----------

def is_elf(path):
    with open(path, "rb") as f:
        return f.read(4) == b"\x7fELF"


def is_aarch64(path):
    with open(path, "rb") as f:
        head = f.read(20)
    return len(head) == 20 and head[4] == 2 and head[18:20] == b"\xb7\x00"  # ELFCLASS64, EM_AARCH64


def elf_needs(path):
    """这个 ELF 需要的 soname 集合与符号版本集合（readelf 只列它确实引用的版本）。"""
    text = sh("readelf", "-d", "-V", "--", path)
    if "Version needs section" not in text:
        return set(NEEDED.findall(text)), set()
    verneed = text.split("Version needs section", 1)[1].split("Version definition section", 1)[0]
    return set(NEEDED.findall(text)), set(VERSIONS.findall(verneed))


def elf_files(root):
    return sorted(p for p in Path(root).rglob("*") if not p.is_symlink() and p.is_file() and is_elf(p))


def floors(files):
    """这批 ELF 一共要求的最低 glibc 版本与 GLIBCXX 次版本号。"""
    versions = set()
    for f in files:
        versions |= elf_needs(f)[1]
    glibc = max((v[6:] for v in versions if v.startswith("GLIBC_")), key=natural, default="2.17")
    cxx = max((int(m[1]) for v in versions if (m := re.fullmatch(r"GLIBCXX_3\.4\.(\d+)", v))), default=0)
    return glibc, cxx


def needed_packages(files, own=frozenset()):
    needed = set()
    for f in files:
        needed |= elf_needs(f)[0]
    needed -= own  # 本包自带的库不算外部依赖
    unknown = sorted(needed - SONAME_PACKAGE.keys())
    if unknown:
        die(f"ELF 依赖了表外的库 {unknown}：先在 accel.py 的 SONAME_PACKAGE 里登记再打包")
    return sorted({SONAME_PACKAGE[s] for s in needed})


def depends(files, own):
    """按 ELF 的实际依赖推出 Depends，相当于 debhelper 的 ${shlibs:Depends}。own 是本包自带的库的文件名。"""
    glibc, cxx = floors(files)
    deps = []
    for package in needed_packages(files, own):
        if package == "libc6":
            deps.append(f"libc6 (>= {glibc})")
        elif package == "libstdc++6" and cxx >= min(GLIBCXX_GCC):
            if cxx > max(GLIBCXX_GCC):
                die(f"ELF 用到了 GLIBCXX_3.4.{cxx}，accel.py 的 GLIBCXX_GCC 表里没有它，请补表")
            deps.append(f"libstdc++6 (>= {GLIBCXX_GCC[cxx]})")
        elif package in FLOOR:
            deps.append(f"{package} (>= {FLOOR[package]})")
        else:
            deps.append(package)
    return ", ".join(deps)


def depend_problems(files, control, root):
    """Depends 必须覆盖每个 ELF 的依赖：soname 要么由 Depends 里的包提供，要么是本包自带的库；glibc 下限也要够。"""
    if not files:
        return []
    own = {p.name for p in Path(root).rglob("*") if p.is_symlink() or p.is_file()}
    declared = set()
    for field in ("Depends", "Pre-Depends", "Provides"):
        for entry in re.sub(r"\([^)]*\)", "", control.get(field, "")).split(","):
            declared |= {a.split()[0] for a in entry.split("|") if a.strip()}
    problems = []
    glibc, _ = floors(files)
    bound = re.search(r"libc6 \(>= ([^)]+)\)", control.get("Depends", ""), re.I)
    if not bound or natural(bound[1]) < natural(glibc):
        problems.append(f"Depends 里 libc6 的下限（{bound[1] if bound else '没写'}）低于 ELF 实际要求的 glibc {glibc}")
    for f in files:
        for soname in sorted(elf_needs(f)[0]):
            if soname not in own and SONAME_PACKAGE.get(soname) not in declared:
                problems.append(f"{Path(f).relative_to(root)} 依赖 {soname}，它既不在本包里，Depends 里也没有提供它的包")
    return problems


# ---------- deb ----------

def fields(text):
    """解析 RFC822 文本，返回 [(字段名, 值)]，续行并入值。"""
    out, key, buf = [], None, []
    for line in text.splitlines() + [""]:
        if line[:1].isspace() and key:
            buf.append(line.strip())
            continue
        if key:
            out.append((key, "\n".join(buf).strip()))
        key, buf = (line.split(":", 1)[0], [line.split(":", 1)[1].strip()]) if ":" in line else (None, [])
    return out


def members(deb):
    """dpkg-deb -c 的每一行 → [(类型与权限, 包内路径, 符号链接目标)]。"""
    out = []
    for line in sh("dpkg-deb", "-c", deb).splitlines():
        parts = line.split(None, 5)
        if len(parts) == 6 and parts[0][0] in "-ld":
            path, _, target = parts[5].lstrip("./").partition(" -> ")
            out.append((parts[0], "/" + path, target))
    return out


def fingerprint(deb):
    """安装指纹：包里有哪些路径、是什么类型，加上影响能否一起装的控制字段。不含版本号和文件内容。"""
    lines = [f"{mode} {path}" + (f" -> {target}" if target else "") for mode, path, target in members(deb)]
    lines += [f"{k}: {v}" for k, v in fields(sh("dpkg-deb", "-f", deb)) if k in RELATIONS]
    return hashlib.sha256("\n".join(lines).encode()).hexdigest()


def extract(deb, where):
    fresh(where)
    subprocess.run(["dpkg-deb", "-x", str(deb), str(where)], check=True)
    return where


def find_deb(packages_dir, name):
    hits = sorted(Path(packages_dir).glob(f"{name}_*_arm64.deb"))
    return hits[0] if len(hits) == 1 else None


def expected_packages():
    return [dict(fields(c.read_text()))["Package"] for c in sorted(ACCEL.glob("*/*.control"))]


# ---------- 构建 ----------

def components():
    return tomllib.loads((ACCEL / "packages.toml").read_text())["component"]


def cdir(component):
    return ACCEL / component["name"]


def sdk_file(pattern):
    """把清单里的路径（相对 SDK 根目录，可带通配符）解析成恰好一个文件；调试符号包不算数。"""
    hits = sorted(p for p in SDK.glob(pattern) if p.is_file() and "-dbgsym" not in p.name)
    if len(hits) != 1:
        die(f"SDK 里 {pattern} 命中 {len(hits)} 个文件，应当恰好一个（SDK_ROOT={SDK}）")
    return hits[0]


def toolchain_bin():
    """SDK 自带的 aarch64 Linux 交叉工具链。目录名带版本号，取版本最高的一个。"""
    root = SDK / "prebuilts/gcc/linux-x86/aarch64"
    found = sorted(root.glob("*-aarch64-none-linux-gnu"), key=lambda p: natural(p.name))
    if not found:
        die(f"SDK 里找不到 aarch64 Linux 交叉工具链：{root}/*-aarch64-none-linux-gnu")
    return found[-1] / "bin"


def git(*args):
    # --no-optional-locks：不让 git status 顺手刷新 SDK 仓库的索引，SDK 必须保持只读
    return run("git", "--no-optional-locks", "-C", args[0], *args[1:])


def check_gpu(component):
    """libmali 只对应一种 GPU：SDK 的芯片对不上就报错，免得打出驱动不了那块板子的包。"""
    chip = re.search(r"^RK_CHIP=(\S+)$", (SDK / "output/final.env").read_text(), re.M)
    if not chip:
        die("SDK 的 output/final.env 里没有 RK_CHIP，无法确认这份 libmali 对应哪块芯片")
    chips = {}
    for line in (SDK / "external/libmali/gpu-chips.txt").read_text().splitlines():
        gpu, sep, names = line.partition(":")
        if sep:
            chips.update({name: gpu.strip() for name in names.split()})
    got = chips.get(chip[1])
    if got != component["gpu"]:
        die(f"SDK 的芯片 {chip[1]} 对应的 GPU 是 {got or '未知'}，而这里打包的是 {component['gpu']}")


def source_revision(src):
    """源码树的 git 提交（12 位）；有未提交改动时加 ~dirty——Debian 版本号里 ~ 排在最前，脏构建不会盖过干净构建。"""
    code, head = git(src, "rev-parse", "--short=12", "HEAD")
    if code:
        print(f"==> 警告：{src} 不是 git 仓库，来源指纹只能写 nogit", file=sys.stderr)
        return "nogit"
    return head.strip() + ("~dirty" if git(src, "status", "--porcelain")[1].strip() else "")


def version_of(component, path):
    """返回 (上游版本, 带来源指纹的完整版本)。"""
    how = component["version"]
    if how == "debian/changelog":
        if path.is_file():
            # 源码归档（如 buildroot/archives/*.tar.gz）：从顶层目录下解出 debian/changelog 第一行
            listing = sh("tar", "-tzf", path).splitlines()
            cl = next((m for m in listing if m.endswith("/debian/changelog") and m.count("/") == 2), None)
            if not cl:
                die(f"{path} 里找不到 <dir>/debian/changelog")
            first = sh("tar", "-xOzf", path, cl).splitlines()[0]
            fingerprint_suffix = sha256(path)[:12]
        else:
            first = (SDK / component["sdk"] / how).read_text().splitlines()[0]
            fingerprint_suffix = source_revision(SDK / component["sdk"])
        found = re.match(r"^\S+ \(([^)]+)\)", first)
        if not found:
            die(f"看不懂 {component['sdk']}/{how} 的第一行：{first}")
        return found[1], f"{found[1]}+sdk{fingerprint_suffix}"
    if how == "deb":
        upstream = dict(fields(sh("dpkg-deb", "-f", path)))["Version"]
        return upstream, f"{upstream}+sdk{sha256(path)[:12]}"
    found = re.search(rb"librknnrt version: (\d+\.\d+\.\d+)", path.read_bytes())
    if not found:
        die(f"{path} 里找不到 “librknnrt version: x.y.z”")
    return found[1].decode(), f"{found[1].decode()}+sdk{sha256(path)[:12]}"


def snapshot(src, dst):
    """把 SDK 源码树或归档解进工作区。上游构建会往源码树里写文件，而 SDK 在容器里只读。"""
    fresh(dst)
    if src.is_file():
        sh("tar", "-xzf", src, "--strip-components=1", "-C", dst)
        return
    sh("rsync", "-a", "--exclude=.git", f"{src}/", f"{dst}/")
    code, gitdir = git(src, "rev-parse", "--absolute-git-dir")
    if code:
        return
    # mpp 的 CMake 在没有 .git 时把版本写成 unknown：给它一个只引用 SDK 对象库的最小 .git，
    # 版本串就和 SDK 自己构建的一样，而 SDK 那边一个字节都不用改。
    for sub in ("objects/info", "objects/pack", "refs/heads", "refs/tags"):
        (dst / ".git" / sub).mkdir(parents=True)
    (dst / ".git/config").write_text("[core]\n\tbare = false\n")
    (dst / ".git/objects/info/alternates").write_text(f"{gitdir.strip()}/objects\n")
    (dst / ".git/HEAD").write_text(git(src, "rev-parse", "HEAD")[1])


def build_source(component, env, src_path, out_dir):
    """交叉编译一个源码组件，按上游的安装规则装进暂存区。"""
    opt = component["options"]
    src = WORK / "src" / component["name"]
    build = fresh(WORK / "build" / component["name"])
    stage = fresh(WORK / "stage" / component["name"])
    snapshot(src_path, src)
    flags = " ".join(opt["cflags"])
    env = dict(env, CFLAGS=flags, CXXFLAGS=flags, LDFLAGS=" ".join(opt["ldflags"]), SOURCE_DATE_EPOCH=EPOCH)
    if component["build"] == "cmake":
        sh("cmake", "-S", src, "-B", build, "-G", "Ninja", f"-DCMAKE_TOOLCHAIN_FILE={ACCEL / 'toolchain.cmake'}",
           "-DCMAKE_INSTALL_PREFIX=/usr", f"-DCMAKE_INSTALL_LIBDIR=lib/{TRIPLET}", *opt["setup"], env=env)
        sh("ninja", "-C", build, env=env)
        sh("cmake", "--install", build, "--prefix", "/usr", env=dict(env, DESTDIR=stage))
    elif component["build"] == "cc-plugin":
        # libv4l-rkmpp 插件：依赖 mpp 产物和 SDK 自带的 libv4l-plugin.h
        mpp_inc = WORK / "stage/mpp/usr/include"
        mpp_lib = WORK / f"stage/mpp/usr/lib/{TRIPLET}"
        if not mpp_inc.is_dir() or not mpp_lib.is_dir():
            mpp_dev = find_deb(out_dir, "librockchip-mpp-dev")
            mpp_run = find_deb(out_dir, "librockchip-mpp1")
            if not mpp_dev or not mpp_run:
                die("编译 libv4l-rkmpp 需要先构建 mpp（或确保 mkosi.packages 里已有 mpp deb）")
            extract(mpp_dev, build / "mpp-dev")
            extract(mpp_run, build / "mpp-run")
            mpp_inc = build / "mpp-dev/usr/include"
            mpp_lib = build / f"mpp-run/usr/lib/{TRIPLET}"
        (src / "config.h").write_text(
            "#define MAX_DEC_WIDTH 3840\n"
            "#define MAX_DEC_HEIGHT 2160\n"
            "#define MAX_ENC_WIDTH 1920\n"
            "#define MAX_ENC_HEIGHT 1080\n"
        )
        plugin_dir = stage / f"usr/lib/{TRIPLET}/libv4l/plugins"
        plugin_dir.mkdir(parents=True, exist_ok=True)
        sources = sorted((src / "src").glob("*.c"))
        sh("aarch64-none-linux-gnu-gcc",
           *opt["cflags"], *opt["ldflags"],
           "-o", plugin_dir / "libv4l-rkmpp.so",
           *sources,
           f"-I{src}", f"-I{src / 'include'}",
           f"-I{SDK / 'ubuntu/package/libv4l-rkmpp/include'}",
           f"-I{mpp_inc}", f"-L{mpp_lib}",
           f"-Wl,-rpath-link,{mpp_lib}", "-lrockchip_mpp", "-lpthread",
           env=env)
    else:
        # meson 交叉编译时不读 CFLAGS 这类环境变量，命令行上也没法可靠地传数组：
        # 把编译选项写成一个追加的 cross 文件（数组语法是 meson 自己的），和 cross.ini 叠加使用。
        flags = WORK / "meson-flags.ini"
        flags.write_text("[built-in options]\n" + "".join(
            f"{key} = {opt[name]!r}\n" for key, name in (("c_args", "cflags"), ("cpp_args", "cflags"),
                                                          ("c_link_args", "ldflags"), ("cpp_link_args", "ldflags"))))
        sh("meson", "setup", build, src, f"--cross-file={ACCEL / 'cross.ini'}", f"--cross-file={flags}",
           "--prefix", "/usr", "--libdir", f"lib/{TRIPLET}", *opt["setup"], env=env)
        sh("ninja", "-C", build, env=env)
        sh("meson", "install", "-C", build, f"--destdir={stage}", "--quiet", env=env)
    return stage


def stage_binary(component, path):
    """把 SDK 里的现成文件搬进暂存区，不编译、不改内容。"""
    stage = fresh(WORK / "stage" / component["name"])
    if component.get("unpack"):
        sh("dpkg-deb", "--raw-extract", path, stage)  # 解出的 DEBIAN/ 用不到，打包只看各包的 .install
    for entry in component.get("files", []):
        dst = stage / entry["dst"]
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(sdk_file(entry["src"]), dst)
        dst.chmod(int(entry.get("mode", "0644"), 8))
    for link in component.get("links", []):
        target = stage / link["path"]
        target.parent.mkdir(parents=True, exist_ok=True)
        target.symlink_to(link["target"])
    return stage


def notice_text(path):
    """一个 SDK 文件的声明原文：头文件取开头那段注释（去掉注释符号），其余文件取全文；都重新折行。"""
    text = path.read_text(errors="replace").strip()
    if text.startswith("/*"):
        lines = []
        for line in text.split("*/", 1)[0].splitlines():
            line = line.strip().strip("/*").strip("*").strip()
            if line:
                lines.append(line)
        text = "\n".join(lines)
    return textwrap.fill(" ".join(text.split()), width=76)


def copyright_text(component, stage):
    where = component["copyright"]
    if where == "from-deb":
        hits = list(stage.glob("usr/share/doc/*/copyright"))
        if len(hits) != 1:
            die(f"厂商 deb 里应当恰好有一份 copyright，实际 {len(hits)} 份")
        return hits[0].read_text()
    if not where.endswith(".in"):
        in_work = WORK / "src" / component["name"] / where
        return in_work.read_text() if in_work.is_file() else (SDK / where).read_text()

    def fill(match):
        return "\n".join(" " + line if line else " ." for line in notice_text(sdk_file(match[1])).splitlines())

    return re.sub(r"@SDK:(.+?)@", fill, (cdir(component) / where).read_text())


def overlay(component, stage, upstream, version):
    """把 files/ 叠到暂存区，并给每个包放一份 copyright。"""
    files = cdir(component) / "files"
    if files.is_dir():
        shutil.copytree(files, stage, dirs_exist_ok=True, symlinks=True)
        for src in files.rglob("*"):
            if src.is_file() and not src.is_symlink():
                text = src.read_text()
                if "@UPSTREAM@" in text or "@VERSION@" in text:
                    (stage / src.relative_to(files)).write_text(
                        text.replace("@UPSTREAM@", upstream).replace("@VERSION@", version))
    text = copyright_text(component, stage)
    for control in cdir(component).glob("*.control"):
        package = dict(fields(control.read_text()))["Package"]
        doc = stage / "usr/share/doc" / package / "copyright"
        doc.parent.mkdir(parents=True, exist_ok=True)
        doc.write_text(text)


def pack(component, package, stage, upstream, version, out_dir):
    """按 <包名>.install 把暂存区里的文件装进包根，补齐 DEBIAN/，用 dpkg-deb 打包。"""
    data = cdir(component)
    root = fresh(WORK / "root" / package)
    (root / "DEBIAN").mkdir()
    sources = []
    for pattern in filter(None, (line.strip() for line in (data / f"{package}.install").read_text().splitlines())):
        if pattern.startswith("#"):
            continue
        hits = [h for top in stage.glob(pattern) for h in ([top] if not top.is_dir() or top.is_symlink()
                                                           else [f for f in top.rglob("*") if not f.is_dir() or f.is_symlink()])]
        if not hits:
            die(f"{package}.install 里的 {pattern} 在暂存区里没有对应文件")
        sources += hits
    for src in dict.fromkeys(sources):
        dst = root / src.relative_to(stage)
        dst.parent.mkdir(parents=True, exist_ok=True)
        if src.is_symlink():
            dst.symlink_to(os.readlink(src))
        else:
            shutil.copy2(src, dst)
    for p in root.rglob("*"):
        if not p.is_symlink():
            p.chmod(0o755 if p.is_dir() or p.stat().st_mode & 0o111 else 0o644)
    elfs = elf_files(root)
    bad = [str(p.relative_to(root)) for p in elfs if not is_aarch64(p)]
    if bad:
        die(f"{package} 里有不是 AArch64 的 ELF：{bad}")
    control = (data / f"{package}.control").read_text()
    control = control.replace("@VERSION@", version).replace("@UPSTREAM@", upstream)
    if "@SHLIBS_DEPS@" in control:  # 没写占位符的包（厂商已经声明过依赖）保留手写的 Depends
        control = control.replace("@SHLIBS_DEPS@", depends(elfs, {p.name for p in root.rglob("*") if p.is_file()}))
    size = sum(p.stat().st_size for p in root.rglob("*") if not p.is_symlink() and p.is_file()) // 1024 + 1
    control = control.replace("\nHomepage:", f"\nInstalled-Size: {size}\nHomepage:", 1)
    (root / "DEBIAN/control").write_text(control)
    for extra in ("conffiles", "shlibs", "triggers"):
        if (data / f"{package}.{extra}").is_file():
            shutil.copy2(data / f"{package}.{extra}", root / "DEBIAN" / extra)
    files = sorted(p for p in root.rglob("*") if not p.is_symlink() and p.is_file() and "DEBIAN" not in p.parts)
    (root / "DEBIAN/md5sums").write_text("".join(
        f"{hashlib.md5(p.read_bytes()).hexdigest()}  {p.relative_to(root).as_posix()}\n" for p in files))
    for old in Path(out_dir).glob(f"{package}_*_arm64.deb"):
        old.unlink()
    deb = Path(out_dir) / f"{package}_{version}_arm64.deb"
    sh("dpkg-deb", "--build", "--root-owner-group", root, deb, env=dict(os.environ, SOURCE_DATE_EPOCH=EPOCH))
    return deb


def cmd_build(args):
    chosen = [c for c in components() if not args.only or c["name"] in args.only]
    if unknown := set(args.only) - {c["name"] for c in components()}:
        die(f"packages.toml 里没有组件：{sorted(unknown)}")
    Path(args.packages).mkdir(parents=True, exist_ok=True)
    env = dict(os.environ, PATH=f"{toolchain_bin()}:{os.environ['PATH']}")
    for component in chosen:
        print(f"==> {component['name']}（{'从源码交叉编译' if component['kind'] == 'source' else '二进制重新打包'}）", flush=True)
        if component.get("gpu"):
            check_gpu(component)
        if component["kind"] == "source":
            if "*" in component["sdk"] or component["sdk"].endswith((".tar.gz", ".tar.xz")):
                path = sdk_file(component["sdk"])
            else:
                path = SDK / component["sdk"]
                if not path.is_dir():
                    die(f"SDK 里没有源码目录：{path}")
        else:
            path = sdk_file(component["sdk"])
        upstream, version = version_of(component, path)
        stage = build_source(component, env, path, args.packages) if component["kind"] == "source" else stage_binary(component, path)
        overlay(component, stage, upstream, version)
        for control in sorted(cdir(component).glob("*.control")):
            package = dict(fields(control.read_text()))["Package"]
            print(f"    {pack(component, package, stage, upstream, version, args.packages).name}", flush=True)


# ---------- 核对 ----------

def cmd_check(args):
    evidence_file = Path(args.evidence)
    evidence = json.loads(evidence_file.read_text()) if evidence_file.is_file() else {}
    failures, owners = [], {}
    for name in expected_packages():
        deb = find_deb(args.packages, name)
        if not deb:
            print(f"FAIL  {name}：{args.packages} 里应当恰好有一个 {name}_*_arm64.deb")
            failures.append(name)
            continue
        where = extract(deb, WORK / "check" / name)
        control = dict(fields(sh("dpkg-deb", "-f", deb)))
        paths = {path for _, path, _ in members(deb)}
        elfs = elf_files(where)
        checks = {
            "dpkg-deb -I 可读": run("dpkg-deb", "-I", deb)[0] == 0,
            "Architecture=arm64": control.get("Architecture") == "arm64",
            "带 /usr/share/doc/<包名>/copyright": f"/usr/share/doc/{name}/copyright" in paths,
            "ELF 都是 AArch64": all(is_aarch64(p) for p in elfs) and (name.endswith("-dev") or bool(elfs)),
            "Depends 覆盖 ELF 的依赖": not depend_problems(elfs, control, where),
            "文件清单与试装记录一致": evidence.get("packages", {}).get(name, {}).get("digest") == fingerprint(deb),
        }
        print(f"{'PASS' if all(checks.values()) else 'FAIL'}  {deb.name}")
        for label, ok in checks.items():
            print(f"        {'ok  ' if ok else 'FAIL'} {label}")
        failures += [f"{name}：{label} 不成立" for label, ok in checks.items() if not ok]
        for problem in depend_problems(elfs, control, where):
            print(f"        {problem}")
        owners[name] = {path for mode, path, _ in members(deb) if not mode.startswith("d")}
    for a in owners:
        for b in owners:
            if a < b and (common := owners[a] & owners[b]):
                failures.append(f"{a} 与 {b} 含相同的路径：{sorted(common)[:4]}")
    trial = evidence.get("trial", {})
    if trial:
        print(f"试装记录（{evidence.get('written', '?')}）：{trial.get('os', '?')}；Mesa {trial.get('mesa_before', '?')}"
              f" → {trial.get('mesa_after', '?')}；升级={'是' if trial.get('mesa_upgraded') == '1' else '否'}；"
              f"与其它包共用的文件 {trial.get('shared_files', '?')} 个")
    if failures:
        print("\n".join(f"FAIL  {f}" for f in failures), file=sys.stderr)
        print("试装记录缺失或对不上时，在宿主机上直接运行 `just check-accel`（需要 docker 和网络）重新试装。",
              file=sys.stderr)
        sys.exit(1)
    print(f"全部通过：{len(owners)} 个包")


def cmd_evidence(args):
    trial = dict(line.split("=", 1) for line in Path(args.trial).read_text().splitlines()
                 if re.match(r"^[a-z_]+=", line))
    record = {
        "note": "由 `just check-accel` 在宿主机上试装后写入。构建容器里没有 docker，那里的 check-accel "
                "只拿这份记录和当前 deb 的指纹比对；文件清单或依赖关系变了，记录就对不上，需要重新试装。",
        "written": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "trial": trial,
        "packages": {name: {"digest": fingerprint(deb)} for name in expected_packages()
                     if (deb := find_deb(args.packages, name))},
    }
    Path(args.evidence).write_text(json.dumps(record, ensure_ascii=False, indent=2) + "\n")
    print(f"已写入 {args.evidence}")


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    command = parser.add_subparsers(dest="command", required=True)
    build = command.add_parser("build", help="构建组件，deb 写到 --packages 目录")
    build.add_argument("--packages", required=True)
    build.add_argument("--only", action="append", default=[], help="只构建这个组件，可重复")
    check = command.add_parser("check", help="check-accel 的核对")
    check.add_argument("--packages", required=True)
    check.add_argument("--evidence", required=True)
    evidence = command.add_parser("evidence", help="把一次试装的输出写成试装记录")
    evidence.add_argument("--packages", required=True)
    evidence.add_argument("--trial", required=True)
    evidence.add_argument("--evidence", required=True)
    args = parser.parse_args()
    if args.command == "build" and not SDK.is_dir():
        die(f"SDK_ROOT 指向的目录不存在：{SDK}")
    {"build": cmd_build, "check": cmd_check, "evidence": cmd_evidence}[args.command](args)


if __name__ == "__main__":
    main()
