# 交叉编译到 arm64 时交给 cmake 的工具链文件（-DCMAKE_TOOLCHAIN_FILE）。
# 编译器用 SDK 自带的 aarch64-none-linux-gnu-*，靠 PATH 找到，所以这里不写任何绝对路径。
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR aarch64)
set(CMAKE_C_COMPILER aarch64-none-linux-gnu-gcc)
set(CMAKE_CXX_COMPILER aarch64-none-linux-gnu-g++)
# 不在宿主机的前缀里找库和头文件：目标要用的东西都在交叉工具链自己的 sysroot 里。
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
