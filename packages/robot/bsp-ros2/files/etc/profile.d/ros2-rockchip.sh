# ROS 2 Lyrical + Rockchip rkros 环境变量初始化（POSIX /bin/sh 兼容）
if [ -r /opt/ros/lyrical/setup.sh ]; then
    . /opt/ros/lyrical/setup.sh
fi
if [ -r /opt/rkros/local_setup.sh ]; then
    . /opt/rkros/local_setup.sh
fi
