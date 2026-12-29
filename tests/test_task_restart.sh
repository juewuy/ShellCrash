#!/bin/sh
# 通过已安装的任务入口验证任务 103 不会启动已停止的服务。
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
CRASHDIR=$(mktemp -d)
trap 'rm -rf "$CRASHDIR"' EXIT
export CRASHDIR
mkdir -p "$CRASHDIR"/libs "$CRASHDIR"/task "$CRASHDIR"/bin
cp "$ROOT/scripts/menus/task_cmd.sh" "$CRASHDIR/task/task.sh"
cp "$ROOT/public/task_chs.list" "$ROOT/public/task_en.list" "$CRASHDIR/task/"
for lib in check_cmd set_config web_get_bin; do
    : >"$CRASHDIR/libs/$lib.sh"
done
cat >"$CRASHDIR/libs/get_config.sh" <<'SH'
firewall_area=$TEST_AREA
table=123
SH
cat >"$CRASHDIR/libs/i18n.sh" <<'SH'
load_lang() { . "$TEST_ROOT/scripts/lang/$i18n/$1.lang"; }
SH
cat >"$CRASHDIR/libs/logger.sh" <<'SH'
logger() { printf '%s\n' "$1"; }
SH
cat >"$CRASHDIR/bin/pidof" <<'SH'
#!/bin/sh
[ "$1" = CrashCore ] && [ "$TEST_CORE" = yes ] && printf '%s\n' 1234
SH
cat >"$CRASHDIR/bin/ip" <<'SH'
#!/bin/sh
[ "$*" = 'route show table 123 default' ] || exit 1
case "$TEST_ROUTE" in
    default) printf '%s\n' 'default via 192.0.2.1 dev br-lan' ;;
    other) printf '%s\n' '192.0.2.0/24 dev br-lan' ;;
esac
SH
cat >"$CRASHDIR/start.sh" <<'SH'
#!/bin/sh
printf '%s\n' "$1" >>"$CRASHDIR/calls"
exit "$TEST_EXIT"
SH
chmod +x "$CRASHDIR/bin/pidof" "$CRASHDIR/bin/ip" "$CRASHDIR/start.sh"
PATH="$CRASHDIR/bin:$PATH"
TEST_ROOT="$ROOT"
TEST_EXIT=0
export PATH TEST_ROOT TEST_EXIT

run_task() {
    i18n=$1 TEST_AREA=$2 TEST_CORE=$3 TEST_ROUTE=$4 \
        sh "$CRASHDIR/task/task.sh" "$5" 'test'
}
skip_case() {
    : >"$CRASHDIR/calls"
    run_task "$1" "$2" "$3" "$4" 103 | grep -Fq "$5"
    [ ! -s "$CRASHDIR/calls" ]
}
skip_case chs 1 no none '跳过：服务未运行'
touch "$CRASHDIR/.dis_startup"
skip_case en 1 no none 'skipped: service is not running'
skip_case en 5 no none 'skipped: service is not running'
skip_case en 5 no other 'skipped: service is not running'
skip_case en 1 no default 'skipped: service is not running'

run_task en 1 yes none 103 | grep -Fq 'success'
run_task chs 5 no default 103 | grep -Fq '成功'
run_task en 1 no none 101 | grep -Fq 'success'
TEST_EXIT=1
run_task en 1 yes none 103 | grep -Fq 'failed'
[ "$(cat "$CRASHDIR/calls")" = "$(printf '%s\n' restart restart start restart)" ]
echo 'Scheduled restart tests passed'
