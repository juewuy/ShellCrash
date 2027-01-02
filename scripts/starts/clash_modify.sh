#!/bin/sh
# Copyright (C) Juewuy

prepare_clash_base_config() {
    ##########需要变更的配置###########
    [ "$ipv6_dns" != "OFF" ] && dns_v6='true' || dns_v6='false'
    #仅代理本机时限制管理接口，透明代理端口仍需接收IPv6/虚拟机转发
    clash_controller_address=
    if [ "$firewall_area" = 2 ]; then
        clash_controller_address=127.0.0.1
    fi
    external="external-controller: ${clash_controller_address:-0.0.0.0}:$db_port"
    if [ "$redir_mod" = "Mix" -o "$redir_mod" = "Tun" ]; then
        [ "$crashcore" = 'meta' ] && tun_stack='mips, device: utun, auto-route: false, auto-detect-interface: false'
		[ "$crashcore" = 'concord' ] && tun_stack='system, device: utun, auto-route: false, auto-detect-interface: false'
        tun="tun: {enable: true, stack: $tun_stack}"
    else
        tun='tun: {enable: false}'
    fi
    exper=''
    #Meta内核专属配置
    [ "$crashcore" = 'meta' ] && {
        [ -z "$(grep 'PROCESS' "$CRASHDIR"/yamls/*.yaml)" ] && find_process='find-process-mode: "off"'
        #ecs优化
        [ "$ecs_subnet" = ON ] && {
            . "$CRASHDIR"/libs/get_ecsip.sh
            if [ -n "$ecs_address" ];then
                dns_fallback=$(echo "$dns_fallback, " | sed "s|, |#ecs-override=true\&ecs=$ecs_address, |g" | sed 's|, $||')
            else
                logger "自动获取ecs网段失败！" 33
            fi
        }
    }
    . "$CRASHDIR"/libs/yaml_dns.sh
    # Build one DNS section from the subscription, ShellCrash defaults and
    # user overrides. This avoids duplicate top-level dns keys in config.yaml.
    yaml_dns_extract "$core_config" >"$TMPDIR"/original-dns.yaml
    if [ -s "$CRASHDIR"/yamls/user.yaml ]; then
        yaml_dns_extract "$CRASHDIR"/yamls/user.yaml >"$TMPDIR"/user-dns.yaml
        yaml_dns_without "$CRASHDIR"/yamls/user.yaml >"$TMPDIR"/user.yaml
    fi
    [ "$crashcore" != meta ] && dns_resolver='223.5.5.5'
    cat >"$TMPDIR"/managed-dns.yaml <<EOF
dns:
  enable: true
  listen: :$dns_port
  use-hosts: true
  ipv6: $dns_v6
  direct-nameserver: [ $dns_nameserver ]
  enhanced-mode: fake-ip
  fake-ip-range: $fakeip4
  fake-ip-range6: $fakeip6
  fake-ip-filter:
EOF
        if [ "$dns_mod" = "mix" ] || [ "$dns_mod" = "fake-ip" ]; then
            cat "$CRASHDIR"/configs/fake_ip_filter "$CRASHDIR"/configs/fake_ip_filter.list 2>/dev/null | grep -v '#' | sed "s/^/    - '/" | sed "s/$/'/" >>"$TMPDIR"/managed-dns.yaml
        else
            echo "    - '+.*'" >>"$TMPDIR"/managed-dns.yaml #使用fake-ip模拟redir_host
        fi
        #mix模式fakeip绕过cn
        [ "$dns_mod" = "mix" ] && echo '    - "rule-set:cn"' >>"$TMPDIR"/managed-dns.yaml
        #mix和route模式插入用户自定义直连域名
        if [ "$dns_mod" = "mix" ] || [ "$dns_mod" = "route" ]; then
            if [ -s "$CRASHDIR/configs/dns_direct_domains" ]; then
                cat "$CRASHDIR/configs/dns_direct_domains" | grep -v '^#' | sed "s/^/    - '/" | sed "s/$/'/" >>"$TMPDIR"/managed-dns.yaml
            fi
        fi
        #mix模式和route模式插入分流设置
        if [ "$dns_mod" = "mix" ] || [ "$dns_mod" = "route" ]; then
            [ "$dns_protect" != "OFF" ] && dns_final="$dns_fallback" || dns_final="$dns_nameserver"
            # 构建nameserver-policy
            echo "  respect-rules: true" >>"$TMPDIR"/managed-dns.yaml
            echo "  nameserver-policy:" >>"$TMPDIR"/managed-dns.yaml
            # 添加用户自定义直连域名
            if [ -s "$CRASHDIR/configs/dns_direct_domains" ]; then
                cat "$CRASHDIR/configs/dns_direct_domains" | grep -v '^#' | while read domain; do
                    [ -n "$domain" ] && echo "    '$domain': [ $dns_nameserver ]" >>"$TMPDIR"/managed-dns.yaml
                done
            fi
            # 添加CN规则集
            echo "    'rule-set:cn': [ $dns_nameserver ]" >>"$TMPDIR"/managed-dns.yaml
            cat >>"$TMPDIR"/managed-dns.yaml <<EOF
  proxy-server-nameserver : [ $dns_proxy_server ]
  nameserver: [ $dns_final ]
EOF
            if [ "$crashcore" = "meta" ] && [ "$dns_mod" = "route" ] && [ "$dns_protect" != "OFF" ] && [ "$dns_failover" = "ON" ]; then
                cat >>"$TMPDIR"/managed-dns.yaml <<EOF
  fallback: [ $dns_nameserver ]
  fallback-filter:
    geoip: false
  fallback-lazy-query: true
EOF
            fi
        else
            cat >>"$TMPDIR"/managed-dns.yaml <<EOF
  nameserver: [ $dns_nameserver ]
EOF
        fi
    # nameserver-policy is intentionally preserved from the subscription;
    # its provider-specific routes are outside ShellCrash's managed fields.
    yaml_dns_merge "$TMPDIR"/original-dns.yaml "$TMPDIR"/managed-dns.yaml "$TMPDIR"/user-dns.yaml >"$TMPDIR"/dns.yaml
    #域名嗅探配置
    [ "$sniffer" = "ON" ] && [ "$crashcore" = "meta" ] && sniffer_set="sniffer: {enable: true, parse-pure-ip: true, skip-domain: ['+.push.apple.com', 'Mijia Cloud'], sniff: {http: {ports: [80, 8080-8880], override-destination: true}, tls: {ports: [443, 8443]}, quic: {ports: [443, 8443]}}}"
    [ "$crashcore" = "clashpre" ] && [ "$dns_mod" = "redir_host" -o "$sniffer" = "ON" ] && exper="experimental: {ignore-resolve-fail: true, interface-name: en0,sniff-tls-sni: true}"
}

generate_set_and_hosts_yaml() {
    #使用独立mixed入站，不让allow-lan同时改变透明代理端口的绑定
    clash_mixed_port=$mix_port
    if [ "$firewall_area" = 2 ] && [ "$crashcore" = meta ]; then
        clash_mixed_port=0
    fi
    #生成set.yaml
    cat >"$TMPDIR"/set.yaml <<EOF
mixed-port: $clash_mixed_port
redir-port: $redir_port
tproxy-port: $tproxy_port
authentication: ["$authentication"]
allow-lan: true
mode: Rule
log-level: info
ipv6: true
external-controller: $clash_controller_address:$db_port
external-ui: ui
external-ui-url: "$external_ui_url"
secret: $secret
$tun
$exper
$sniffer_set
$find_process
routing-mark: $routing_mark
unified-delay: true
EOF
    #读取本机hosts并生成配置文件
    if [ "$hosts_opt" != "OFF" ] && [ -z "$(grep -aE '^hosts:' "$CRASHDIR"/yamls/user.yaml 2>/dev/null)" ]; then
        #NTP劫持
        cat >"$TMPDIR"/hosts.yaml <<EOF
use-system-hosts: true
hosts:
  'time.android.com': 203.107.6.88
  'time.facebook.com': 203.107.6.88
EOF
        if [ "$crashcore" = "meta" ]; then
            echo "  'services.googleapis.cn': services.googleapis.com" >>"$TMPDIR"/hosts.yaml
        fi
        #加载本机hosts
        sys_hosts=/etc/hosts
        [ -f /data/etc/custom_hosts ] && sys_hosts='/etc/hosts /data/etc/custom_hosts'
        cat $sys_hosts | while read line; do
            [ -n "$(echo "$line" | grep -oE "([0-9]{1,3}[\.]){3}")" ] &&
                [ -z "$(echo "$line" | grep -oE '^#')" ] &&
                hosts_ip=$(echo $line | awk '{print $1}') &&
                hosts_domain=$(echo $line | awk '{print $2}') &&
                [ -z "$(cat "$TMPDIR"/hosts.yaml | grep -oE "$hosts_domain")" ] &&
                echo "  '$hosts_domain': $hosts_ip" >>"$TMPDIR"/hosts.yaml
        done
    fi
}

split_and_customize_yaml_parts() {
    #分割配置文件
    yaml_char='proxies proxy-groups proxy-providers rules rule-providers sub-rules listeners'
    for char in $yaml_char; do
        sed -n "/^$char:/,/^[a-z]/ { /^[a-z]/d; p; }" $core_config >"$TMPDIR"/${char}.yaml
        #支持 Clash 常见的单行 flow-style 节点列表，例如 proxies: [{name: ..., type: ...}]
        if [ "$char" = proxies ] && [ ! -s "$TMPDIR"/proxies.yaml ]; then
            sed -n 's/^proxies:[[:space:]]*\[\(.*\)\][[:space:]]*$/  - \1/p' "$core_config" >"$TMPDIR"/proxies.yaml
        fi
    done
    #跳过本地tls证书验证
    [ "$skip_cert" != "OFF" ] && sed -i 's/skip-cert-verify: false/skip-cert-verify: true/' "$TMPDIR"/proxies.yaml ||
        sed -i 's/skip-cert-verify: true/skip-cert-verify: false/' "$TMPDIR"/proxies.yaml
    #插入自定义策略组
    sed -i "/#自定义策略组开始/,/#自定义策略组结束/d" "$TMPDIR"/proxy-groups.yaml
    sed -i "/#自定义策略组/d" "$TMPDIR"/proxy-groups.yaml
    [ -n "$(grep -Ev '^#' "$CRASHDIR"/yamls/proxy-groups.yaml 2>/dev/null)" ] && {
        #获取空格数
        space_name=$(grep -aE '^ *- \{?name: ' "$TMPDIR"/proxy-groups.yaml | head -n 1 | grep -oE '^ *')
        space_proxy="$space_name    "
        #合并自定义策略组到proxy-groups.yaml
        cat "$CRASHDIR"/yamls/proxy-groups.yaml | sed "/^#/d" | sed "s/#.*//g" | sed '1i\ #自定义策略组开始' | sed '$a\ #自定义策略组结束' | sed "s/^ */${space_name}  /g" | sed "s/^ *- /${space_proxy}- /g" | sed "s/^ *- name: /${space_name}- name: /g"  | sed "s/^ *- {name: /${space_name}- {name: /g" >"$TMPDIR"/proxy-groups_add.yaml
        cat "$TMPDIR"/proxy-groups.yaml >>"$TMPDIR"/proxy-groups_add.yaml
        mv -f "$TMPDIR"/proxy-groups_add.yaml "$TMPDIR"/proxy-groups.yaml
        oldIFS="$IFS"
        grep "\- name: " "$CRASHDIR"/yamls/proxy-groups.yaml | sed "/^#/d" | while read line; do #将自定义策略组插入现有的proxy-group
            new_group=$(echo $line | grep -Eo '^ *- name:.*#' | cut -d'#' -f1 | sed 's/.*name: //g')
            proxy_groups=$(echo $line | grep -Eo '#.*' | sed "s/#//")
            IFS="#"
            for name in $proxy_groups; do
                line_a=$(grep -n "\- name: $name" "$TMPDIR"/proxy-groups.yaml | head -n 1 | awk -F: '{print $1}') #获取group行号
                [ -n "$line_a" ] && {
                    line_b=$(grep -A 8 "\- name: $name" "$TMPDIR"/proxy-groups.yaml | grep -n "proxies:$" | head -n 1 | awk -F: '{print $1}') #获取proxies行号
                    line_c=$((line_a + line_b - 1))                                                                                           #计算需要插入的行号
                    space=$(sed -n "$((line_c + 1))p" "$TMPDIR"/proxy-groups.yaml | grep -oE '^ *')                                           #获取空格数
                    [ "$line_c" -gt 2 ] && sed -i "${line_c}a\\${space}- ${new_group} #自定义策略组" "$TMPDIR"/proxy-groups.yaml
                }
            done
            IFS="$oldIFS"
        done
    }
    #插入自定义代理
    sed -i "/#自定义代理/d" "$TMPDIR"/proxies.yaml
    sed -i "/#自定义代理/d" "$TMPDIR"/proxy-groups.yaml
    [ -n "$(grep -Ev '^#' "$CRASHDIR"/yamls/proxies.yaml 2>/dev/null)" ] && {
        space_proxy=$(cat "$TMPDIR"/proxies.yaml | grep -aE '^ *- ' | head -n 1 | grep -oE '^ *')                                                            #获取空格数
        cat "$CRASHDIR"/yamls/proxies.yaml | sed "s/^ *- /${space_proxy}- /g" | sed "/^#/d" | sed "/^ *$/d" | sed 's/#.*/ #自定义代理/g' >>"$TMPDIR"/proxies.yaml #插入节点
        oldIFS="$IFS"
        cat "$CRASHDIR"/yamls/proxies.yaml | sed "/^#/d" | while read line; do #将节点插入proxy-group
            proxy_name=$(echo $line | grep -Eo 'name: .+, ' | cut -d',' -f1 | sed 's/name: //g')
            proxy_groups=$(echo $line | grep -Eo '#.*' | sed "s/#//")
            IFS="#"
            for name in $proxy_groups; do
                line_a=$(grep -n "\- name: $name" "$TMPDIR"/proxy-groups.yaml | head -n 1 | awk -F: '{print $1}') #获取group行号
                [ -n "$line_a" ] && {
                    line_b=$(grep -A 8 "\- name: $name" "$TMPDIR"/proxy-groups.yaml | grep -n "proxies:$" | head -n 1 | awk -F: '{print $1}') #获取proxies行号
                    line_c=$((line_a + line_b - 1))                                                                                           #计算需要插入的行号
                    space=$(sed -n "$((line_c + 1))p" "$TMPDIR"/proxy-groups.yaml | grep -oE '^ *')                                           #获取空格数
                    [ "$line_c" -gt 2 ] && sed -i "${line_c}a\\${space}- ${proxy_name} #自定义代理" "$TMPDIR"/proxy-groups.yaml
                }
            done
            IFS="$oldIFS"
        done
    }
}

add_custom_inbounds_and_rules() {
    #mixed监听与透明代理分开，空认证时也不能从外部使用本机代理
    #不设置users，沿用全局authentication及skip-auth-prefixes
    if [ "$firewall_area" = 2 ] && [ "$crashcore" = meta ]; then
        cat >>"$TMPDIR"/listeners.yaml <<EOF
 - name: shellcrash-local-mixed
   type: mixed
   listen: 127.0.0.1
   port: $mix_port
   udp: true
EOF
        if [ "$ipv6_redir" = ON ] || [ "$ipv6_support" = ON ]; then
            cat >>"$TMPDIR"/listeners.yaml <<EOF
 - name: shellcrash-local-mixed-ipv6
   type: mixed
   listen: ::1
   port: $mix_port
   udp: true
EOF
        fi
    fi
    #添加自定义入站
    [ "$vms_service" = ON ] || [ "$sss_service" = ON ] && {
        . "$CRASHDIR"/configs/gateway.cfg
        . "$CRASHDIR"/libs/meta_listeners.sh
    }
    #节点绕过功能支持
    sed -i "/#节点绕过/d" "$TMPDIR"/rules.yaml
    [ "$proxies_bypass" = "ON" ] && {
        cat "$TMPDIR"/proxies.yaml | sed '/^proxy-/,$d' | sed '/^rule-/,$d' | grep -v '^\s*#' | grep -oE '[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}' | awk '!a[$0]++' | sed 's/^/\ -\ IP-CIDR,/g' | sed 's|$|/32,DIRECT,no-resolve #节点绕过|g' >>"$TMPDIR"/proxies_bypass
        cat "$TMPDIR"/proxies.yaml | sed '/^proxy-/,$d' | sed '/^rule-/,$d' | grep -v '^\s*#' | grep -vE '[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}' | grep -oE '[a-zA-Z0-9][-a-zA-Z0-9]{0,62}(\.[a-zA-Z0-9][-a-zA-Z0-9]{0,62})+\.?' | awk '!a[$0]++' | sed 's/^/\ -\ DOMAIN,/g' | sed 's/$/,DIRECT #节点绕过/g' >>"$TMPDIR"/proxies_bypass
        cat "$TMPDIR"/rules.yaml >>"$TMPDIR"/proxies_bypass
        mv -f "$TMPDIR"/proxies_bypass "$TMPDIR"/rules.yaml
    }
    #插入自定义规则
    sed -i "/#自定义规则/d" "$TMPDIR"/rules.yaml
    [ -s "$CRASHDIR"/yamls/rules.yaml ] && {
        cat "$CRASHDIR"/yamls/rules.yaml | sed "/^#/d" | sed '$a\' | sed 's/$/ #自定义规则/g' >"$TMPDIR"/rules.add
        cat "$TMPDIR"/rules.yaml >>"$TMPDIR"/rules.add
        mv -f "$TMPDIR"/rules.add "$TMPDIR"/rules.yaml
    }
}

preserve_geodata_yaml() {
    #保留订阅规则依赖的Geo数据及托管配置顶层设置，本地自定义同名配置优先
    : >"$TMPDIR"/geodata_base.yaml
    : >"$TMPDIR"/geodata.yaml
    for char in geodata-mode geodata-loader geosite-matcher geo-auto-update geo-update-interval geox-url profile oix lgbm-auto-update lgbm-url lgbm-update-interval; do
        awk -v key="$char" '
            /^[^[:space:]#]/ { emit = ($0 ~ ("^" key ":")) }
            emit { print }
        ' "$core_config" >>"$TMPDIR"/geodata_base.yaml
    done
    for char in geodata-mode geodata-loader geosite-matcher geo-auto-update geo-update-interval geox-url profile oix lgbm-auto-update lgbm-url lgbm-update-interval; do
        grep -qE "^$char:" "$CRASHDIR"/yamls/user.yaml "$CRASHDIR"/yamls/others.yaml 2>/dev/null && continue
        awk -v key="$char" '
            /^[^[:space:]#]/ { emit = ($0 ~ ("^" key ":")) }
            emit { print }
        ' "$TMPDIR"/geodata_base.yaml >>"$TMPDIR"/geodata.yaml
    done
}

merger_yaml() {
    #mix和route模式生成rule-providers
    [ "$dns_mod" = "mix" ] || [ "$dns_mod" = "route" ] && ! grep -Eq '^[[:space:]]*cn:' "$TMPDIR"/rule-providers.yaml && ! grep -q '^rule-providers' "$CRASHDIR"/yamls/others.yaml 2>/dev/null && {
        [ -n "$(tail -c1 "$TMPDIR"/rule-providers.yaml)" ] && echo >>"$TMPDIR"/rule-providers.yaml #结尾无换行时先补换行，防止下方追加内容粘行
        space=$(sed -n "1p" "$TMPDIR"/rule-providers.yaml | grep -oE '^ *') #获取空格数
        [ -z "$space" ] && space='  '
        echo "${space}cn: {type: http, behavior: domain, format: mrs, path: ./ruleset/cn.mrs, interval: 86400, url: https://testingcf.jsdelivr.net/gh/juewuy/ShellCrash@update/bin/geodata/mrs_geosite_cn.mrs}" >>"$TMPDIR"/rule-providers.yaml
    }
    #对齐rules中的空格
    sed -i 's/^ *-/ -/g' "$TMPDIR"/rules.yaml
    #合并文件
    [ -s "$CRASHDIR"/yamls/user.yaml ] && {
        yaml_user="$TMPDIR"/user.yaml
        #set和user去重,且优先使用user.yaml
        cp -f "$TMPDIR"/set.yaml "$TMPDIR"/set_bak.yaml
        for char in mode allow-lan log-level ipv6 tun experimental external-ui-url interface-name dns store-selected unified-delay; do
            if grep -Eq "^${char}[[:space:]]*:" "$yaml_user"; then
                sed -i "/^${char}:/d" "$TMPDIR"/set.yaml
            fi
        done
    }
    [ -s "$TMPDIR"/dns.yaml ] && yaml_dns="$TMPDIR"/dns.yaml
    [ -s "$TMPDIR"/hosts.yaml ] && yaml_hosts="$TMPDIR"/hosts.yaml
    [ -s "$CRASHDIR"/yamls/others.yaml ] && yaml_others="$CRASHDIR"/yamls/others.yaml
    yaml_add=
    for char in $yaml_char; do #将额外配置文件合并
        [ -s "$TMPDIR"/${char}.yaml ] && {
            sed -i "1i\\${char}:" "$TMPDIR"/${char}.yaml
            yaml_add="$yaml_add $TMPDIR/${char}.yaml"
        }
    done
    preserve_geodata_yaml
    #合并完整配置文件
    cut -c 1- "$TMPDIR"/set.yaml "$TMPDIR"/geodata.yaml $yaml_dns $yaml_hosts $yaml_user $yaml_others $yaml_add >"$TMPDIR"/config.yaml
    [ "$crashcore" = meta ] && [ -s "$CRASHDIR/libs/provider_dns.sh" ] && {
        . "$CRASHDIR/libs/provider_dns.sh"
        provider_dns_apply_config "$TMPDIR/config.yaml"
    }
}

test_yaml() {
    #测试自定义配置文件
    [ -f "$CRASHDIR"/libs/oix_tools.sh ] && {
        . "$CRASHDIR"/libs/oix_tools.sh
        oix_export_env
    }
    if [ "$crashcore" = concord ]; then
		#清理不兼容字段
		sed -i '/external-ui-url:/d' "$TMPDIR"/config.yaml
		sed -i '/use-system-hosts:/d' "$TMPDIR"/config.yaml
		if ip -6 rule add pref 32765 table main >/dev/null 2>&1; then
            ip -6 rule del pref 32765 table main >/dev/null 2>&1
        else
            sed -i 's/^ipv6:.*/ipv6: false/g' "$TMPDIR"/config.yaml
        fi
        _test_out=$(
            "$TMPDIR"/CrashCore -t -c "$TMPDIR"/config.yaml 2>&1
        )
        printf '%s\n' "$_test_out" | grep -Fq '"warnings":[]' && _test_status=0 || _test_status=1
    else
        _test_out=$(
            "$TMPDIR"/CrashCore -t -d "$BINDIR" -f "$TMPDIR"/config.yaml 2>&1
        )
        _test_status=$?
    fi
    if [ "$_test_status" != 0 ]; then
        logger "$(printf '%s\n' "$_test_out" | grep -iEo 'error.*=.*|.*ERROR.*|.*FATAL.*|warnings.*')" 31
        logger "自定义配置文件校验失败！将使用基础配置文件启动！" 33
        logger "错误详情请参考 "$TMPDIR"/error.yaml 文件！" 33
        mv -f "$TMPDIR"/config.yaml "$TMPDIR"/error.yaml >/dev/null 2>&1
        sed -i "/#自定义策略组开始/,/#自定义策略组结束/d" "$TMPDIR"/proxy-groups.yaml
        mv -f "$TMPDIR"/set_bak.yaml "$TMPDIR"/set.yaml >/dev/null 2>&1
        #合并基础配置文件
        cut -c 1- "$TMPDIR"/set.yaml "$TMPDIR"/geodata_base.yaml $yaml_dns $yaml_add >"$TMPDIR"/config.yaml
        sed -i "/#自定义/d" "$TMPDIR"/config.yaml
    fi
}

finalize_clash_yaml() {
    #建立软连接
		if [ "$TMPDIR" = "$BINDIR" ] && [ "$crashcore" != concord ];then
            ln -sf "$TMPDIR"/config.yaml "$BINDIR"/config.yaml 2>/dev/null
		else
            cp -f "$TMPDIR"/config.yaml "$BINDIR"/config.yaml 2>/dev/null
		fi
    #清理缓存
    for char in $yaml_char set set_bak dns managed-dns original-dns user-dns user hosts geodata geodata_base; do
        rm -f "$TMPDIR"/${char}.yaml
    done
}

#修饰clash配置文件
modify_yaml() {
    prepare_clash_base_config
    generate_set_and_hosts_yaml
    split_and_customize_yaml_parts
    add_custom_inbounds_and_rules
    merger_yaml
    test_yaml
    finalize_clash_yaml
}
