# 创建独占临时目录或同目录暂存文件（支持无 mktemp 固件）
_web_save_mktemp() (
    kind=$1
    base=$2
    prefix=$3
    [ -n "$base" ] && [ -n "$prefix" ] || return 1
    umask 077
    mkdir -p "$base" 2>/dev/null || return 1
    if command -v mktemp >/dev/null 2>&1; then
        if [ "$kind" = dir ]; then
            mktemp -d "$base/${prefix}.XXXXXX" 2>/dev/null && return 0
        else
            mktemp "$base/${prefix}.XXXXXX" 2>/dev/null && return 0
        fi
    fi
    i=0
    while [ "$i" -lt 64 ]; do
        cand="$base/${prefix}.$$.$i"
        if [ "$kind" = dir ]; then
            if mkdir "$cand" 2>/dev/null; then
                printf '%s\n' "$cand"
                return 0
            fi
        else
            if [ ! -e "$cand" ] && [ ! -L "$cand" ] && (
                set -C
                : >"$cand"
            ) 2>/dev/null; then
                printf '%s\n' "$cand"
                return 0
            fi
        fi
        i=$((i + 1))
    done
    return 1
)

_web_save_nonempty_json() {
    [ -s "$1" ] || return 1
    LC_ALL=C awk '
    {
        ln = length($0)
        for (p = 1; p <= ln; p += 256) {
            s = substr($0, p, 256)
            gsub(/[ \t\r\n]/, "", s)
            if (s != "") {
                buf = buf s
                if (length(buf) >= 3) {
                    ok = 1
                    exit 0
                }
            }
        }
    }
    END {
        if (!ok && (buf == "" || buf == "{}")) exit 1
    }
    ' "$1" 2>/dev/null
}

# 0: 内容一致；1: 内容不同或目标不存在；2: 比较出错（保留原配置）
_web_save_files_equal() {
    [ -f "$1" ] || return 2
    [ -f "$2" ] || return 1
    if command -v cmp >/dev/null 2>&1; then
        cmp -s "$1" "$2" 2>/dev/null
        return $?
    fi
    s1=$(wc -c <"$1" 2>/dev/null | tr -d ' \t\r\n') || return 2
    s2=$(wc -c <"$2" 2>/dev/null | tr -d ' \t\r\n') || return 2
    [ -n "$s1" ] && [ -n "$s2" ] || return 2
    [ "$s1" = "$s2" ] || return 1
    LC_ALL=C awk '
    BEGIN {
        f1 = ARGV[1]; f2 = ARGV[2]; ARGC = 1
        while (1) {
            r1 = (getline l1 < f1)
            r2 = (getline l2 < f2)
            if (r1 < 0 || r2 < 0) exit 2
            if (r1 != r2) exit 1
            if (r1 == 0) exit 0
            if (l1 != l2) exit 1
        }
    }
    ' "$1" "$2" 2>/dev/null
}

_web_save_file_mode() {
    LC_ALL=C ls -Lld "$1" 2>/dev/null | LC_ALL=C awk '
    NR == 1 && length($1) >= 10 {
        p = substr($1, 2, 9)
        out = ""
        for (i = 0; i < 3; i++) {
            v = 0
            if (substr(p, i * 3 + 1, 1) == "r") v += 4
            if (substr(p, i * 3 + 2, 1) == "w") v += 2
            c = substr(p, i * 3 + 3, 1)
            if (c == "x" || c == "s" || c == "t") v += 1
            out = out v
        }
        if (out ~ /^[0-7][0-7][0-7]$/) {
            print out
            ok = 1
        }
        exit 0
    }
    END { if (!ok) exit 1 }
    ' 2>/dev/null
}

# 解析 Mihomo/sing-box /proxies JSON，写非默认 Selector 到 $2 并在 stdout 输出理论写入字节数。
# 深度约定：depth 1=根对象，depth 2=proxies 映射，depth 3=单个代理对象，depth 4=all 数组或嵌套对象（如 extra）。
_web_save_extract_selectors() {
    LC_ALL=C awk -v out="$2" '
    function fail() {
        bad = 1
        exit 1
    }
    function utf8_cp(cp,    b1, b2, b3, b4) {
        if (cp < 128) return sprintf("%c", cp)
        if (cp < 2048) {
            b1 = 192 + int(cp / 64)
            b2 = 128 + (cp % 64)
            return sprintf("%c%c", b1, b2)
        }
        if (cp < 65536) {
            b1 = 224 + int(cp / 4096)
            b2 = 128 + (int(cp / 64) % 64)
            b3 = 128 + (cp % 64)
            return sprintf("%c%c%c", b1, b2, b3)
        }
        b1 = 240 + int(cp / 262144)
        b2 = 128 + (int(cp / 4096) % 64)
        b3 = 128 + (int(cp / 64) % 64)
        b4 = 128 + (cp % 64)
        return sprintf("%c%c%c%c", b1, b2, b3, b4)
    }
    function hex4(h,    i, ch, v) {
        if (length(h) != 4) fail()
        v = 0
        for (i = 1; i <= 4; i++) {
            ch = substr(h, i, 1)
            if (!(ch in HEX)) fail()
            v = v * 16 + HEX[ch]
        }
        return v
    }
    # strict_line=1：用于持久化组名，拒绝含 LF/CR/NUL（无法由单行 configs/web_save 无歧义表示）
    # strict_line=0：用于键名/类型/默认值语义比较，将 NUL 与 U+0001 映射为无冲突双字节哨兵
    function json_decode(s, strict_line,    res, rest, pos, c, cp, lo) {
        if (index(s, "\\") == 0) return s
        res = ""
        rest = s
        while ((pos = index(rest, "\\")) > 0) {
            if (pos > 1) res = res substr(rest, 1, pos - 1)
            c = substr(rest, pos + 1, 1)
            rest = substr(rest, pos + 2)
            if (c == "\"" || c == "\\" || c == "/") res = res c
            else if (c == "b") res = res "\b"
            else if (c == "f") res = res "\f"
            else if (c == "t") res = res "\t"
            else if (c == "n") {
                if (strict_line) fail()
                res = res "\n"
            } else if (c == "r") {
                if (strict_line) fail()
                res = res "\r"
            } else if (c == "u") {
                cp = hex4(substr(rest, 1, 4))
                rest = substr(rest, 5)
                if (cp >= 55296 && cp <= 56319) {
                    if (substr(rest, 1, 2) == "\\u" && length(rest) >= 6) {
                        lo = hex4(substr(rest, 3, 4))
                        if (lo >= 56320 && lo <= 57343) {
                            cp = 65536 + (cp - 55296) * 1024 + (lo - 56320)
                            rest = substr(rest, 7)
                        } else {
                            cp = 65533
                        }
                    } else {
                        cp = 65533
                    }
                } else if (cp >= 56320 && cp <= 57343) {
                    cp = 65533
                }
                if (cp == 0) {
                    if (strict_line) fail()
                    res = res "\001" "0"
                } else if (cp == 1 && !strict_line) {
                    res = res "\001" "1"
                } else if ((cp == 10 || cp == 13) && strict_line) {
                    fail()
                } else {
                    res = res utf8_cp(cp)
                }
            } else {
                fail()
            }
        }
        return res rest
    }
    function after_val() {
        expect = (depth == 0) ? "eof" : (stype[depth] == "{" ? "obj_next" : "arr_next")
    }
    function finish_token() {
        if (tok_mode == "str") {
            if (expect == "obj_key_or_end" || expect == "obj_key") {
                cur_key[depth] = tok_cap ? json_decode(tok_buf, 0) : ""
                expect = "colon"
            } else {
                if (entry_depth > 0 && depth == entry_depth) {
                    if (tok_key == "type") p_type = json_decode(tok_buf, 0)
                    else if (tok_key == "name") p_name = tok_buf
                    else if (tok_key == "now") p_now = tok_buf
                } else if (all_depth > 0 && depth == all_depth) {
                    if (all_idx == 0) {
                        p_def = tok_buf
                        have_def = 1
                    }
                    all_idx++
                }
                after_val()
            }
        } else if (tok_mode == "lit") {
            if (tok_buf != "true" && tok_buf != "false" && tok_buf != "null") fail()
            if (all_depth > 0 && depth == all_depth) all_idx++
            after_val()
        } else if (tok_mode == "num") {
            if (tok_buf !~ /^-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?$/) fail()
            if (all_depth > 0 && depth == all_depth) all_idx++
            after_val()
        }
        tok_mode = ""
        tok_buf = ""
    }
    function close_container(kind,    group, rec) {
        if (kind == "}") {
            if (depth == entry_depth) {
                if (p_type == "") fail()
                if (p_type == "Selector") {
                    if (p_name == "" || p_now == "" || !have_def) fail()
                    if (("@" json_decode(p_def, 0)) != ("@" json_decode(p_now, 0))) {
                        group = json_decode(p_name, 1)
                        if (group == "") fail()
                        rec = group "," p_now
                        print rec > out
                        bytes += length(rec) + 1
                    }
                }
                entry_depth = 0
            } else if (depth == proxies_depth) {
                proxies_depth = 0
            }
        } else if (depth == all_depth) {
            all_depth = 0
        }
        depth--
        after_val()
    }
    function feed_chunk(seg,    m, j, c, q, b, piece, part) {
        m = length(seg)
        j = 1
        while (j <= m) {
            if (tok_mode == "str") {
                if (u_left > 0) {
                    c = substr(seg, j, 1)
                    if (index("0123456789abcdefABCDEF", c) == 0) fail()
                    if (tok_cap) {
                        if (length(tok_buf) >= 4096) fail()
                        tok_buf = tok_buf c
                    }
                    u_left--
                    j++
                    continue
                }
                if (in_esc) {
                    c = substr(seg, j, 1)
                    if (index("\"\\/bfnrtu", c) == 0) fail()
                    if (tok_cap) {
                        if (length(tok_buf) + 2 > 4096) fail()
                        tok_buf = tok_buf "\\" c
                    }
                    in_esc = 0
                    if (c == "u") u_left = 4
                    j++
                    continue
                }
                piece = substr(seg, j)
                q = index(piece, "\"")
                b = index(piece, "\\")
                if (q == 0 && b == 0) {
                    if (piece ~ /[\001-\037]/) fail()
                    if (tok_cap) {
                        if (length(tok_buf) + length(piece) > 4096) fail()
                        tok_buf = tok_buf piece
                    }
                    return
                }
                if (q > 0 && (b == 0 || q < b)) {
                    part = (q > 1) ? substr(piece, 1, q - 1) : ""
                    if (part ~ /[\001-\037]/) fail()
                    if (tok_cap && part != "") {
                        if (length(tok_buf) + length(part) > 4096) fail()
                        tok_buf = tok_buf part
                    }
                    finish_token()
                    j += q
                    continue
                }
                part = (b > 1) ? substr(piece, 1, b - 1) : ""
                if (part ~ /[\001-\037]/) fail()
                if (tok_cap && part != "") {
                    if (length(tok_buf) + length(part) > 4096) fail()
                    tok_buf = tok_buf part
                }
                in_esc = 1
                j += b
                continue
            }

            c = substr(seg, j, 1)
            if (tok_mode == "lit" || tok_mode == "num") {
                if (c == " " || c == "\t" || c == "\r" || c == "\n" || c == "," || c == "}" || c == "]") {
                    finish_token()
                } else {
                    if (length(tok_buf) > 128) fail()
                    tok_buf = tok_buf c
                    j++
                    continue
                }
            }
            if (c == " " || c == "\t" || c == "\r" || c == "\n") {
                j++
                continue
            }
            if (expect == "eof") fail()

            if ((expect == "obj_key_or_end" || expect == "obj_next") && c == "}") {
                close_container("}")
                j++
                continue
            }
            if ((expect == "arr_val_or_end" || expect == "arr_next") && c == "]") {
                close_container("]")
                j++
                continue
            }
            if (expect == "obj_key_or_end" || expect == "obj_key") {
                if (c != "\"") fail()
                tok_mode = "str"; tok_buf = ""; in_esc = 0; u_left = 0
                tok_cap = (depth == 1 || (entry_depth > 0 && depth == entry_depth))
                j++
                continue
            }
            if (expect == "colon") {
                if (c != ":") fail()
                expect = "val"; j++; continue
            }
            if (expect == "obj_next") {
                if (c != ",") fail()
                expect = "obj_key"; j++; continue
            }
            if (expect == "arr_next") {
                if (c != ",") fail()
                expect = "val"; j++; continue
            }

            # proxies 必须是对象且不可重复，proxies 直接成员也必须是对象
            if (depth == 1 && cur_key[1] == "proxies" && (c != "{" || saw_proxies)) fail()
            if (proxies_depth > 0 && depth == proxies_depth && c != "{") fail()

            if (c == "{") {
                if (all_depth > 0 && depth == all_depth) all_idx++
                if (depth == 1 && cur_key[1] == "proxies") {
                    saw_proxies = 1; proxies_depth = 2
                } else if (proxies_depth > 0 && depth == proxies_depth) {
                    entry_depth = depth + 1
                    p_type = ""; p_name = ""; p_now = ""; p_def = ""; have_def = 0
                }
                depth++; stype[depth] = "{"; cur_key[depth] = ""; expect = "obj_key_or_end"
                j++; continue
            }
            if (c == "[") {
                if (all_depth > 0 && depth == all_depth) all_idx++
                if (entry_depth > 0 && depth == entry_depth && cur_key[depth] == "all") {
                    all_depth = depth + 1; all_idx = 0
                }
                depth++; stype[depth] = "["; cur_key[depth] = ""; expect = "arr_val_or_end"
                j++; continue
            }
            if (c == "\"") {
                tok_mode = "str"; tok_buf = ""; tok_cap = 0; tok_key = ""; in_esc = 0; u_left = 0
                if (entry_depth > 0 && depth == entry_depth) {
                    tok_key = cur_key[depth]
                    if (tok_key == "type" || tok_key == "name" || tok_key == "now") tok_cap = 1
                } else if (all_depth > 0 && depth == all_depth && all_idx == 0) {
                    tok_cap = 1
                }
                j++; continue
            }
            if (c == "t" || c == "f" || c == "n") {
                tok_mode = "lit"; tok_buf = c; j++; continue
            }
            if (c == "-" || (c >= "0" && c <= "9")) {
                tok_mode = "num"; tok_buf = c; j++; continue
            }
            fail()
        }
    }
    BEGIN {
        depth = 0; expect = "val"; saw_proxies = 0; proxies_depth = 0
        entry_depth = 0; all_depth = 0; tok_mode = ""; tok_buf = ""
        in_esc = 0; u_left = 0; bad = 0; bytes = 0
        split("0 1 2 3 4 5 6 7 8 9 a b c d e f", _hd, " ")
        for (_i = 1; _i <= 16; _i++) HEX[_hd[_i]] = _i - 1
        split("A B C D E F", _hu, " ")
        for (_i = 1; _i <= 6; _i++) HEX[_hu[_i]] = _i + 9
    }
    {
        ln = length($0)
        for (p1 = 1; p1 <= ln; p1 += 16384) {
            big = substr($0, p1, 16384)
            bln = length(big)
            for (p2 = 1; p2 <= bln; p2 += 256) {
                feed_chunk(substr(big, p2, 256))
            }
        }
        if (tok_mode == "str") fail()
        if (tok_mode == "lit" || tok_mode == "num") finish_token()
    }
    END {
        if (bad) exit 1
        if (tok_mode == "lit" || tok_mode == "num") finish_token()
        if (tok_mode != "" || depth != 0 || expect != "eof" || !saw_proxies) exit 1
        if (bytes > 0 && close(out) != 0) exit 1
        printf "%.0f\n", bytes + 0
    }
    ' "$1" 2>/dev/null
}

get_save_file() ( #将面板响应写入文件并校验传输结果，避免大响应触发 shell 参数上限
    url=$1
    output=$2
    [ -n "$url" ] && [ -n "$output" ] || return 1
    existed=
    if [ -e "$output" ] || [ -L "$output" ]; then
        existed=1
    fi
    unset http_proxy https_proxy all_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY
    no_proxy='*'
    NO_PROXY='*'
    export no_proxy NO_PROXY

    if curl --version >/dev/null 2>&1; then
        exit_code=0
        http_code=$(curl -sS --noproxy '*' --connect-timeout 3 --max-time 10 \
            -H "Authorization: Bearer ${secret}" \
            -H "Content-Type:application/json" \
            -w '%{http_code}' -o "$output" "$url" 2>/dev/null) || exit_code=$?
        if [ "$exit_code" -ne 0 ] || [ "$http_code" != "200" ]; then
            [ -n "$existed" ] || rm -f "$output"
            return 1
        fi
    elif command -v wget >/dev/null 2>&1; then
        wget_help=$(wget --help 2>&1 || :)
        printf '%s\n' "$wget_help" | grep -Fq -e '--method' || return 1
        set -- -q \
            --header="Authorization: Bearer ${secret}" \
            --header="Content-Type:application/json" \
            -O "$output"
        if printf '%s\n' "$wget_help" | grep -Fq -e '--proxy=' ||
            printf '%s\n' "$wget_help" | grep -Fq -e '--no-proxy'; then
            set -- "$@" --proxy=off
        fi
        if printf '%s\n' "$wget_help" | grep -Fq -e '--timeout'; then
            set -- "$@" --timeout=10
        fi
        if printf '%s\n' "$wget_help" | grep -Fq -e '--tries'; then
            set -- "$@" --tries=1
        fi
        if printf '%s\n' "$wget_help" | grep -Fq -e '--max-redirect'; then
            set -- "$@" --max-redirect=0
        fi
        wget "$@" "$url" 2>/dev/null || {
            [ -n "$existed" ] || rm -f "$output"
            return 1
        }
    else
        return 1
    fi

    if ! _web_save_nonempty_json "$output"; then
        [ -n "$existed" ] || rm -f "$output"
        return 1
    fi
    return 0
)

get_save() ( #获取面板信息并内部处理所有异常
    umask 077
    work_dir=$(_web_save_mktemp dir "${TMPDIR:-/tmp}" web_save) || return 1
    trap 'rm -rf "$work_dir"' 0
    trap 'exit 1' 1 2 3 15 #仅终止当前隔离子 shell，触发 trap 0 清理
    response_file="$work_dir/response"
    get_save_file "$1" "$response_file" || return 1
    cat "$response_file" 2>/dev/null || return 1
)

web_save() ( #最小化保存面板节点选择
    umask 077
    [ -n "$CRASHDIR" ] && [ -n "$db_port" ] || return 1
    target="$CRASHDIR/configs/web_save"
    [ ! -d "$target" ] || return 1

    work_dir=$(_web_save_mktemp dir "${TMPDIR:-/tmp}" web_save) || return 1
    stage_file=
    trap 'rm -rf "$work_dir"; [ -z "$stage_file" ] || rm -f "$stage_file"' 0
    trap 'exit 1' 1 2 3 15 #仅终止当前隔离子 shell，触发 trap 0 清理

    response_file="$work_dir/response"
    save_file="$work_dir/web_save"

    get_save_file "http://127.0.0.1:${db_port}/proxies" "$response_file" || return 1
    { : >"$save_file"; } 2>/dev/null || return 1
    expected=$(_web_save_extract_selectors "$response_file" "$save_file") || return 1
    case "$expected" in
        '' | *[!0-9]*) return 1 ;;
    esac
    actual=$(wc -c <"$save_file" 2>/dev/null | tr -d ' \t\r\n') || return 1
    [ "$expected" = "$actual" ] || return 1

    eq_rc=0
    _web_save_files_equal "$save_file" "$target" || eq_rc=$?
    [ "$eq_rc" -eq 0 ] && return 0
    [ "$eq_rc" -eq 1 ] || return 1

    if [ -f "$target" ]; then
        target_mode=$(_web_save_file_mode "$target") || return 1
    else
        target_mode=644
    fi
    stage_file=$(_web_save_mktemp file "$CRASHDIR/configs" .web_save) || return 1
    { cat "$save_file" >"$stage_file"; } 2>/dev/null || return 1
    staged_bytes=$(wc -c <"$stage_file" 2>/dev/null | tr -d ' \t\r\n') || return 1
    [ "$expected" = "$staged_bytes" ] || return 1
    chmod "$target_mode" "$stage_file" 2>/dev/null || return 1
    mv -f "$stage_file" "$target" 2>/dev/null || return 1
    stage_file=
    return 0
)
