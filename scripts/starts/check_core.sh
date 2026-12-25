
. "$CRASHDIR"/libs/check_target.sh
. "$CRASHDIR"/libs/core_tools.sh
[ -f "$CRASHDIR"/configs/directories.env ] && . "$CRASHDIR"/configs/directories.env
[ -z "$TMPDIR" ] && TMPDIR=/tmp/ShellCrash
[ -z "$BINDIR" ] && BINDIR=$CRASHDIR
. "$CRASHDIR"/configs/command.env

check_core() { #检查及下载内核文件
    [ -n "$(find --help 2>&1 | grep -o size)" ] && find_para=' -size +2000'             #find命令兼容
    [ -z "$(find "$TMPDIR"/CrashCore $find_para 2>/dev/null)" ] && core_find
    if [ "$oix_mode" = "ON" ] && [ -f "$TMPDIR"/CrashCore ]; then
        . "$CRASHDIR"/libs/oix_tools.sh
        if ! oix_core_is_oix "$TMPDIR"/CrashCore; then
            logger "当前内核不支持 oixCloud，正在切换为 mihomo-oix 核心！" 33
            rm -f "$TMPDIR"/CrashCore
            oix_core=ON
            crashcore=meta
            custcorelink=''
        fi
    fi
    [ ! -f "$TMPDIR"/CrashCore ] && {
        logger "未找到【$crashcore】核心，正在下载！" 33
        [ -z "$cpucore" ] && . "$CRASHDIR"/libs/check_cpucore.sh && check_cpucore
        [ -z "$cpucore" ] && logger 找不到设备的CPU信息，请手动指定处理器架构类型！ 31 && exit 1
        core_webget || logger "核心下载失败，请重新运行或更换安装源！" 31
    }
    [ "$start_old" != "ON" ] && [ "$(cat /proc/1/comm)" = "systemd" ] && restorecon -RF "$CRASHDIR" 2>/dev/null #修复SELinux权限问题
    return 0
}
