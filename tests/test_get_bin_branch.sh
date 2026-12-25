#!/bin/sh
# get_bin：update_url 自带分支时，rules/ 和 public/ 同样须从 dev 分支下载 (#1377)
set -e

ROOT=$(cd "$(dirname "$0")/.." && pwd)
CRASHDIR="$ROOT/scripts"
. "$CRASHDIR/libs/web_get_bin.sh"

CRASHDIR=$(mktemp -d)
trap 'rm -rf "$CRASHDIR"' EXIT
mkdir "$CRASHDIR/configs"
cp "$ROOT/public/servers_chs.list" "$CRASHDIR/configs/"

# 替身：不联网，只输出 get_bin 请求的地址
webget() { printf '%s\n' "$2"; }

failures=0
# 参数：用例名 文件 实际地址 期望地址
check() {
    [ "$3" = "$4" ] && return 0
    printf 'FAIL %s: %s\n  want: %s\n  got:  %s\n' "$1" "$2" "$4" "$3" >&2
    return 1
}

# 参数：用例名 update_url rules/和public/的期望地址前缀（其他文件始终使用原地址）
run_case() {
    if (
        update_url=$2 url_id='' release_type=''
        for file in rules/clash_providers/DustinWin_RS_Full.yaml public/servers_chs.list; do
            check "$1" "$file" "$(get_bin /dev/null "$file")" "$3/$file" || exit 1
        done
        for file in bin/version version ShellCrash.tar.gz tools/ShellDDNS.sh; do
            check "$1" "$file" "$(get_bin /dev/null "$file")" "$2/$file" || exit 1
        done
    ); then
        printf 'PASS %s\n' "$1"
    else
        failures=$((failures + 1))
    fi
}

# 安装脚本写入的地址，末尾为所选分支
JSDELIVR=https://testingcf.jsdelivr.net/gh/juewuy/ShellCrash
RAW=https://raw.githubusercontent.com/juewuy/ShellCrash
MIRROR=https://gh.jwsc.eu.org
for branch in stable master dev; do
    run_case "jsdelivr@$branch" "$JSDELIVR@$branch" "$JSDELIVR@dev"
    run_case "raw/$branch" "$RAW/$branch" "$RAW/dev"
    run_case "mirror/$branch" "$MIRROR/$branch" "$MIRROR/dev"
done
run_case trailing_slash "$MIRROR/stable/" "$MIRROR/dev"
run_case only_last_part https://example.invalid/stable/stable https://example.invalid/stable/dev

# 末尾不是已知分支的自定义地址保持原样
for url in \
    http://t.jwsc.eu.org \
    http://192.168.1.2:8080/ \
    http://stable \
    https://example.invalid/stable/ShellCrash \
    https://example.invalid/unstable \
    https://example.invalid/stable-mirror \
    "$JSDELIVR@1.9.4"; do
    run_case "unchanged $url" "$url" "$url"
done

# 与按 url_id 选择的源使用同一分支，update_url 为空时使用默认地址
for url in '' "$JSDELIVR@stable" "$JSDELIVR@master"; do
    if (
        for file in rules/clash_providers/DustinWin_RS_Full.yaml public/servers_chs.list; do
            check same_as_url_id "$file" \
                "$(update_url=$url url_id='' release_type='' && get_bin /dev/null "$file")" \
                "$(update_url='' url_id=104 release_type=stable && get_bin /dev/null "$file")" || exit 1
        done
    ); then
        printf 'PASS same_as_url_id %s\n' "${url:-default}"
    else
        failures=$((failures + 1))
    fi
done

[ "$failures" -eq 0 ] || exit 1
printf 'get_bin branch tests passed\n'
