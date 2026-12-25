#!/bin/sh
# End-to-end POSIX sh tests for oixCloud core loop support in ShellCrash.
set -e

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SANDBOX=$(mktemp -d)
trap 'rm -rf "$SANDBOX"' EXIT HUP INT TERM

fail() {
    printf 'FAIL: %s\n' "$1" >&2
    exit 1
}

assert_eq() {
    [ "$1" = "$2" ] || fail "expected '$2', got '$1' ($3)"
}

# Prepare isolated ShellCrash workspace
CRASHDIR="$SANDBOX/crash"
BINDIR="$CRASHDIR"
TMPDIR="$SANDBOX/tmp"
mkdir -p "$CRASHDIR/configs" "$CRASHDIR/yamls" "$TMPDIR"
cp -R "$ROOT/scripts/libs" "$CRASHDIR/libs"
cp -R "$ROOT/scripts/starts" "$CRASHDIR/starts"
cp -R "$ROOT/scripts/lang" "$CRASHDIR/lang"
printf '#test cfg\n' >"$CRASHDIR/configs/ShellCrash.cfg"
printf 'chs\n' >"$CRASHDIR/configs/i18n.cfg"
printf 'TMPDIR=%s\nBINDIR=%s\n' "$TMPDIR" "$BINDIR" >"$CRASHDIR/configs/directories.env"
printf 'COMMAND="%s/CrashCore -d %s -f %s/config.yaml"\n' "$TMPDIR" "$BINDIR" "$TMPDIR" >"$CRASHDIR/configs/command.env"

. "$CRASHDIR/libs/set_config.sh"
. "$CRASHDIR/libs/oix_tools.sh"

# 1. Token validation & masking
VALID_TOK='0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef'
oix_valid_token "$VALID_TOK" || fail '64-hex token should be valid'
! oix_valid_token '0123456789abcdef0123456789abcde' || fail '31-char token must fail'
! oix_valid_token '0123456789ABCDEF0123456789ABCDEF' || fail 'uppercase hex token must fail'
! oix_valid_token 'not-hex-0123456789abcdef0123456789abcdef' || fail 'non-hex token must fail'
assert_eq "$(oix_mask_token "$VALID_TOK")" '012345...cdef' 'mask token'

# 2. Pure POSIX awk JSON parser & escape
assert_eq "$(oix_json_escape 'a"b\c')" 'a\"b\\c' 'json escape'
assert_eq "$(oix_json_get '{"token":"abc123"}' token)" 'abc123' 'simple json get'
assert_eq "$(oix_json_get '{"account":{"token":"nested"},"token":"top_val"}' token)" 'top_val' 'nested key skipped'
assert_eq "$(oix_json_get '{"error":"bad \"token\": {a,b}\\c","code":"auth"}' error)" 'bad "token": {a,b}\c' 'escaped string'
assert_eq "$(oix_json_get '{"error":"bad \"token\": {a,b}\\c","code":"auth"}' code)" 'auth' 'second field after escaped braces'
multiline_json=$(printf '{\n  "ok": true,\n  "token": "multi_ok"\n}')
assert_eq "$(oix_json_get "$multiline_json" token)" 'multi_ok' 'multiline json'
if oix_json_get '{"ok":true}' missing >/dev/null 2>&1; then
    fail 'missing json key should return non-zero'
fi

# 3. Env persistence, export & GuardStartup LD_PRELOAD clearing
oix_save_env "$VALID_TOK" || fail 'oix_save_env failed'
[ -f "$CRASHDIR/configs/oix.env" ] || fail 'oix.env not created'
[ -d "$CRASHDIR/configs/oix" ] || fail 'persistent key dir not created'
grep -q "^OIX_TOKEN=$VALID_TOK$" "$CRASHDIR/configs/oix.env" || fail 'OIX_TOKEN missing in oix.env'
grep -q "^OIX_DEVICE_KEY_DIR=$CRASHDIR/configs/oix$" "$CRASHDIR/configs/oix.env" || fail 'OIX_DEVICE_KEY_DIR missing'
grep -q '^OIX_CLIENT=openclash$' "$CRASHDIR/configs/oix.env" || fail 'OIX_CLIENT missing'

(
    LD_PRELOAD=/evil.so
    LD_AUDIT=/audit.so
    DYLD_INSERT_LIBRARIES=/dyld.dylib
    export LD_PRELOAD LD_AUDIT DYLD_INSERT_LIBRARIES
    unset OIX_TOKEN OIX_DEVICE_KEY_DIR OIX_CLIENT
    oix_export_env
    assert_eq "$OIX_TOKEN" "$VALID_TOK" 'exported OIX_TOKEN'
    assert_eq "$OIX_DEVICE_KEY_DIR" "$CRASHDIR/configs/oix" 'exported OIX_DEVICE_KEY_DIR'
    assert_eq "$OIX_CLIENT" 'openclash' 'exported OIX_CLIENT'
    [ -z "${LD_PRELOAD:-}" ] || fail 'LD_PRELOAD must be unset'
    [ -z "${LD_AUDIT:-}" ] || fail 'LD_AUDIT must be unset'
    [ -z "${DYLD_INSERT_LIBRARIES:-}" ] || fail 'DYLD_INSERT_LIBRARIES must be unset'
)

# 4. Vanilla core rejection (must never call `oix` subcommand on vanilla core)
cat >"$TMPDIR/CrashCore" <<'EOF'
#!/bin/sh
if [ "$1" = "-v" ]; then
    echo "Mihomo Meta v1.19.0 linux amd64"
    exit 0
fi
if [ "$1" = "oix" ]; then
    echo "SHOULD_NOT_BE_CALLED" >"$SANDBOX/vanilla_oix_called"
    exit 0
fi
exit 0
EOF
chmod +x "$TMPDIR/CrashCore"
export SANDBOX
! oix_core_is_oix "$TMPDIR/CrashCore" || fail 'vanilla core must be rejected'
[ ! -e "$SANDBOX/vanilla_oix_called" ] || fail 'oix subcommand must never run on vanilla core'

# 5. Mock mihomo-oix binary (enforces GuardStartup, stdin JSON, env vars)
cat >"$SANDBOX/mock_oix_core" <<'EOF'
#!/bin/sh
if [ -n "${LD_PRELOAD:-}${LD_AUDIT:-}${DYLD_INSERT_LIBRARIES:-}" ]; then
    echo "OIX GuardStartup killed process" >&2
    exit 137
fi
case "$1" in
    -h)
        echo "Usage: -d dir -f file -t"
        exit 0
        ;;
    -v)
        echo "Mihomo Meta alpha-oix-143772f linux arm64"
        exit 0
        ;;
    -t)
        [ -n "${OIX_TOKEN:-}" ] || { echo "level=error msg=\"missing OIX_TOKEN\"" >&2; exit 1; }
        [ -n "${OIX_DEVICE_KEY_DIR:-}" ] || { echo "level=error msg=\"missing OIX_DEVICE_KEY_DIR\"" >&2; exit 1; }
        printf '%s|%s|%s\n' "$OIX_TOKEN" "$OIX_DEVICE_KEY_DIR" "${OIX_CLIENT:-}" >"$SANDBOX/test_yaml_env"
        exit 0
        ;;
    oix)
        sub=$2
        if [ "$sub" = "managed-config" ] && [ "$3" = "--check" ]; then
            exit 0
        fi
        body=$(cat)
        printf '%s\n' "$body" >"$SANDBOX/last_oix_${sub}.json"
        printf '%s|%s|%s\n' "${OIX_CLIENT:-}" "${OIX_DEVICE_KEY_DIR:-}" "${CLASH_HOME_DIR:-}" >"$SANDBOX/last_oix_${sub}.env"
        case "$sub" in
            account)
                tok=$(printf '%s' "$body" | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')
                printf '{"token":"%s"}\n' "$tok"
                ;;
            managed-config)
                out=$(printf '%s' "$body" | sed -n 's/.*"output":"\([^"]*\)".*/\1/p')
                cat >"$out" <<'YAML'
mixed-port: 7890
profile:
  store-selected: true
oix:
  managed: true
lgbm-auto-update: true
proxy-providers:
  oixCloud:
    type: http
    path: ./proxy_provider/oixCloud
proxy-groups:
  - name: Proxy
    type: select
    use:
      - oixCloud
rules:
  - MATCH,Proxy
YAML
                printf '{"ok":true}\n'
                ;;
            logout)
                printf '{"ok":true}\n'
                ;;
        esac
        exit 0
        ;;
esac
exit 1
EOF
chmod +x "$SANDBOX/mock_oix_core"
cp "$SANDBOX/mock_oix_core" "$TMPDIR/CrashCore"
oix_core_is_oix "$TMPDIR/CrashCore" || fail 'mock mihomo-oix should pass oix_core_is_oix'

# 6. Dual-source version check & mirror fallback
webget() {
    _dst=$1
    _url=$2
    printf '%s\n' "$_url" >>"$SANDBOX/webget.log"
    case "$_url" in
        https://dl.dler.io/mihomo-oix/version.txt*)
            [ "$FAIL_DLER" = "1" ] && return 1
            printf 'alpha-oix-143772f\n' >"$_dst"
            return 0
            ;;
        https://github.com/vernesong/mihomo-oix/releases/download/Pre-Alpha/version.txt)
            printf 'alpha-oix-9999999\n' >"$_dst"
            return 0
            ;;
        https://dl.dler.io/mihomo-oix/mihomo-linux-arm64-router-alpha-oix-143772f.gz*)
            gzip -c "$SANDBOX/mock_oix_core" >"$_dst"
            return 0
            ;;
    esac
    return 1
}

FAIL_DLER=0
assert_eq "$(oix_get_latest_version)" 'alpha-oix-143772f' 'version from dl.dler.io'
FAIL_DLER=1
assert_eq "$(oix_get_latest_version)" 'alpha-oix-9999999' 'fallback version from github'
FAIL_DLER=0

# core_check auto-detection of oix_core and oix_core_arch
. "$CRASHDIR/libs/core_tools.sh"
find_para=''
pidof() { return 1; }
gzip -c "$SANDBOX/mock_oix_core" >"$TMPDIR/dl_core.gz"
crashcore=meta
zip_type=gz
custcorelink='https://github.com/vernesong/mihomo-oix/releases/download/Pre-Alpha/mihomo-linux-arm64-router-alpha-oix-143772f.gz'
core_check "$TMPDIR/dl_core.gz" || fail 'core_check failed on mock oix core'
assert_eq "$oix_core" 'ON' 'oix_core auto-detected'
assert_eq "$oix_core_arch" 'arm64-router' 'oix_core_arch extracted'
assert_eq "$custcorelink" '' 'version-pinned custcorelink cleared'
assert_eq "$(oix_arch_name arm64)" 'arm64-router' 'oix_arch_name uses saved variant'

# 7. Token login + managed-config fetch via core_config.sh (including start_old=ON temp extract + local proxy)
oix_clear_env
rm -f "$CRASHDIR/configs/oix.env"
LD_AUDIT=/audit.so DYLD_INSERT_LIBRARIES=/dyld.dylib oix_token_login "  $VALID_TOK  " || fail "oix_token_login failed: $OIX_LAST_ERROR"
assert_eq "$oix_mode" 'ON' 'oix_mode enabled'
assert_eq "$Https" 'oixcloud://managed' 'Https set to oixcloud://managed'
assert_eq "$(cat "$SANDBOX/last_oix_account.env")" "openclash|$CRASHDIR/configs/oix|$BINDIR" 'account env'
grep -q "\"token\":\"$VALID_TOK\"" "$SANDBOX/last_oix_account.json" || fail 'token passed over stdin JSON'

# Simulate start_old=ON with $TMPDIR/CrashCore deleted and CrashCore running (proxy injection)
rm -f "$TMPDIR/CrashCore"
gzip -c "$SANDBOX/mock_oix_core" >"$BINDIR/CrashCore.gz"
start_old=ON
mix_port=7890
authentication=''
pidof() { return 0; }
set +e
. "$CRASHDIR/starts/core_config.sh"
logger() { :; }
webget() { fail "unexpected network call during local managed-config test: $2"; }
get_core_config
_rc=$?
set -e
[ "$_rc" = 0 ] || fail "get_core_config failed in oix managed mode (rc=$_rc)"
[ -s "$CRASHDIR/yamls/config.yaml" ] || fail 'managed config.yaml not written'
grep -q '"proxy":"http://127.0.0.1:7890"' "$SANDBOX/last_oix_managed-config.json" || fail 'running local proxy should be injected'
[ ! -e "$TMPDIR/CrashCore" ] || fail 'start_old=ON temp-extracted CrashCore should be cleaned up'

# 8. clash_modify.sh preserves oix/profile/lgbm keys and passes OIX_TOKEN to CrashCore -t
cp "$SANDBOX/mock_oix_core" "$TMPDIR/CrashCore"
dns_mod=redir_host
redir_mod=Redir
db_port=9999
dns_port=1053
redir_port=7892
tproxy_port=7893
routing_mark=7894
fakeip4=198.18.0.0/15
fakeip6=2001:2::/64
dns_resolver=223.5.5.5
dns_nameserver=223.5.5.5
dns_fallback=1.1.1.1
dns_proxy_server=223.5.5.5
hosts_opt=OFF
. "$CRASHDIR/starts/clash_modify.sh"
set +e
LD_AUDIT=/audit.so DYLD_INSERT_LIBRARIES=/dyld.dylib modify_yaml
_rc=$?
set -e
[ "$_rc" = 0 ] || fail "modify_yaml failed (rc=$_rc)"
grep -q '^proxy-providers:' "$TMPDIR/config.yaml" || fail 'proxy-providers missing'
grep -q 'oixCloud:' "$TMPDIR/config.yaml" || fail 'oixCloud provider missing'
grep -q '^profile:' "$TMPDIR/config.yaml" || fail 'profile block missing'
grep -q '^oix:' "$TMPDIR/config.yaml" || fail 'oix block missing'
grep -q '^lgbm-auto-update: true$' "$TMPDIR/config.yaml" || fail 'lgbm-auto-update missing'
assert_eq "$(cat "$SANDBOX/test_yaml_env")" "$VALID_TOK|$CRASHDIR/configs/oix|openclash" 'test_yaml OIX env'

# 9. start_legacy.sh isolates OIX_TOKEN to shellcrash process only
cat >"$SANDBOX/dump_env.sh" <<'EOF'
#!/bin/sh
printf '%s|%s|%s|%s\n' "${OIX_TOKEN:-}" "${OIX_DEVICE_KEY_DIR:-}" "${OIX_CLIENT:-}" "${LD_AUDIT:-}${DYLD_INSERT_LIBRARIES:-}" >"$1"
EOF
chmod +x "$SANDBOX/dump_env.sh"
. "$CRASHDIR/starts/start_legacy.sh"
ckcmd() {
    case "$1" in
        su|setsid|nohup) return 1 ;;
        *) command -v "$1" >/dev/null 2>&1 ;;
    esac
}
mkdir -p /tmp/ShellCrash
LD_AUDIT=/audit.so DYLD_INSERT_LIBRARIES=/dyld.dylib start_legacy "$SANDBOX/dump_env.sh $SANDBOX/env_sc" shellcrash
LD_AUDIT=/audit.so DYLD_INSERT_LIBRARIES=/dyld.dylib start_legacy "$SANDBOX/dump_env.sh $SANDBOX/env_bot" bot_tg
sleep 1
rm -f /tmp/ShellCrash/shellcrash.pid /tmp/ShellCrash/bot_tg.pid
assert_eq "$(cat "$SANDBOX/env_sc")" "$VALID_TOK|$CRASHDIR/configs/oix|openclash|" 'shellcrash legacy env'
assert_eq "$(cat "$SANDBOX/env_bot")" "|||" 'bot_tg must not receive OIX_TOKEN'

# 10. Logout clears credentials and resets managed Https
oix_logout || fail 'oix_logout failed'
[ ! -e "$CRASHDIR/configs/oix.env" ] || fail 'oix.env should be removed on logout'
[ -f "$SANDBOX/last_oix_logout.json" ] || fail 'logout subcommand should be sent'
assert_eq "${OIX_TOKEN:-}" '' 'OIX_TOKEN unset after logout'
assert_eq "${Https:-}" '' 'managed Https cleared after logout'

echo 'PASS: all oixCloud core loop tests passed'
