#!/bin/sh
# oixCloud managed core, token login and subscription helpers (POSIX sh)

OIX_MANAGED_URL='oixcloud://managed'
OIX_DLER_BASE='https://dl.dler.io/mihomo-oix'
OIX_GH_BASE='https://github.com/vernesong/mihomo-oix/releases/download/Pre-Alpha'
OIX_DEFAULT_CLIENT='openclash'

oix_env_file() {
    printf '%s/configs/oix.env\n' "$CRASHDIR"
}

oix_default_key_dir() {
    printf '%s/configs/oix\n' "$CRASHDIR"
}

oix_valid_token() {
    _oix_tok=$1
    case "$_oix_tok" in
        '' | *[!0-9a-f]*) return 1 ;;
    esac
    _oix_len=${#_oix_tok}
    [ "$_oix_len" -ge 32 ] && [ "$_oix_len" -le 128 ]
}

oix_mask_token() {
    _oix_tok=$1
    _oix_len=${#_oix_tok}
    if [ "$_oix_len" -le 12 ]; then
        printf '%s\n' '****'
    else
        _oix_head=$(printf '%s' "$_oix_tok" | cut -c 1-6)
        _oix_tail=$(printf '%s' "$_oix_tok" | cut -c "$((_oix_len - 3))"-"$_oix_len")
        printf '%s...%s\n' "$_oix_head" "$_oix_tail"
    fi
}

oix_load_env() {
    _oix_env=$(oix_env_file)
    if [ -f "$_oix_env" ]; then
        . "$_oix_env" 2>/dev/null
    fi
    [ -z "$OIX_DEVICE_KEY_DIR" ] && OIX_DEVICE_KEY_DIR=$(oix_default_key_dir)
    [ -z "$OIX_CLIENT" ] && OIX_CLIENT=$OIX_DEFAULT_CLIENT
    return 0
}

oix_has_token() {
    oix_load_env
    oix_valid_token "$OIX_TOKEN"
}

oix_is_managed() {
    if [ "$Https" = "$OIX_MANAGED_URL" ]; then
        return 0
    fi
    if [ "$oix_mode" = "ON" ] && [ -z "$Url" ] && [ -z "$Https" ]; then
        return 0
    fi
    return 1
}

oix_export_env() {
    unset LD_PRELOAD LD_AUDIT DYLD_INSERT_LIBRARIES
    oix_load_env
    if oix_valid_token "$OIX_TOKEN"; then
        [ -d "$OIX_DEVICE_KEY_DIR" ] || {
            mkdir -p "$OIX_DEVICE_KEY_DIR" 2>/dev/null
            chmod 700 "$OIX_DEVICE_KEY_DIR" 2>/dev/null
        }
        export OIX_TOKEN OIX_DEVICE_KEY_DIR OIX_CLIENT
    fi
    return 0
}

oix_save_env() {
    _oix_tok=$1
    oix_valid_token "$_oix_tok" || return 1
    _oix_env=$(oix_env_file)
    _oix_key_dir=${OIX_DEVICE_KEY_DIR:-$(oix_default_key_dir)}
    _oix_client=${OIX_CLIENT:-$OIX_DEFAULT_CLIENT}
    mkdir -p "$CRASHDIR/configs" "$_oix_key_dir" 2>/dev/null || return 1
    chmod 700 "$_oix_key_dir" 2>/dev/null
    _oix_tmp="${_oix_env}.tmp.$$"
    (
        umask 077
        printf 'OIX_TOKEN=%s\nOIX_DEVICE_KEY_DIR=%s\nOIX_CLIENT=%s\n' \
            "$_oix_tok" "$_oix_key_dir" "$_oix_client" >"$_oix_tmp"
    ) || {
        rm -f "$_oix_tmp"
        return 1
    }
    chmod 600 "$_oix_tmp" 2>/dev/null
    mv -f "$_oix_tmp" "$_oix_env" || {
        rm -f "$_oix_tmp"
        return 1
    }
    OIX_TOKEN=$_oix_tok
    OIX_DEVICE_KEY_DIR=$_oix_key_dir
    OIX_CLIENT=$_oix_client
    return 0
}

oix_clear_env() {
    _oix_env=$(oix_env_file)
    rm -f "$_oix_env" "${_oix_env}".tmp.* 2>/dev/null
    [ -n "$BINDIR" ] && rm -f "$BINDIR/.oix_dns" 2>/dev/null
    [ -n "$CRASHDIR" ] && rm -f "$CRASHDIR/.oix_dns" 2>/dev/null
    unset OIX_TOKEN OIX_DEVICE_KEY_DIR OIX_CLIENT oix_mode
    if command -v setconfig >/dev/null 2>&1; then
        setconfig oix_mode
        if [ "$Https" = "$OIX_MANAGED_URL" ]; then
            Https=''
            setconfig Https
        fi
    fi
    return 0
}

oix_json_escape() {
    printf '%s\n' "$1" | awk '
        BEGIN { ORS = "" }
        {
            gsub(/\r/, "")
            gsub(/\\/, "\\\\")
            gsub(/"/, "\\\"")
            print
        }
    '
}

# Extract a top-level string field from a JSON object without jq/lua/ruby.
oix_json_get() {
    _oix_json=$1
    _oix_key=$2
    printf '%s\n' "$_oix_json" | awk -v target="$_oix_key" '
        function read_str(s, pos, n,    out, ch, nxt) {
            pos++
            out = ""
            while (pos <= n) {
                ch = substr(s, pos, 1)
                if (ch == "\\") {
                    pos++
                    if (pos > n) break
                    nxt = substr(s, pos, 1)
                    if (nxt == "\"" || nxt == "\\" || nxt == "/") out = out nxt
                    else if (nxt == "n" || nxt == "t") out = out " "
                    else if (nxt == "r") out = out ""
                    else out = out nxt
                    pos++
                } else if (ch == "\"") {
                    str_end = pos
                    return out
                } else {
                    out = out ch
                    pos++
                }
            }
            str_end = n + 1
            return ""
        }
        { s = s $0 }
        END {
            n = length(s)
            pos = 1
            depth = 0
            expect_key = 0
            expect_colon = 0
            expect_val = 0
            cur_key = ""
            while (pos <= n) {
                ch = substr(s, pos, 1)
                if (ch == " " || ch == "\t" || ch == "\r" || ch == "\n") {
                    pos++
                } else if (ch == "{") {
                    depth++
                    if (depth == 1) {
                        expect_key = 1
                        expect_colon = 0
                        expect_val = 0
                        cur_key = ""
                    } else if (depth == 2 && expect_val) {
                        expect_val = 0
                        cur_key = ""
                    }
                    pos++
                } else if (ch == "}") {
                    depth--
                    pos++
                } else if (ch == "[") {
                    depth++
                    if (depth == 2 && expect_val) {
                        expect_val = 0
                        cur_key = ""
                    }
                    pos++
                } else if (ch == "]") {
                    depth--
                    pos++
                } else if (ch == "\"") {
                    val = read_str(s, pos, n)
                    pos = str_end + 1
                    if (depth == 1) {
                        if (expect_key) {
                            cur_key = val
                            expect_key = 0
                            expect_colon = 1
                        } else if (expect_val) {
                            if (cur_key == target) {
                                printf "%s", val
                                exit 0
                            }
                            expect_val = 0
                            cur_key = ""
                        }
                    }
                } else if (ch == ":") {
                    if (depth == 1 && expect_colon) {
                        expect_colon = 0
                        expect_val = 1
                    }
                    pos++
                } else if (ch == ",") {
                    if (depth == 1) {
                        expect_key = 1
                        expect_colon = 0
                        expect_val = 0
                        cur_key = ""
                    }
                    pos++
                } else {
                    if (depth == 1 && expect_val) {
                        expect_val = 0
                        cur_key = ""
                    }
                    pos++
                }
            }
            exit 1
        }
    '
}

oix_valid_version() {
    case "$1" in
        '' | *[!A-Za-z0-9._-]*) return 1 ;;
        *oix*) return 0 ;;
        *) return 1 ;;
    esac
}

oix_arch_name() {
    if [ -n "$oix_core_arch" ]; then
        printf '%s\n' "$oix_core_arch"
        return 0
    fi
    _oix_cpu=${1:-$cpucore}
    case "$_oix_cpu" in
        amd64) printf '%s\n' 'amd64-v1' ;;
        *) printf '%s\n' "$_oix_cpu" ;;
    esac
}

oix_extract_arch_from_url() {
    printf '%s\n' "$1" | sed -n 's#^.*/mihomo-linux-\([A-Za-z0-9._-]*\)-alpha-oix-[^/]*\.gz.*#\1#p'
}

oix_get_latest_version() {
    command -v ckcmd >/dev/null 2>&1 || . "$CRASHDIR/libs/check_cmd.sh"
    command -v webget >/dev/null 2>&1 || . "$CRASHDIR/libs/web_get.sh"
    _oix_ver_tmp="${TMPDIR:-/tmp}/.oix_ver.$$"
    _oix_ver=''
    for _oix_url in \
        "${OIX_DLER_BASE}/version.txt?tag=Pre-Alpha" \
        "${OIX_GH_BASE}/version.txt"; do
        rm -f "$_oix_ver_tmp"
        if webget "$_oix_ver_tmp" "$_oix_url" echooff 2>/dev/null; then
            _oix_cand=$(head -n 1 "$_oix_ver_tmp" 2>/dev/null | tr -d ' \t\r\n')
            if oix_valid_version "$_oix_cand"; then
                _oix_ver=$_oix_cand
                break
            fi
        fi
    done
    rm -f "$_oix_ver_tmp"
    [ -n "$_oix_ver" ] || return 1
    printf '%s\n' "$_oix_ver"
    return 0
}

oix_download_core_archive() {
    _oix_dest=$1
    _oix_arch_in=$2
    command -v ckcmd >/dev/null 2>&1 || . "$CRASHDIR/libs/check_cmd.sh"
    command -v webget >/dev/null 2>&1 || . "$CRASHDIR/libs/web_get.sh"
    if [ -z "$cpucore" ] && [ -z "$_oix_arch_in" ] && [ -z "$oix_core_arch" ]; then
        . "$CRASHDIR/libs/check_cpucore.sh" && check_cpucore
    fi
    _oix_arch=${_oix_arch_in:-$(oix_arch_name "$cpucore")}
    [ -n "$_oix_arch" ] || return 1
    _oix_ver=$(oix_get_latest_version) || return 1
    OIX_DOWNLOADED_VER=$_oix_ver
    OIX_DOWNLOADED_ARCH=$_oix_arch
    for _oix_url in \
        "${OIX_DLER_BASE}/mihomo-linux-${_oix_arch}-${_oix_ver}.gz?tag=Pre-Alpha" \
        "${OIX_GH_BASE}/mihomo-linux-${_oix_arch}-${_oix_ver}.gz"; do
        rm -f "$_oix_dest"
        if webget "$_oix_dest" "$_oix_url" echoon; then
            if [ -s "$_oix_dest" ]; then
                if ! command -v gzip >/dev/null 2>&1 || gzip -t "$_oix_dest" >/dev/null 2>&1; then
                    return 0
                fi
            fi
        fi
    done
    rm -f "$_oix_dest"
    return 1
}

oix_install_core() {
    _oix_arch_override=$1
    . "$CRASHDIR/libs/core_tools.sh"
    _oix_archive="${TMPDIR:-/tmp}/Coretmp.gz"
    oix_download_core_archive "$_oix_archive" "$_oix_arch_override" || return 1
    crashcore=meta
    zip_type=gz
    custcorelink=''
    core_check "$_oix_archive"
    _oix_rc=$?
    if [ "$_oix_rc" = 0 ]; then
        oix_core=ON
        oix_core_arch=$OIX_DOWNLOADED_ARCH
        if command -v setconfig >/dev/null 2>&1; then
            setconfig oix_core ON
            setconfig oix_core_arch "$oix_core_arch"
            setconfig zip_type gz
        fi
    fi
    return "$_oix_rc"
}

oix_core_is_oix() {
    _oix_bin=${1:-$TMPDIR/CrashCore}
    [ -x "$_oix_bin" ] || return 1
    # Must verify -v contains oix before running subcommand: vanilla mihomo treats unknown args as config path.
    (
        unset LD_PRELOAD LD_AUDIT DYLD_INSERT_LIBRARIES
        "$_oix_bin" -v 2>/dev/null
    ) | grep -q 'oix' || return 1
    (
        unset LD_PRELOAD LD_AUDIT DYLD_INSERT_LIBRARIES
        "$_oix_bin" oix managed-config --check >/dev/null 2>&1
    )
}

oix_ensure_core() {
    [ -n "$TMPDIR" ] || TMPDIR=/tmp/ShellCrash
    mkdir -p "$TMPDIR" 2>/dev/null
    if oix_core_is_oix "$TMPDIR/CrashCore"; then
        return 0
    fi
    command -v core_find >/dev/null 2>&1 || . "$CRASHDIR/libs/core_tools.sh"
    core_find
    if oix_core_is_oix "$TMPDIR/CrashCore"; then
        return 0
    fi
    oix_install_core || return 1
    oix_core_is_oix "$TMPDIR/CrashCore"
}

oix_cleanup_temp_core() {
    if [ "$start_old" = "ON" ] && pidof CrashCore >/dev/null 2>&1 && [ ! -L "$TMPDIR/CrashCore" ]; then
        rm -f "$TMPDIR/CrashCore"
    fi
}

oix_cli() {
    _oix_cmd=$1
    _oix_payload=${2:-'{}'}
    [ -n "$TMPDIR" ] || TMPDIR=/tmp/ShellCrash
    mkdir -p "$TMPDIR" 2>/dev/null
    oix_load_env

    _oix_temp_extracted=0
    if [ ! -x "$TMPDIR/CrashCore" ]; then
        command -v core_find >/dev/null 2>&1 || . "$CRASHDIR/libs/core_tools.sh"
        core_find
        [ -x "$TMPDIR/CrashCore" ] && _oix_temp_extracted=1
    fi

    if ! oix_core_is_oix "$TMPDIR/CrashCore"; then
        [ "$_oix_temp_extracted" = 1 ] && oix_cleanup_temp_core
        return 2
    fi

    # Pass running local proxy as fallback route when core is already active.
    if pidof CrashCore >/dev/null 2>&1; then
        case "$_oix_payload" in
            *'"proxy"'*) ;;
            *)
                _oix_port=${mix_port:-7890}
                _oix_auth=''
                [ -n "$authentication" ] && _oix_auth="${authentication}@"
                _oix_proxy=$(oix_json_escape "http://${_oix_auth}127.0.0.1:${_oix_port}")
                if [ "$_oix_payload" = '{}' ]; then
                    _oix_payload="{\"proxy\":\"${_oix_proxy}\"}"
                else
                    _oix_payload="${_oix_payload%\}},\"proxy\":\"${_oix_proxy}\"}"
                fi
                ;;
        esac
    fi

    mkdir -p "$OIX_DEVICE_KEY_DIR" 2>/dev/null
    chmod 700 "$OIX_DEVICE_KEY_DIR" 2>/dev/null

    _oix_req="$TMPDIR/.oix_cli.$$"
    (
        umask 077
        printf '%s' "$_oix_payload" >"$_oix_req"
    ) || {
        rm -f "$_oix_req"
        [ "$_oix_temp_extracted" = 1 ] && oix_cleanup_temp_core
        return 1
    }

    _oix_out=$(
        unset LD_PRELOAD LD_AUDIT DYLD_INSERT_LIBRARIES
        OIX_CLIENT="$OIX_CLIENT" \
        OIX_DEVICE_KEY_DIR="$OIX_DEVICE_KEY_DIR" \
        CLASH_HOME_DIR="${BINDIR:-$CRASHDIR}" \
        "$TMPDIR/CrashCore" oix "$_oix_cmd" <"$_oix_req" 2>/dev/null
    )
    rm -f "$_oix_req"

    [ "$_oix_temp_extracted" = 1 ] && oix_cleanup_temp_core

    [ -n "$_oix_out" ] || return 1
    _oix_code=$(oix_json_get "$_oix_out" code 2>/dev/null || true)
    [ "$_oix_code" = "usage" ] && return 2
    printf '%s\n' "$_oix_out"
    return 0
}

oix_token_login() {
    OIX_LAST_ERROR=''
    OIX_LAST_CODE=''
    _oix_raw=$(printf '%s' "$1" | tr -d ' \t\r\n')
    if ! oix_valid_token "$_oix_raw"; then
        OIX_LAST_ERROR='invalid token format (expected 32-128 lowercase hex chars)'
        OIX_LAST_CODE='invalid_token'
        return 1
    fi
    _oix_had_core=0
    [ -x "${TMPDIR:-/tmp/ShellCrash}/CrashCore" ] && _oix_had_core=1
    if ! oix_ensure_core; then
        [ "$_oix_had_core" = 0 ] && oix_cleanup_temp_core
        OIX_LAST_ERROR='mihomo-oix core is missing or too old'
        OIX_LAST_CODE='core_missing'
        return 2
    fi
    _oix_reply=$(oix_cli account "{\"token\":\"${_oix_raw}\",\"token_login\":true}")
    _oix_rc=$?
    [ "$_oix_had_core" = 0 ] && oix_cleanup_temp_core
    if [ "$_oix_rc" = 2 ]; then
        OIX_LAST_ERROR='mihomo-oix core does not support oix account command'
        OIX_LAST_CODE='core_missing'
        return 2
    elif [ "$_oix_rc" != 0 ] || [ -z "$_oix_reply" ]; then
        OIX_LAST_ERROR='failed to contact oixCloud via core'
        OIX_LAST_CODE='network'
        return 1
    fi
    _oix_err=$(oix_json_get "$_oix_reply" error 2>/dev/null || true)
    _oix_code=$(oix_json_get "$_oix_reply" code 2>/dev/null || true)
    _oix_verified=$(oix_json_get "$_oix_reply" token 2>/dev/null || true)
    if [ -n "$_oix_err" ] || ! oix_valid_token "$_oix_verified"; then
        OIX_LAST_ERROR=${_oix_err:-'token verification failed'}
        OIX_LAST_CODE=${_oix_code:-'auth'}
        return 1
    fi
    oix_save_env "$_oix_verified" || {
        OIX_LAST_ERROR='failed to save oix.env'
        OIX_LAST_CODE='storage'
        return 1
    }
    oix_mode=ON
    oix_core=ON
    crashcore=meta
    Https=$OIX_MANAGED_URL
    Url=''
    if command -v setconfig >/dev/null 2>&1; then
        setconfig oix_mode ON
        setconfig oix_core ON
        setconfig crashcore meta
        setconfig Https "'$OIX_MANAGED_URL'"
        setconfig Url
    fi
    return 0
}

oix_fetch_config() {
    OIX_LAST_ERROR=''
    OIX_LAST_CODE=''
    _oix_out_file=$1
    [ -n "$_oix_out_file" ] || return 1
    oix_load_env
    if ! oix_valid_token "$OIX_TOKEN"; then
        OIX_LAST_ERROR='oixCloud token is not configured or invalid'
        OIX_LAST_CODE='auth'
        return 1
    fi
    _oix_had_core=0
    [ -x "${TMPDIR:-/tmp/ShellCrash}/CrashCore" ] && _oix_had_core=1
    if ! oix_ensure_core; then
        [ "$_oix_had_core" = 0 ] && oix_cleanup_temp_core
        OIX_LAST_ERROR='mihomo-oix core is missing or failed to download'
        OIX_LAST_CODE='core_missing'
        return 2
    fi
    _oix_esc_out=$(oix_json_escape "$_oix_out_file")
    _oix_reply=$(oix_cli managed-config "{\"token\":\"${OIX_TOKEN}\",\"output\":\"${_oix_esc_out}\"}")
    _oix_rc=$?
    [ "$_oix_had_core" = 0 ] && oix_cleanup_temp_core
    if [ "$_oix_rc" = 2 ]; then
        OIX_LAST_ERROR='mihomo-oix core does not support managed-config'
        OIX_LAST_CODE='core_missing'
        return 2
    elif [ "$_oix_rc" != 0 ] || [ -z "$_oix_reply" ]; then
        OIX_LAST_ERROR='managed-config download returned empty response'
        OIX_LAST_CODE='network'
        return 1
    fi
    _oix_err=$(oix_json_get "$_oix_reply" error 2>/dev/null || true)
    _oix_code=$(oix_json_get "$_oix_reply" code 2>/dev/null || true)
    if [ -n "$_oix_err" ]; then
        OIX_LAST_ERROR=$_oix_err
        OIX_LAST_CODE=$_oix_code
        rm -f "$_oix_out_file"
        return 1
    fi
    if [ ! -s "$_oix_out_file" ]; then
        OIX_LAST_ERROR='managed-config output file is empty'
        OIX_LAST_CODE='invalid_config'
        rm -f "$_oix_out_file"
        return 1
    fi
    return 0
}

oix_logout() {
    oix_load_env
    if oix_valid_token "$OIX_TOKEN"; then
        oix_cli logout "{\"token\":\"${OIX_TOKEN}\"}" >/dev/null 2>&1 || true
    fi
    oix_clear_env
    return 0
}
