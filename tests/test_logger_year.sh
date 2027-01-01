#!/bin/sh
# 跨年前后几天，日志中的年份必须与当天日期一致
set -e

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SANDBOX=$(mktemp -d)
trap 'rm -rf "$SANDBOX"' EXIT
CRASHDIR=$SANDBOX
mkdir "$SANDBOX/libs"
: >"$SANDBOX/libs/web_json.sh"
# logger.sh 写死了日志目录，替换为临时目录，避免写入正在使用的日志
sed "s|TMPDIR=/tmp/ShellCrash|TMPDIR=$SANDBOX|" "$ROOT/scripts/libs/logger.sh" >"$SANDBOX/libs/logger.sh"
. "$SANDBOX/libs/logger.sh"
date() { command date -d "$now" "$@"; }

for day in 2024-12-29 2024-12-30 2024-12-31 2025-01-01 2026-12-31 2027-01-01 2027-01-02 2027-01-03 2027-01-04; do
    now="$day 12:34:56"
    logger 'test' 0 off || true
    line=$(tail -n 1 "$SANDBOX/ShellCrash.log")
    [ "$line" = "${day}_12:34:56~test" ] || {
        printf '%s: %s\n' "$day" "$line"
        exit 1
    }
done
