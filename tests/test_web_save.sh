#!/bin/sh
# web_save / get_save / get_save_file 回归测试 (#1405)
set -e

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SANDBOX=$(mktemp -d)
trap 'chmod -R u+w "$SANDBOX" 2>/dev/null || true; command rm -rf "$SANDBOX"' EXIT

db_port=9097
secret='test-secret'
failures=0

fail() {
    command printf 'FAIL %s: %s\n' "$case_name" "$1" >&2
    exit 1
}

inode_of() {
    ls -i "$1" | awk '{print $1}'
}

mode_of() {
    LC_ALL=C ls -ld "$1" | awk '{print substr($1, 2, 9)}'
}

# 生成超过 180 KiB 的中性 /proxies 夹具（含多条 history、非空 extra、中文/空格/冒号/emoji、URLTest）
make_large_payload() {
    awk -v count="$1" 'BEGIN {
        hist = "{\"time\":\"2026-12-17T01:23:45.678901Z\",\"delay\":142}"
        h = hist
        for (i = 1; i < 10; i++) h = h "," hist
        printf "{\"proxies\":{"
        all = "\"🇭🇰默认节点\",\"🇭🇰备用线路-A\""
        for (i = 1; i <= count; i++) {
            name = "🇭🇰测试节点-" i " 专线(AnyTLS) #" i
            printf "\"%s\":{\"alive\":true,\"extra\":{},\"history\":[%s],\"name\":\"%s\",\"type\":\"AnyTLS\",\"udp\":true},", name, h, name
            all = all ",\"" name "\""
        }
        printf "\"主策略组.example\":{\"all\":[%s],\"alive\":true,\"extra\":{},\"history\":[],\"name\":\"主策略组.example\",\"now\":\"🇭🇰备用线路-A\",\"type\":\"Selector\"},", all
        printf "\"🔥AI分组\":{\"all\":[\"🇺🇸默认\",\"🇸🇬新加坡-专线(AnyTLS)\"],\"alive\":true,\"extra\":{\"https://check.invalid\":{\"alive\":true,\"history\":[{\"delay\":22}]}},\"history\":[],\"name\":\"🔥AI分组\",\"now\":\"🇸🇬新加坡-专线(AnyTLS)\",\"type\":\"Selector\"},", ""
        printf "\"AnyTLS\":{\"all\":[\"直连\",\"🌏自动线路(AnyTLS)-地址: test.invalid\"],\"alive\":true,\"extra\":{},\"history\":[],\"name\":\"AnyTLS\",\"now\":\"🌏自动线路(AnyTLS)-地址: test.invalid\",\"type\":\"Selector\"},", ""
        printf "\"默认含extra\":{\"all\":[\"节点1\",\"节点2\"],\"extra\":{\"https://check.invalid\":{\"alive\":true,\"history\":[{\"delay\":15}]}},\"name\":\"默认含extra\",\"now\":\"节点1\",\"type\":\"Selector\"},", ""
        printf "\"GLOBAL\":{\"all\":[\"DIRECT\",\"主策略组.example\"],\"alive\":true,\"extra\":{},\"history\":[],\"name\":\"GLOBAL\",\"now\":\"DIRECT\",\"type\":\"Selector\"},", ""
        printf "\"♻️自动选择\":{\"all\":[\"Selector\",\"n2\"],\"alive\":true,\"extra\":{},\"history\":[],\"name\":\"♻️自动选择\",\"now\":\"n2\",\"type\":\"URLTest\"}"
        printf "}}"
    }'
}

# 可执行 curl 替身：同时兼容 HEAD(stdout) 与新实现(-o + -w %{http_code})
install_mock_curl() {
    mock_bin=$1
    mock_payload=$2
    mock_rc=$3
    mock_http=$4
    mock_partial=$5
    mock_log=$6
    cat <<EOF >"$mock_bin/curl"
#!/bin/sh
if [ "\$1" = "--version" ]; then
    printf 'curl 8.4.0\n'
    exit 0
fi
if [ -n "$mock_log" ]; then
    printf 'ENV_PROXY=%s|%s|%s\n' "\${http_proxy:-}" "\${HTTP_PROXY:-}" "\${no_proxy:-}" >>"$mock_log"
    printf 'ARGS=%s\n' "\$*" >>"$mock_log"
fi
out=
write_out=
url=
while [ \$# -gt 0 ]; do
    case "\$1" in
        -o) shift; out=\$1 ;;
        -w) shift; write_out=\$1 ;;
        http://*|https://*) url=\$1 ;;
    esac
    shift
done
if [ -n "$mock_log" ]; then
    printf 'URL=%s\n' "\$url" >>"$mock_log"
fi
if [ -n "\$out" ]; then
    if [ "$mock_rc" -eq 0 ] || [ "$mock_partial" = "1" ]; then
        cat "$mock_payload" >"\$out"
    fi
else
    [ "$mock_rc" -eq 0 ] && cat "$mock_payload"
fi
[ "\$write_out" = '%{http_code}' ] && printf '%s' "$mock_http"
exit $mock_rc
EOF
    chmod +x "$mock_bin/curl"
}

# 严格 wget 替身：gnu / uclient(OpenWrt uclient-fetch) / busybox，遇到未声明选项直接失败
install_mock_wget() {
    mock_bin=$1
    wget_mode=$2
    mock_payload=$3
    mock_rc=$4
    mock_partial=$5
    mock_log=$6
    cat <<EOF >"$mock_bin/wget"
#!/bin/sh
if [ "\$1" = "--help" ]; then
    case "$wget_mode" in
        gnu)
            printf 'GNU Wget 1.21.3\n  --method=HTTPMethod\n  --no-proxy\n  --timeout=SECONDS\n  --tries=NUMBER\n  --max-redirect\n  --header=STRING\n'
            exit 0
            ;;
        uclient)
            printf 'Usage: wget [options] <URL>\n  --method=METHOD\n  --header=Header\n  --timeout=N\n  --proxy=off | -Y off |\n  --no-proxy\n' >&2
            exit 1
            ;;
        busybox)
            printf 'BusyBox wget\n  -q\n  -O FILE\n  --header STR\n  -Y on/off\n' >&2
            exit 1
            ;;
    esac
fi
if [ -n "$mock_log" ]; then
    printf 'ENV_PROXY=%s|%s|%s\n' "\${http_proxy:-}" "\${HTTP_PROXY:-}" "\${no_proxy:-}" >>"$mock_log"
    printf 'ARGS=%s\n' "\$*" >>"$mock_log"
fi
out=
while [ \$# -gt 0 ]; do
    case "\$1" in
        -q|--header=*|--proxy=off|--timeout=*) ;;
        --tries=*|--max-redirect=*)
            [ "$wget_mode" = "gnu" ] || { printf 'unsupported option: %s\n' "\$1" >&2; exit 2; }
            ;;
        -O) shift; out=\$1 ;;
        http://*|https://*) ;;
        *) printf 'unknown option: %s\n' "\$1" >&2; exit 2 ;;
    esac
    shift
done
if [ "\$out" = "-" ] || [ -z "\$out" ]; then
    [ "$mock_rc" -eq 0 ] && cat "$mock_payload"
else
    if [ "$mock_rc" -eq 0 ] || [ "$mock_partial" = "1" ]; then
        cat "$mock_payload" >"\$out"
    fi
fi
exit $mock_rc
EOF
    chmod +x "$mock_bin/wget"
}

make_guarded_bin() {
    gbin=$1
    guard_flag=$2
    omit_tools=$3
    mkdir -p "$gbin"
    for tool in awk cat chmod cmp cp grep ls mkdir mv rm sed sleep tr wc mktemp; do
        case " $omit_tools " in
            *" $tool "*) continue ;;
        esac
        src=$(command -v "$tool" 2>/dev/null || true)
        [ -n "$src" ] && ln -sf "$src" "$gbin/$tool"
    done
    cat <<EOF >"$gbin/echo"
#!/bin/sh
for _a in "\$@"; do
    _len=\$(LC_ALL=C printf '%s' "\$_a" | wc -c)
    if [ "\$_len" -gt 65536 ]; then
        printf 'echo:%s\n' "\$_len" >>"$guard_flag"
        exit 2
    fi
done
exec /bin/echo "\$@"
EOF
    chmod +x "$gbin/echo"
}

make_arg_guard_fns() {
    guard_flag=$1
    echo() {
        for _a in "$@"; do
            _len=$(command printf '%s' "$_a" | wc -c)
            if [ "$_len" -gt 65536 ]; then
                command printf 'fn_echo:%s\n' "$_len" >>"$guard_flag"
                return 2
            fi
        done
        command echo "$@"
    }
    printf() {
        for _a in "$@"; do
            _len=$(command printf '%s' "$_a" | wc -c)
            if [ "$_len" -gt 65536 ]; then
                command printf 'fn_printf:%s\n' "$_len" >>"$guard_flag"
                return 2
            fi
        done
        command printf "$@"
    }
}

run_web_save_case() (
    case_name=$1
    transport=$2
    mock_rc=$3
    mock_http=$4
    mock_partial=$5
    payload_file=$6
    existing_mode=$7
    expected_rc=$8
    expected_file=$9
    omit_tools=${10:-}

    work="$SANDBOX/case_$case_name"
    CRASHDIR="$work/crash"
    TMPDIR="$work/tmp"
    mock_bin="$work/bin"
    guard_flag="$work/arg_guard.log"
    req_log="$work/req.log"
    err_log="$work/stderr.log"
    mkdir -p "$CRASHDIR/libs" "$CRASHDIR/configs" "$TMPDIR"
    cp "$ROOT/scripts/libs/web_save.sh" "$CRASHDIR/libs/"

    make_guarded_bin "$mock_bin" "$guard_flag" "$omit_tools"
    case "$transport" in
        curl) install_mock_curl "$mock_bin" "$payload_file" "$mock_rc" "$mock_http" "$mock_partial" "$req_log" ;;
        wget-*) install_mock_wget "$mock_bin" "${transport#wget-}" "$payload_file" "$mock_rc" "$mock_partial" "$req_log" ;;
    esac

    target="$CRASHDIR/configs/web_save"
    case "$existing_mode" in
        keep) command printf '原有组,原有节点\n' >"$target" ;;
        same) cp "$expected_file" "$target" ;;
        mode0640)
            command printf '原有组,原有节点\n' >"$target"
            chmod 640 "$target"
            ;;
        mode0444)
            command printf '原有组,原有节点\n' >"$target"
            chmod 444 "$target"
            ;;
        nolf) command printf '选路组,节点{}带:{符号' >"$target" ;;
        dir) mkdir -p "$target" ;;
        readonly)
            command printf '原有组,原有节点\n' >"$target"
            chmod 555 "$CRASHDIR/configs"
            ;;
        none) ;;
    esac

    before_ino=
    [ -f "$target" ] && before_ino=$(inode_of "$target")

    orig_path=$PATH
    PATH="$mock_bin"
    export PATH
    http_proxy="http://127.0.0.1:7890"
    HTTP_PROXY="http://127.0.0.1:7890"
    export http_proxy HTTP_PROXY

    . "$CRASHDIR/libs/web_save.sh"
    make_arg_guard_fns "$guard_flag"

    if web_save 2>"$err_log"; then rc=0; else rc=$?; fi

    PATH=$orig_path
    export PATH
    [ "$existing_mode" = readonly ] && chmod 755 "$CRASHDIR/configs"

    [ "$rc" = "$expected_rc" ] || fail "expected rc=$expected_rc, got rc=$rc (stderr=$(cat "$err_log"))"
    [ ! -s "$err_log" ] || fail "unexpected stderr: $(cat "$err_log")"
    [ ! -s "$guard_flag" ] || fail "arg guard triggered: $(cat "$guard_flag")"

    leftover=$(ls -A "$TMPDIR")
    [ -z "$leftover" ] || fail "temp files leaked in TMPDIR: $leftover"
    stage_leftover=$(ls -A "$CRASHDIR/configs" | grep '^\.web_save\.' || true)
    [ -z "$stage_leftover" ] || fail "stage files leaked in configs: $stage_leftover"

    if [ "$transport" != "wget-busybox" ] && [ "$existing_mode" != "dir" ]; then
        grep -Fq 'ENV_PROXY=||*' "$req_log" || fail "proxy env not isolated: $(cat "$req_log")"
        grep -Fq "Authorization: Bearer ${secret}" "$req_log" || fail "missing auth header: $(cat "$req_log")"
        grep -Fq "http://127.0.0.1:${db_port}/proxies" "$req_log" || fail "wrong url: $(cat "$req_log")"
    fi

    if [ "$expected_rc" -eq 0 ]; then
        cmp -s "$target" "$expected_file" || fail "saved content mismatch: $(cat "$target")"
        case "$existing_mode" in
            same)
                [ "$(inode_of "$target")" = "$before_ino" ] || fail "unchanged target was replaced"
                ;;
            mode0640)
                [ "$(mode_of "$target")" = 'rw-r-----' ] || fail "mode 0640 not preserved: $(mode_of "$target")"
                ;;
            mode0444)
                [ "$(mode_of "$target")" = 'r--r--r--' ] || fail "mode 0444 not preserved: $(mode_of "$target")"
                ;;
            nolf)
                [ "$(wc -l <"$target" | tr -d ' \t')" = "1" ] || fail "trailing LF not restored"
                ;;
        esac
    elif [ "$existing_mode" = dir ]; then
        [ -d "$target" ] && [ -z "$(ls -A "$target")" ] || fail "directory target was mutated"
    elif [ "$existing_mode" = keep ] || [ "$existing_mode" = readonly ]; then
        [ "$(inode_of "$target")" = "$before_ino" ] || fail "existing target inode changed on failure"
        [ "$(cat "$target")" = '原有组,原有节点' ] || fail "existing web_save modified on failure"
    fi
)

# 构造基础夹具
LARGE_JSON="$SANDBOX/large.json"
make_large_payload 280 >"$LARGE_JSON"
large_bytes=$(wc -c <"$LARGE_JSON")
[ "$large_bytes" -gt 184320 ] || {
    printf 'large fixture too small: %s\n' "$large_bytes" >&2
    exit 1
}

EXPECTED_LARGE="$SANDBOX/expected_large"
cat <<'EOF' >"$EXPECTED_LARGE"
主策略组.example,🇭🇰备用线路-A
🔥AI分组,🇸🇬新加坡-专线(AnyTLS)
AnyTLS,🌏自动线路(AnyTLS)-地址: test.invalid
EOF

EMPTY_JSON="$SANDBOX/empty.json"
: >"$EMPTY_JSON"

BRACE_JSON="$SANDBOX/brace.json"
printf '{}\n' >"$BRACE_JSON"

SPACE_BRACE_JSON="$SANDBOX/space_brace.json"
printf '  { } \r\n' >"$SPACE_BRACE_JSON"

UNEXPECTED_JSON="$SANDBOX/unexpected.json"
printf '{"message":"unauthorized"}\n' >"$UNEXPECTED_JSON"

MSG_PROXIES_JSON="$SANDBOX/msg_proxies.json"
printf '{"message":"proxies"}\n' >"$MSG_PROXIES_JSON"

NULL_PROXIES_JSON="$SANDBOX/null_proxies.json"
printf '{"proxies":null}\n' >"$NULL_PROXIES_JSON"

ARR_PROXIES_JSON="$SANDBOX/arr_proxies.json"
printf '{"proxies":[]}\n' >"$ARR_PROXIES_JSON"

DUP_PROXIES_JSON="$SANDBOX/dup_proxies.json"
printf '{"proxies":{},"proxies":{"g":{"all":["a","b"],"name":"g","now":"b","type":"Selector"}}}\n' >"$DUP_PROXIES_JSON"

MEMBER_NULL_JSON="$SANDBOX/member_null.json"
printf '{"proxies":{"g":null}}\n' >"$MEMBER_NULL_JSON"

SEL_NO_NOW_JSON="$SANDBOX/sel_no_now.json"
printf '{"proxies":{"g":{"type":"Selector","name":"g","all":["a","b"]}}}\n' >"$SEL_NO_NOW_JSON"

SEL_NO_ALL_JSON="$SANDBOX/sel_no_all.json"
printf '{"proxies":{"g":{"type":"Selector","name":"g","now":"b"}}}\n' >"$SEL_NO_ALL_JSON"

SEL_BAD_ALL0_JSON="$SANDBOX/sel_bad_all0.json"
printf '{"proxies":{"g":{"type":"Selector","name":"g","now":"b","all":[false,"b"]}}}\n' >"$SEL_BAD_ALL0_JSON"

SEL_EMPTY_ALL_JSON="$SANDBOX/sel_empty_all.json"
printf '{"proxies":{"g":{"type":"Selector","name":"g","now":"b","all":[]}}}\n' >"$SEL_EMPTY_ALL_JSON"

CTRL_TAB_JSON="$SANDBOX/ctrl_tab.json"
printf '{"proxies":{"g":{"type":"Selector","name":"g\t1","now":"b","all":["a","b"]}}}\n' >"$CTRL_TAB_JSON"

CTRL_CR_JSON="$SANDBOX/ctrl_cr.json"
printf '{"proxies":{"g":{"type":"Selector","name":"g\r1","now":"b","all":["a","b"]}}}\n' >"$CTRL_CR_JSON"

TRUNC_OBJ_JSON="$SANDBOX/trunc_obj.json"
printf '{"proxies":{' >"$TRUNC_OBJ_JSON"

TRUNC_MID_JSON="$SANDBOX/trunc_mid.json"
printf '{"proxies":{"g1":{"all":["a","b"],"name":"g1","now":"b","type":"Selector"},"g2":{"all":["x"' >"$TRUNC_MID_JSON"

NO_SELECTOR_JSON="$SANDBOX/no_selector.json"
printf '{"proxies":{"DIRECT":{"name":"DIRECT","type":"Direct"},"♻️自动":{"all":["Selector","b"],"name":"♻️自动","now":"b","type":"URLTest"}}}' >"$NO_SELECTOR_JSON"

ALL_DEFAULT_JSON="$SANDBOX/all_default.json"
printf '{"proxies":{"g1":{"all":["a","b"],"extra":{"https://t":{"alive":true,"history":[{"delay":10}]}},"name":"g1","now":"a","type":"Selector"}}}' >"$ALL_DEFAULT_JSON"

EMPTY_PROXIES_JSON="$SANDBOX/empty_proxies.json"
printf '{"proxies":{}}' >"$EMPTY_PROXIES_JSON"

SINGBOX_JSON="$SANDBOX/singbox.json"
cat <<'EOF' >"$SINGBOX_JSON"
{
  "proxies": {
    "选路组": {
      "type": "Selector",
      "name" : "选路组",
      "now" : "节点{}带:{符号",
      "all": [
        "默认{}节点",
        "节点{}带:{符号"
      ]
    },
    "默认组": {
      "type": "Selector",
      "name": "默认组",
      "now": "默认A",
      "all": ["默认A", "备选B"]
    }
  }
}
EOF
EXPECTED_SINGBOX="$SANDBOX/expected_singbox"
printf '选路组,节点{}带:{符号\n' >"$EXPECTED_SINGBOX"

# 转义序列恰好横跨 256 B 与 16384 B 分块边界（含被解码的组名与保留转义的节点名）
BOUNDARY_ESC_JSON="$SANDBOX/boundary_esc.json"
awk 'BEGIN {
    p1 = "{\"proxies\":{\"p1\":{\"type\":\"Direct\",\"name\":\"p1\",\"note\":\""
    # 让 \" 恰好落在第 256 与 257 字节之间
    pad1 = 256 - length(p1) - 1
    s = p1
    for (i = 0; i < pad1; i++) s = s "a"
    s = s "\\\"mid"
    # 再让组名里的 \u0026 恰好横跨第 16384 字节边界（\u00 在前块，26 在后块）
    prefix2 = "\"},\"g\":{\"type\":\"Selector\",\"all\":[\"a\",\"b\\\\c\"],\"now\":\"b\\\\c\",\"name\":\""
    pad2 = 16384 - length(s) - length(prefix2) - 4
    for (i = 0; i < pad2; i++) s = s "b"
    s = s prefix2 "\\u0026g\\\\1\"}}}"
    printf "%s", s
}' >"$BOUNDARY_ESC_JSON"
EXPECTED_BOUNDARY_ESC="$SANDBOX/expected_boundary_esc"
cat <<'EOF' >"$EXPECTED_BOUNDARY_ESC"
&g\1,b\\c
EOF

# 组名解码、节点名保留 JSON 转义、UTF-8/代理对与未配对代理处理
ESCAPED_GROUPS_JSON="$SANDBOX/escaped_groups.json"
cat <<'EOF' >"$ESCAPED_GROUPS_JSON"
{"proxies":{
  "1":{"type":"Selector","name":"group\\custom","all":["DIRECT","REJECT"],"now":"REJECT"},
  "2":{"type":"Selector","name":"group\\\\double","all":["DIRECT","REJECT"],"now":"REJECT"},
  "3":{"type":"Selector","name":"group\\new","all":["DIRECT","REJECT"],"now":"REJECT"},
  "4":{"type":"Selector","name":"Netflix \u0026 HBO","all":["DIRECT","node \u0026 2"],"now":"node \u0026 2"},
  "5":{"type":"Selector","name":"A-\u003eB","all":["DIRECT","node\"A\\B"],"now":"node\"A\\B"},
  "6":{"type":"Selector","name":"\u003cGroup\u003e","all":["DIRECT","b\/c"],"now":"b\/c"},
  "7":{"type":"Selector","name":"g\"q","all":["DIRECT","REJECT"],"now":"REJECT"},
  "8":{"type":"Selector","name":"a\/b","all":["DIRECT","REJECT"],"now":"REJECT"},
  "9":{"type":"Selector","name":"\u4e2d\u6587 \uD83D\uDE80","all":["DIRECT","REJECT"],"now":"REJECT"},
  "10":{"type":"Selector","name":"\ud83d\ude00","all":["DIRECT","REJECT"],"now":"REJECT"},
  "11":{"type":"Selector","name":"\uD800\u0041","all":["DIRECT","REJECT"],"now":"REJECT"},
  "12":{"type":"Selector","name":"\uD800\uD800\uDC00","all":["DIRECT","REJECT"],"now":"REJECT"},
  "13":{"type":"Selector","name":"\uDC00\uD800","all":["DIRECT","REJECT"],"now":"REJECT"},
  "14":{"type":"Selector","name":"\\u0041","all":["DIRECT","REJECT"],"now":"REJECT"}
}}
EOF
EXPECTED_ESCAPED_GROUPS="$SANDBOX/expected_escaped_groups"
LC_ALL=C awk 'BEGIN {
    fffd = sprintf("%c%c%c", 239, 191, 189)
    u10000 = sprintf("%c%c%c%c", 240, 144, 128, 128)
    print "group\\custom,REJECT"
    print "group\\\\double,REJECT"
    print "group\\new,REJECT"
    print "Netflix & HBO,node \\u0026 2"
    print "A->B,node\\\"A\\\\B"
    print "<Group>,b\\/c"
    print "g\"q,REJECT"
    print "a/b,REJECT"
    print "中文 🚀,REJECT"
    print "😀,REJECT"
    print fffd "A,REJECT"
    print fffd u10000 ",REJECT"
    print fffd fffd ",REJECT"
    print "\\u0041,REJECT"
}' >"$EXPECTED_ESCAPED_GROUPS"

# 键名/类型含 \uXXXX 转义，以及 "01" 与 "1" 强制字符串比较
ESCAPED_KEYS_JSON="$SANDBOX/escaped_keys.json"
cat <<'EOF' >"$ESCAPED_KEYS_JSON"
{"\u0070roxies":{"g":{"\u0074ype":"Sele\u0063tor","\u006eame":"group\\custom","\u0061ll":["01","1"],"\u006eow":"1"}}}
EOF
EXPECTED_ESCAPED_KEYS="$SANDBOX/expected_escaped_keys"
cat <<'EOF' >"$EXPECTED_ESCAPED_KEYS"
group\custom,1
EOF

# 默认值语义比较（不同 JSON 写法等价不写入；控制字符/NUL/哨兵边界保持区分；默认项含换行不阻塞其他组）
SEMANTIC_CMP_JSON="$SANDBOX/semantic_cmp.json"
cat <<'EOF' >"$SEMANTIC_CMP_JSON"
{"proxies":{
  "eq1":{"type":"Selector","name":"eq1","all":["A&B","C"],"now":"A\u0026B"},
  "eq2":{"type":"Selector","name":"eq2","all":["A/B","C"],"now":"A\/B"},
  "eq3":{"type":"Selector","name":"eq3","all":["\u4e2d","C"],"now":"中"},
  "def_lf":{"type":"Selector","name":"def\nonly","all":["x","y"],"now":"x"},
  "g4":{"type":"Selector","name":"g4","all":["a\\nb","a\nb"],"now":"a\nb"},
  "g5":{"type":"Selector","name":"g5","all":["a\u0000b","a\u00010b"],"now":"a\u00010b"},
  "g6":{"type":"Selector","name":"g6","all":["a\u0000b","a\\u0000b"],"now":"a\\u0000b"}
}}
EOF
EXPECTED_SEMANTIC_CMP="$SANDBOX/expected_semantic_cmp"
cat <<'EOF' >"$EXPECTED_SEMANTIC_CMP"
g4,a\nb
g5,a\u00010b
g6,a\\u0000b
EOF

# 不可在单行 configs/web_save 无歧义表示的非默认组名（LF/CR/NUL）应拒绝提交并保留原配置
GROUP_LF_JSON="$SANDBOX/group_lf.json"
printf '{"proxies":{"g":{"type":"Selector","name":"A\\nB","all":["DIRECT","REJECT"],"now":"REJECT"}}}\n' >"$GROUP_LF_JSON"

GROUP_U000A_JSON="$SANDBOX/group_u000a.json"
printf '{"proxies":{"g":{"type":"Selector","name":"A\\u000aB","all":["DIRECT","REJECT"],"now":"REJECT"}}}\n' >"$GROUP_U000A_JSON"

GROUP_CR_JSON="$SANDBOX/group_cr.json"
printf '{"proxies":{"g":{"type":"Selector","name":"A\\rB","all":["DIRECT","REJECT"],"now":"REJECT"}}}\n' >"$GROUP_CR_JSON"

GROUP_NUL_JSON="$SANDBOX/group_nul.json"
printf '{"proxies":{"g":{"type":"Selector","name":"A\\u0000B","all":["DIRECT","REJECT"],"now":"REJECT"}}}\n' >"$GROUP_NUL_JSON"

EMPTY_EXPECTED="$SANDBOX/empty_expected"
: >"$EMPTY_EXPECTED"

HUGE_SINGLE_JSON="$SANDBOX/huge_single.json"
awk 'BEGIN {
    printf "{\"proxies\":{\"大策略组\":{\"all\":["
    for (i = 1; i <= 4000; i++) {
        if (i > 1) printf ","
        printf "\"🇯🇵超长测试节点-专线-AnyTLS-%d\"", i
    }
    printf "],\"name\":\"大策略组\",\"now\":\"🇯🇵超长测试节点-专线-AnyTLS-4000\",\"type\":\"Selector\"}}}"
}' >"$HUGE_SINGLE_JSON"
EXPECTED_HUGE_SINGLE="$SANDBOX/expected_huge_single"
printf '大策略组,🇯🇵超长测试节点-专线-AnyTLS-4000\n' >"$EXPECTED_HUGE_SINGLE"

run_spec() {
    if run_web_save_case "$@"; then
        printf 'PASS %s\n' "$1"
    else
        failures=$((failures + 1))
    fi
}

run_spec large_curl curl 0 200 0 "$LARGE_JSON" none 0 "$EXPECTED_LARGE"
run_spec large_wget_gnu wget-gnu 0 200 0 "$LARGE_JSON" none 0 "$EXPECTED_LARGE"
run_spec large_wget_uclient wget-uclient 0 200 0 "$LARGE_JSON" none 0 "$EXPECTED_LARGE"
run_spec busybox_wget_rejected wget-busybox 0 200 0 "$LARGE_JSON" keep 1 "$EMPTY_EXPECTED"
run_spec unchanged_no_replace curl 0 200 0 "$LARGE_JSON" same 0 "$EXPECTED_LARGE"
run_spec no_cmp_fallback curl 0 200 0 "$LARGE_JSON" same 0 "$EXPECTED_LARGE" cmp
run_spec no_cmp_missing_lf curl 0 200 0 "$SINGBOX_JSON" nolf 0 "$EXPECTED_SINGBOX" cmp
run_spec no_mktemp_fallback curl 0 200 0 "$LARGE_JSON" none 0 "$EXPECTED_LARGE" mktemp
run_spec huge_single_selector curl 0 200 0 "$HUGE_SINGLE_JSON" none 0 "$EXPECTED_HUGE_SINGLE"
run_spec singbox_pretty_special curl 0 200 0 "$SINGBOX_JSON" none 0 "$EXPECTED_SINGBOX"
run_spec escape_chunk_boundaries curl 0 200 0 "$BOUNDARY_ESC_JSON" none 0 "$EXPECTED_BOUNDARY_ESC"
run_spec escaped_group_names_decoded curl 0 200 0 "$ESCAPED_GROUPS_JSON" none 0 "$EXPECTED_ESCAPED_GROUPS"
run_spec escaped_keys_and_type curl 0 200 0 "$ESCAPED_KEYS_JSON" none 0 "$EXPECTED_ESCAPED_KEYS"
run_spec semantic_default_compare curl 0 200 0 "$SEMANTIC_CMP_JSON" none 0 "$EXPECTED_SEMANTIC_CMP"
run_spec unrepresentable_group_lf curl 0 200 0 "$GROUP_LF_JSON" keep 1 "$EMPTY_EXPECTED"
run_spec unrepresentable_group_u000a curl 0 200 0 "$GROUP_U000A_JSON" keep 1 "$EMPTY_EXPECTED"
run_spec unrepresentable_group_cr curl 0 200 0 "$GROUP_CR_JSON" keep 1 "$EMPTY_EXPECTED"
run_spec unrepresentable_group_nul curl 0 200 0 "$GROUP_NUL_JSON" keep 1 "$EMPTY_EXPECTED"
run_spec preserve_mode_0640 curl 0 200 0 "$LARGE_JSON" mode0640 0 "$EXPECTED_LARGE"
run_spec replace_mode_0444 curl 0 200 0 "$LARGE_JSON" mode0444 0 "$EXPECTED_LARGE"
run_spec target_is_dir curl 0 200 0 "$LARGE_JSON" dir 1 "$EMPTY_EXPECTED"
run_spec no_selector_clears curl 0 200 0 "$NO_SELECTOR_JSON" keep 0 "$EMPTY_EXPECTED"
run_spec all_default_extra_clears curl 0 200 0 "$ALL_DEFAULT_JSON" keep 0 "$EMPTY_EXPECTED"
run_spec empty_proxies_clears curl 0 200 0 "$EMPTY_PROXIES_JSON" keep 0 "$EMPTY_EXPECTED"
run_spec curl_fail_22_partial curl 22 401 1 "$LARGE_JSON" keep 1 "$EMPTY_EXPECTED"
run_spec curl_fail_18_partial curl 18 200 1 "$LARGE_JSON" keep 1 "$EMPTY_EXPECTED"
run_spec curl_http_302 curl 0 302 0 "$LARGE_JSON" keep 1 "$EMPTY_EXPECTED"
run_spec curl_http_206 curl 0 206 0 "$LARGE_JSON" keep 1 "$EMPTY_EXPECTED"
run_spec curl_http_204 curl 0 204 0 "$EMPTY_JSON" keep 1 "$EMPTY_EXPECTED"
run_spec wget_fail_4_partial wget-gnu 4 0 1 "$LARGE_JSON" keep 1 "$EMPTY_EXPECTED"
run_spec wget_fail_8_partial wget-gnu 8 0 1 "$LARGE_JSON" keep 1 "$EMPTY_EXPECTED"
run_spec empty_resp curl 0 200 0 "$EMPTY_JSON" keep 1 "$EMPTY_EXPECTED"
run_spec empty_brace curl 0 200 0 "$BRACE_JSON" keep 1 "$EMPTY_EXPECTED"
run_spec space_brace curl 0 200 0 "$SPACE_BRACE_JSON" keep 1 "$EMPTY_EXPECTED"
run_spec unexpected_json curl 0 200 0 "$UNEXPECTED_JSON" keep 1 "$EMPTY_EXPECTED"
run_spec msg_proxies_json curl 0 200 0 "$MSG_PROXIES_JSON" keep 1 "$EMPTY_EXPECTED"
run_spec null_proxies_json curl 0 200 0 "$NULL_PROXIES_JSON" keep 1 "$EMPTY_EXPECTED"
run_spec arr_proxies_json curl 0 200 0 "$ARR_PROXIES_JSON" keep 1 "$EMPTY_EXPECTED"
run_spec dup_proxies_json curl 0 200 0 "$DUP_PROXIES_JSON" keep 1 "$EMPTY_EXPECTED"
run_spec member_null_json curl 0 200 0 "$MEMBER_NULL_JSON" keep 1 "$EMPTY_EXPECTED"
run_spec sel_no_now_json curl 0 200 0 "$SEL_NO_NOW_JSON" keep 1 "$EMPTY_EXPECTED"
run_spec sel_no_all_json curl 0 200 0 "$SEL_NO_ALL_JSON" keep 1 "$EMPTY_EXPECTED"
run_spec sel_bad_all0_json curl 0 200 0 "$SEL_BAD_ALL0_JSON" keep 1 "$EMPTY_EXPECTED"
run_spec sel_empty_all_json curl 0 200 0 "$SEL_EMPTY_ALL_JSON" keep 1 "$EMPTY_EXPECTED"
run_spec ctrl_tab_json curl 0 200 0 "$CTRL_TAB_JSON" keep 1 "$EMPTY_EXPECTED"
run_spec ctrl_cr_json curl 0 200 0 "$CTRL_CR_JSON" keep 1 "$EMPTY_EXPECTED"
run_spec trunc_obj_json curl 0 200 0 "$TRUNC_OBJ_JSON" keep 1 "$EMPTY_EXPECTED"
run_spec trunc_mid_json curl 0 200 0 "$TRUNC_MID_JSON" keep 1 "$EMPTY_EXPECTED"

if [ "$(id -u)" -ne 0 ]; then
    run_spec readonly_configs curl 0 200 0 "$LARGE_JSON" readonly 1 "$EMPTY_EXPECTED"
fi

# 故障注入（P0 模拟）：BusyBox awk 在 ENOSPC 时截断写入仍返回 0，必须通过字节数核对拒绝提交
if (
    case_name=awk_silent_zero_truncation
    work="$SANDBOX/$case_name"
    CRASHDIR="$work/crash"
    TMPDIR="$work/tmp"
    mock_bin="$work/bin"
    mkdir -p "$CRASHDIR/libs" "$CRASHDIR/configs" "$TMPDIR"
    cp "$ROOT/scripts/libs/web_save.sh" "$CRASHDIR/libs/"
    make_guarded_bin "$mock_bin" "$work/guard.log" ""
    install_mock_curl "$mock_bin" "$LARGE_JSON" 0 200 0 ""
    target="$CRASHDIR/configs/web_save"
    printf '原有组,原有节点\n' >"$target"
    before_ino=$(inode_of "$target")
    orig_path=$PATH
    PATH="$mock_bin"
    export PATH
    . "$CRASHDIR/libs/web_save.sh"
    _web_save_extract_selectors() {
        printf 'partial' >"$2"
        printf '109\n'
        return 0
    }
    if web_save 2>"$work/err"; then fail "expected failure on silent truncated output"; fi
    PATH=$orig_path
    export PATH
    [ ! -s "$work/err" ] || fail "unexpected stderr: $(cat "$work/err")"
    [ "$(inode_of "$target")" = "$before_ino" ] || fail "target inode changed"
    [ "$(cat "$target")" = '原有组,原有节点' ] || fail "target content modified"
    [ -z "$(ls -A "$TMPDIR")" ] || fail "TMPDIR leaked"
); then
    printf 'PASS awk_silent_zero_truncation\n'
else
    failures=$((failures + 1))
fi

# 故障注入：awk 显式返回错误
if (
    case_name=awk_explicit_fail
    work="$SANDBOX/$case_name"
    CRASHDIR="$work/crash"
    TMPDIR="$work/tmp"
    mock_bin="$work/bin"
    mkdir -p "$CRASHDIR/libs" "$CRASHDIR/configs" "$TMPDIR"
    cp "$ROOT/scripts/libs/web_save.sh" "$CRASHDIR/libs/"
    make_guarded_bin "$mock_bin" "$work/guard.log" ""
    install_mock_curl "$mock_bin" "$LARGE_JSON" 0 200 0 ""
    target="$CRASHDIR/configs/web_save"
    printf '原有组,原有节点\n' >"$target"
    before_ino=$(inode_of "$target")
    orig_path=$PATH
    PATH="$mock_bin"
    export PATH
    . "$CRASHDIR/libs/web_save.sh"
    _web_save_extract_selectors() {
        printf 'partial,only\n' >"$2"
        return 2
    }
    if web_save 2>"$work/err"; then fail "expected failure when extractor fails"; fi
    PATH=$orig_path
    export PATH
    [ "$(inode_of "$target")" = "$before_ino" ] || fail "target inode changed"
    [ "$(cat "$target")" = '原有组,原有节点' ] || fail "target content modified"
    [ -z "$(ls -A "$TMPDIR")" ] || fail "TMPDIR leaked"
); then
    printf 'PASS awk_explicit_fail\n'
else
    failures=$((failures + 1))
fi

# 故障注入：cmp 返回 2（比较错误）时保留原配置
if (
    case_name=cmp_error_exit_2
    work="$SANDBOX/$case_name"
    CRASHDIR="$work/crash"
    TMPDIR="$work/tmp"
    mock_bin="$work/bin"
    mkdir -p "$CRASHDIR/libs" "$CRASHDIR/configs" "$TMPDIR"
    cp "$ROOT/scripts/libs/web_save.sh" "$CRASHDIR/libs/"
    make_guarded_bin "$mock_bin" "$work/guard.log" ""
    install_mock_curl "$mock_bin" "$LARGE_JSON" 0 200 0 ""
    target="$CRASHDIR/configs/web_save"
    printf '原有组,原有节点\n' >"$target"
    before_ino=$(inode_of "$target")
    orig_path=$PATH
    PATH="$mock_bin"
    export PATH
    . "$CRASHDIR/libs/web_save.sh"
    cmp() { return 2; }
    if web_save 2>"$work/err"; then fail "expected failure when cmp exits 2"; fi
    PATH=$orig_path
    export PATH
    [ "$(inode_of "$target")" = "$before_ino" ] || fail "target inode changed"
    [ "$(cat "$target")" = '原有组,原有节点' ] || fail "target content modified"
    [ -z "$(ls -A "$TMPDIR")" ] || fail "TMPDIR leaked"
); then
    printf 'PASS cmp_error_exit_2\n'
else
    failures=$((failures + 1))
fi

# 故障注入：最终 mv 失败时清理暂存并保留原配置
if (
    case_name=commit_mv_fail
    work="$SANDBOX/$case_name"
    CRASHDIR="$work/crash"
    TMPDIR="$work/tmp"
    mock_bin="$work/bin"
    mkdir -p "$CRASHDIR/libs" "$CRASHDIR/configs" "$TMPDIR"
    cp "$ROOT/scripts/libs/web_save.sh" "$CRASHDIR/libs/"
    make_guarded_bin "$mock_bin" "$work/guard.log" ""
    install_mock_curl "$mock_bin" "$LARGE_JSON" 0 200 0 ""
    target="$CRASHDIR/configs/web_save"
    printf '原有组,原有节点\n' >"$target"
    before_ino=$(inode_of "$target")
    orig_path=$PATH
    PATH="$mock_bin"
    export PATH
    . "$CRASHDIR/libs/web_save.sh"
    mv() { return 1; }
    if web_save 2>"$work/err"; then fail "expected failure when mv fails"; fi
    PATH=$orig_path
    export PATH
    [ ! -s "$work/err" ] || fail "unexpected stderr: $(cat "$work/err")"
    [ "$(inode_of "$target")" = "$before_ino" ] || fail "target inode changed"
    [ "$(cat "$target")" = '原有组,原有节点' ] || fail "target content modified"
    [ -z "$(ls -A "$TMPDIR")" ] || fail "TMPDIR leaked"
    stage_left=$(ls -A "$CRASHDIR/configs" | grep '^\.web_save\.' || true)
    [ -z "$stage_left" ] || fail "stage file leaked: $stage_left"
); then
    printf 'PASS commit_mv_fail\n'
else
    failures=$((failures + 1))
fi

# 无 mktemp 时候选冲突（已有普通文件与悬空符号链接）与 64 槽耗尽测试
if (
    case_name=mktemp_fallback_collisions
    work="$SANDBOX/$case_name"
    mock_bin="$work/bin"
    mkdir -p "$work/d"
    make_guarded_bin "$mock_bin" "$work/guard.log" "mktemp"
    printf 'x\n' >"$work/d/.web_save.$$.0"
    ln -s "$work/d/nonexistent" "$work/d/.web_save.$$.1"
    orig_path=$PATH
    PATH="$mock_bin"
    export PATH
    . "$ROOT/scripts/libs/web_save.sh"
    f=$(_web_save_mktemp file "$work/d" .web_save) || fail "expected fallback to skip 0 and 1"
    [ "$f" = "$work/d/.web_save.$$.2" ] || fail "unexpected stage path: $f"
    [ -L "$work/d/.web_save.$$.1" ] && [ ! -e "$work/d/nonexistent" ] || fail "symlink target was touched"
    i=0
    while [ "$i" -lt 64 ]; do
        : >"$work/d/.full.$$.$i"
        i=$((i + 1))
    done
    if _web_save_mktemp file "$work/d" .full >/dev/null 2>&1; then
        fail "expected failure when all 64 slots occupied"
    fi
    PATH=$orig_path
    export PATH
); then
    printf 'PASS mktemp_fallback_collisions\n'
else
    failures=$((failures + 1))
fi

# 故障注入：get_save 中 cat 失败必须返回 1 且清理临时目录
if (
    case_name=get_save_cat_fail
    work="$SANDBOX/$case_name"
    TMPDIR="$work/tmp"
    mock_bin="$work/bin"
    mkdir -p "$TMPDIR"
    make_guarded_bin "$mock_bin" "$work/guard.log" ""
    install_mock_curl "$mock_bin" "$LARGE_JSON" 0 200 0 ""
    orig_path=$PATH
    PATH="$mock_bin"
    export PATH
    . "$ROOT/scripts/libs/web_save.sh"
    cat() { return 2; }
    if get_save "http://127.0.0.1:${db_port}/proxies" >"$work/out" 2>"$work/err"; then
        fail "expected get_save to fail when cat fails"
    fi
    PATH=$orig_path
    export PATH
    [ -z "$(ls -A "$TMPDIR")" ] || fail "TMPDIR leaked after cat fail"
); then
    printf 'PASS get_save_cat_fail\n'
else
    failures=$((failures + 1))
fi

# 直接测试 get_save_file：失败时不主动删除调用前已存在路径，仅清理本次新建文件
if (
    case_name=get_save_file_existing_not_removed
    work="$SANDBOX/$case_name"
    mock_bin="$work/bin"
    mkdir -p "$work"
    make_guarded_bin "$mock_bin" "$work/guard.log" ""
    install_mock_curl "$mock_bin" "$EMPTY_JSON" 22 401 0 ""
    orig_path=$PATH
    PATH="$mock_bin"
    export PATH
    . "$ROOT/scripts/libs/web_save.sh"
    existing="$work/keep_me"
    printf 'keep\n' >"$existing"
    if get_save_file "http://127.0.0.1:${db_port}/proxies" "$existing" 2>"$work/err"; then
        fail "expected get_save_file failure"
    fi
    [ -f "$existing" ] || fail "existing output path was removed"
    fresh="$work/fresh_out"
    if get_save_file "http://127.0.0.1:${db_port}/proxies" "$fresh" 2>"$work/err"; then
        fail "expected get_save_file failure on fresh path"
    fi
    [ ! -e "$fresh" ] || fail "fresh failed output not removed"
    PATH=$orig_path
    export PATH
); then
    printf 'PASS get_save_file_existing_not_removed\n'
else
    failures=$((failures + 1))
fi

# 同父 shell 并发调用 get_save（无 mktemp 路径亦不冲突）
if (
    case_name=concurrent_get_save_no_mktemp
    work="$SANDBOX/$case_name"
    TMPDIR="$work/tmp"
    mock_bin="$work/bin"
    mkdir -p "$TMPDIR"
    make_guarded_bin "$mock_bin" "$work/guard.log" "mktemp"
    cat <<'EOF' >"$mock_bin/curl"
#!/bin/sh
[ "$1" = "--version" ] && { printf 'curl 8.4.0\n'; exit 0; }
out=
url=
while [ $# -gt 0 ]; do
    case "$1" in
        -o) shift; out=$1 ;;
        http://*) url=$1 ;;
    esac
    shift
done
sleep 1
printf '{"url":"%s"}\n' "$url" >"$out"
printf '200'
exit 0
EOF
    chmod +x "$mock_bin/curl"
    orig_path=$PATH
    PATH="$mock_bin"
    export PATH
    . "$ROOT/scripts/libs/web_save.sh"
    get_save "http://127.0.0.1:${db_port}/one" >"$work/o1" &
    p1=$!
    get_save "http://127.0.0.1:${db_port}/two" >"$work/o2" &
    p2=$!
    wait "$p1" || fail "p1 failed"
    wait "$p2" || fail "p2 failed"
    PATH=$orig_path
    export PATH
    [ "$(cat "$work/o1")" = "{\"url\":\"http://127.0.0.1:${db_port}/one\"}" ] || fail "o1 mismatch: $(cat "$work/o1")"
    [ "$(cat "$work/o2")" = "{\"url\":\"http://127.0.0.1:${db_port}/two\"}" ] || fail "o2 mismatch: $(cat "$work/o2")"
    [ -z "$(ls -A "$TMPDIR")" ] || fail "TMPDIR leaked after concurrent get_save"
); then
    printf 'PASS concurrent_get_save_no_mktemp\n'
else
    failures=$((failures + 1))
fi

# TMPDIR 未设置时的默认 /tmp 回退
if (
    case_name=unset_tmpdir_fallback
    work="$SANDBOX/$case_name"
    CRASHDIR="$work/crash"
    mock_bin="$work/bin"
    mkdir -p "$CRASHDIR/configs"
    make_guarded_bin "$mock_bin" "$work/guard.log" ""
    install_mock_curl "$mock_bin" "$SINGBOX_JSON" 0 200 0 ""
    orig_path=$PATH
    PATH="$mock_bin"
    export PATH
    unset TMPDIR
    . "$ROOT/scripts/libs/web_save.sh"
    web_save || fail "web_save failed with unset TMPDIR"
    PATH=$orig_path
    export PATH
    cmp -s "$CRASHDIR/configs/web_save" "$EXPECTED_SINGBOX" || fail "saved mismatch with unset TMPDIR"
); then
    printf 'PASS unset_tmpdir_fallback\n'
else
    failures=$((failures + 1))
fi

# 验证 menus/override.sh 管道消费 get_save 的精确组名列表（大响应）
if (
    case_name=override_get_save_pipe
    work="$SANDBOX/$case_name"
    TMPDIR="$work/tmp"
    mock_bin="$work/bin"
    mkdir -p "$TMPDIR"
    make_guarded_bin "$mock_bin" "$work/guard.log" ""
    install_mock_curl "$mock_bin" "$LARGE_JSON" 0 200 0 ""
    orig_path=$PATH
    PATH="$mock_bin"
    export PATH
    . "$ROOT/scripts/libs/web_save.sh"
    groups=$(get_save "http://127.0.0.1:${db_port}/proxies" | sed 's/:{/!/g' | awk -F '!' '{for(i=1;i<=NF;i++) print $i}' | grep -aE '"Selector|URLTest|LoadBalance"' | grep -aoE '"name":.*"now":".*",' | awk -F '"' '{print "#"$4}' | tr -d '\n')
    PATH=$orig_path
    export PATH
    expected_groups='#主策略组.example#🔥AI分组#AnyTLS#默认含extra#GLOBAL#♻️自动选择'
    [ "$groups" = "$expected_groups" ] || fail "expected [$expected_groups], got [$groups]"
    [ -z "$(ls -A "$TMPDIR")" ] || fail "TMPDIR leaked in override_get_save_pipe"
); then
    printf 'PASS override_get_save_pipe\n'
else
    failures=$((failures + 1))
fi

# 验证常规名称（中文/空格/emoji/括号/冒号）web_save -> web_restore 往返一致
if (
    case_name=save_restore_roundtrip
    work="$SANDBOX/$case_name"
    CRASHDIR="$work/crash"
    TMPDIR="$work/tmp"
    mock_bin="$work/bin"
    mkdir -p "$CRASHDIR/configs" "$TMPDIR"
    make_guarded_bin "$mock_bin" "$work/guard.log" ""
    install_mock_curl "$mock_bin" "$LARGE_JSON" 0 200 0 ""
    orig_path=$PATH
    PATH="$mock_bin"
    export PATH
    . "$ROOT/scripts/libs/web_save.sh"
    . "$ROOT/scripts/libs/web_restore.sh"
    web_save || fail "web_save failed"
    put_log="$work/put.log"
    put_save() {
        printf '%s|%s\n' "$1" "$2" >>"$put_log"
    }
    web_restore
    PATH=$orig_path
    export PATH
    expected_put="$work/expected_put"
    cat <<EOF >"$expected_put"
http://127.0.0.1:${db_port}/proxies/主策略组.example|{"name":"🇭🇰备用线路-A"}
http://127.0.0.1:${db_port}/proxies/🔥AI分组|{"name":"🇸🇬新加坡-专线(AnyTLS)"}
http://127.0.0.1:${db_port}/proxies/AnyTLS|{"name":"🌏自动线路(AnyTLS)-地址: test.invalid"}
EOF
    cmp -s "$put_log" "$expected_put" || fail "roundtrip mismatch: $(cat "$put_log")"
); then
    printf 'PASS save_restore_roundtrip\n'
else
    failures=$((failures + 1))
fi

# 验证含反斜杠与 Go HTML 转义（\u0026/\u003e）的组名及转义节点名在 web_save -> web_restore 往返正确
if (
    case_name=save_restore_escaped_roundtrip
    work="$SANDBOX/$case_name"
    CRASHDIR="$work/crash"
    TMPDIR="$work/tmp"
    mock_bin="$work/bin"
    mkdir -p "$CRASHDIR/configs" "$TMPDIR"
    make_guarded_bin "$mock_bin" "$work/guard.log" ""
    escaped_rt_json="$work/escaped_rt.json"
    cat <<'EOF' >"$escaped_rt_json"
{"proxies":{
  "g1":{"type":"Selector","name":"group\\custom","all":["DIRECT","node\\custom"],"now":"node\\custom"},
  "g2":{"type":"Selector","name":"Netflix \u0026 HBO","all":["DIRECT","node \u0026 2"],"now":"node \u0026 2"},
  "g3":{"type":"Selector","name":"A-\u003eB","all":["DIRECT","node\"A\\B"],"now":"node\"A\\B"},
  "g4":{"type":"Selector","name":"\u4e2d\u6587 \uD83D\uDE80","all":["DIRECT","REJECT"],"now":"REJECT"}
}}
EOF
    install_mock_curl "$mock_bin" "$escaped_rt_json" 0 200 0 ""
    orig_path=$PATH
    PATH="$mock_bin"
    export PATH
    . "$ROOT/scripts/libs/web_save.sh"
    . "$ROOT/scripts/libs/web_restore.sh"
    web_save || fail "web_save failed"
    put_log="$work/put.log"
    put_save() {
        printf '%s|%s\n' "$1" "$2" >>"$put_log"
    }
    web_restore
    PATH=$orig_path
    export PATH
    expected_put="$work/expected_put"
    cat <<'EOF' | sed "s|__PORT__|${db_port}|g" >"$expected_put"
http://127.0.0.1:__PORT__/proxies/group\custom|{"name":"node\\custom"}
http://127.0.0.1:__PORT__/proxies/Netflix%20&%20HBO|{"name":"node \u0026 2"}
http://127.0.0.1:__PORT__/proxies/A->B|{"name":"node\"A\\B"}
http://127.0.0.1:__PORT__/proxies/中文%20🚀|{"name":"REJECT"}
EOF
    cmp -s "$put_log" "$expected_put" || fail "escaped roundtrip mismatch: $(cat "$put_log")"
); then
    printf 'PASS save_restore_escaped_roundtrip\n'
else
    failures=$((failures + 1))
fi

# set -e 环境下直接调用 web_save 更新变更配置也应正常工作
if (
    case_name=set_e_caller_update
    work="$SANDBOX/$case_name"
    CRASHDIR="$work/crash"
    TMPDIR="$work/tmp"
    mock_bin="$work/bin"
    mkdir -p "$CRASHDIR/configs" "$TMPDIR"
    make_guarded_bin "$mock_bin" "$work/guard.log" ""
    install_mock_curl "$mock_bin" "$SINGBOX_JSON" 0 200 0 ""
    printf '旧组,旧节点\n' >"$CRASHDIR/configs/web_save"
    orig_path=$PATH
    PATH="$mock_bin"
    export PATH
    . "$ROOT/scripts/libs/web_save.sh"
    set -e
    web_save
    PATH=$orig_path
    export PATH
    cmp -s "$CRASHDIR/configs/web_save" "$EXPECTED_SINGBOX" || fail "set -e update mismatch"
); then
    printf 'PASS set_e_caller_update\n'
else
    failures=$((failures + 1))
fi

[ "$failures" -eq 0 ] || exit 1
printf 'web_save tests passed\n'
