#!/bin/sh
# Copyright (C) Juewuy

#加载全局变量
[ -z "$CRASHDIR" ] && CRASHDIR=$( cd $(dirname $0);cd ..;pwd)
. "$CRASHDIR"/libs/get_config.sh
#加载工具
. "$CRASHDIR"/libs/check_cmd.sh
. "$CRASHDIR"/libs/set_config.sh
. "$CRASHDIR"/libs/web_get_bin.sh
#tar兼容：包内文件属主可能超出当前uid映射范围（如非特权容器），chown失败会让tar返回非0
tar_para=''
[ -n "$(tar --help 2>&1 | grep -o 'no-same-owner')" ] && tar_para='--no-same-owner'
. "$CRASHDIR"/libs/logger.sh
. "$CRASHDIR"/libs/i18n.sh
[ -z "$TASKCFGDIR" ] && TASKCFGDIR="$CRASHDIR"/configs/task

load_lang task_cmd

task_logger(){
    [ "$task_push" = 1 ] && push= || push=off
    [ -n "$2" -a "$2" != 0 ] && echo -e "\033[$2m$1\033[0m"
    [ "$3" = 'off' ] && push=off
    echo "$1" |grep -qE "($TASK_CMD_EVERY|$TASK_CMD_HOURLY)([1-9]|[1-9][0-9])$TASK_CMD_MIN" && {
        push=off
        cover=on
    }
    logger "$1" 0 "$push" "$cover"
}

#任务命令
check_update(){ #检查更新工具
    get_bin "$TMPDIR"/crashversion "$1" echooff
    [ "$?" = "0" ] && . "$TMPDIR"/crashversion 2>/dev/null
    rm -rf "$TMPDIR"/crashversion
}
update_core(){ #自动更新内核
    #检查版本
    if [ "$oix_core" = "ON" ]; then
        . "$CRASHDIR"/libs/oix_tools.sh
        crash_v_new=$(oix_get_latest_version 2>/dev/null)
    else
        check_update bin/version
        crash_v_new=$(eval echo \$${crashcore}_v)
    fi
    if [ -z "$crash_v_new" -o "$crash_v_new" = "$core_v" ];then
        task_logger "$TASK_CMD_CORE_SKIP"
        return 0
    else
        . "$CRASHDIR"/libs/core_tools.sh && core_webget #调用下载工具
        case "$?" in
        0)
            task_logger "$TASK_CMD_CORE_DONE"
            "$CRASHDIR"/start.sh start
            return 0
        ;;
        1)
            task_logger "$TASK_CMD_CORE_DL_FAIL"
            return 1
        ;;
        *)
            task_logger "$TASK_CMD_CORE_VERIFY_FAIL"
            "$CRASHDIR"/start.sh start
            return 1
        ;;
        esac
    fi
}
update_scripts(){ #自动更新脚本
    #检查版本
    check_update version
    if [ -z "$versionsh" -o "$versionsh" = "versionsh_l" ];then
        task_logger "$TASK_CMD_SCRIPT_SKIP"
        return 0
    else
        get_bin "$TMPDIR"/ShellCrash.tar.gz "ShellCrash.tar.gz"
        if [ "$?" != "0" ];then
            rm -rf "$TMPDIR"/ShellCrash.tar.gz
            task_logger "$TASK_CMD_CORE_DL_FAIL"
            return 1
        else
            #停止服务
            "$CRASHDIR"/start.sh stop
            #解压
            tar -zxf "$TMPDIR"/ShellCrash.tar.gz ${tar_para} -C "$CRASHDIR"/
            if [ ! -f "$CRASHDIR"/init.sh ];then #解压成败以关键文件为准，chown失败不影响内容
                rm -rf "$TMPDIR"/ShellCrash.tar.gz
                task_logger "$TASK_CMD_SCRIPT_UNZIP_FAIL"
                "$CRASHDIR"/start.sh start
                return 1
            else
                . "$CRASHDIR"/init.sh >/dev/null
                "$CRASHDIR"/start.sh start
                return 0
            fi
        fi
    fi
}
update_mmdb(){ #自动更新数据库
    getgeo(){
        #检查版本
        check_update bin/version
        geo_v="$(echo $2 | awk -F "." '{print $1}')_v" #获取版本号类型比如Country_v
        geo_v_new=$GeoIP_v
        geo_v_now=$(eval echo \$$geo_v)
        if [ -z "$geo_v_new" -o "$geo_v_new" = "$geo_v_now" ];then
            task_logger "$TASK_CMD_DB_SKIP_PREFIX$2$TASK_CMD_DB_SKIP_SUFFIX"
        else
            #更新文件
            get_bin "$TMPDIR"/$1 "bin/geodata/$2"
            if [ "$?" != "0" ];then
                task_logger "$TASK_CMD_DB_DL_FAIL_PREFIX$2$TASK_CMD_DB_DL_FAIL_SUFFIX"
                rm -rf "$TMPDIR"/$1
            else
                mv -f "$TMPDIR"/$1 "$BINDIR"/$1
                setconfig $geo_v $GeoIP_v
                task_logger "$TASK_CMD_DB_OK_PREFIX$2$TASK_CMD_DB_OK_SUFFIX"
            fi
        fi
    }
    [ -n "${cn_mini_v}" -a -s "$CRASHDIR"/Country.mmdb ] && getgeo Country.mmdb cn_mini.mmdb
    [ -n "${china_ip_list_v}" -a -s "$CRASHDIR"/cn_ip.txt ] && getgeo cn_ip.txt china_ip_list.txt
    [ -n "${china_ipv6_list_v}" -a -s "$CRASHDIR"/cn_ipv6.txt ] && getgeo cn_ipv6.txt china_ipv6_list.txt
    [ -n "${geosite_v}" -a -s "$CRASHDIR"/GeoSite.dat ] && getgeo GeoSite.dat geosite.dat
    [ -n "${geoip_cn_v}" -a -s "$CRASHDIR"/geoip.db ] && getgeo geoip.db geoip_cn.db
    [ -n "${geosite_cn_v}" -a -s "$CRASHDIR"/geosite.db ] && getgeo geosite.db geosite_cn.db
    return 0
}
reset_firewall(){ #重设透明路由防火墙
    "$CRASHDIR"/start.sh stop_firewall
    "$CRASHDIR"/start.sh afstart
}
ntp(){
    ckcmd ntpd && ntpd -n -q -p 203.107.6.88 >/dev/null 2>&1 || exit 0
}
web_save_auto(){
    . "$CRASHDIR"/libs/web_save.sh && web_save
}
update_config() { #更新订阅并重启
    . "$CRASHDIR"/starts/core_config.sh && get_core_config && "$CRASHDIR"/start.sh start
}
hotupdate() { #热更新订阅
    . "$CRASHDIR"/starts/core_config.sh && get_core_config &&
    . "$CRASHDIR"/starts/check_core.sh && check_core &&
    . "$CRASHDIR"/starts/"$target"_modify.sh && modify_"$format" && rm -rf "$TMPDIR"/CrashCore &&
    . "$CRASHDIR"/libs/web_restore.sh && put_save "http://127.0.0.1:$db_port/configs" "{\"path\":\"$CRASHDIR/config.$format\"}"
    exit $?
}
sync_provider_dns() { #同步节点提供者的DNS
    . "$CRASHDIR"/libs/provider_dns.sh && provider_dns_sync
}

case "$1" in
    [1-9][0-9][0-9])
        task_command=$(cat "$CRASHDIR"/task/task_${i18n}.list "$TASKCFGDIR"/task.user 2>/dev/null | grep "$1" | awk -F '#' '{print $2}')
        task_name=$(cat "$CRASHDIR"/task/task_${i18n}.list "$TASKCFGDIR"/task.user 2>/dev/null | grep "$1" | awk -F '#' '{print $3}')
        # 已安装的 cron 仍使用任务 ID 103。只在服务运行时重启，
        # 避免定时任务重新启动已停止的服务；主旁转发模式没有内核进程。
        if [ "$1" = 103 ] && ! pidof CrashCore >/dev/null 2>&1 &&
            ! { [ "$firewall_area" = 5 ] && ip route show table "$table" default 2>/dev/null | grep -q '^default '; }; then
            task_logger "$TASK_CMD_EXEC_PREFIX$2$TASK_CMD_RESTART_SKIP"
            exit 0
        fi
        eval $task_command && task_res="$TASK_CMD_RES_OK" || task_res="$TASK_CMD_RES_FAIL"
        task_logger "$TASK_CMD_EXEC_PREFIX$2$TASK_CMD_EXEC_MID$task_res"
    ;;
    *)
        "$1"
    ;;
esac
