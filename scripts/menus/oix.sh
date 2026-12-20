#!/bin/sh
# Copyright (C) Juewuy

[ -n "$__IS_MODULE_OIX_LOADED" ] && return
__IS_MODULE_OIX_LOADED=1

. "$CRASHDIR"/libs/check_dir_avail.sh
. "$CRASHDIR"/libs/oix_tools.sh
load_lang oix

oix_menu() {
    while true; do
        oix_load_env
        if oix_valid_token "$OIX_TOKEN"; then
            _oix_status="\033[32m${OIX_STATUS_LOGGED_IN}\033[0m ($(oix_mask_token "$OIX_TOKEN"))"
            _oix_logged=1
        else
            _oix_status="\033[33m${OIX_STATUS_NOT_LOGGED_IN}\033[0m"
            _oix_logged=0
        fi

        if [ "$oix_core" = "ON" ] && [ -n "$core_v" ]; then
            _oix_core_status="\033[32mmihomo-oix ($core_v)\033[0m"
        else
            _oix_core_status="\033[33m${OIX_CORE_NOT_READY}\033[0m"
        fi

        top_box "\033[30;47m$OIX_TITLE\033[0m" \
            "" \
            "${OIX_LABEL_LOGIN}${_oix_status}" \
            "${OIX_LABEL_CORE}${_oix_core_status}" \
            "${OIX_LABEL_KEYDIR}\033[36m${OIX_DEVICE_KEY_DIR}\033[0m"

        _oix_avail=$(dir_avail "$BINDIR" 2>/dev/null)
        case "$_oix_avail" in
            '' | *[!0-9]*) ;;
            *)
                if [ "$_oix_avail" -le 51200 ]; then
                    content_line "\033[33m${OIX_LOW_SPACE_WARN} ($(dir_avail "$BINDIR" -h))\033[0m"
                fi
                ;;
        esac
        separator_line "="

        content_line "1) \033[32m$OIX_MENU_LOGIN\033[0m"
        [ "$_oix_logged" = 1 ] && content_line "2) \033[36m$OIX_MENU_REFRESH\033[0m"
        content_line "3) \033[33m$OIX_MENU_CORE\033[0m"
        [ "$_oix_logged" = 1 ] && content_line "4) \033[31m$OIX_MENU_LOGOUT\033[0m"
        btm_box "" \
            "0) $COMMON_BACK"

        read -r -p "$COMMON_INPUT> " num
        case "$num" in
        "" | 0)
            break
            ;;
        1)
            comp_box "\033[36m$OIX_TOKEN_HINT1\033[0m" \
                "$OIX_TOKEN_HINT2" \
                "\033[33m$OIX_TOKEN_HINT3\033[0m"
            btm_box "$OIX_OR_BACK"
            read -r -p "$OIX_INPUT_TOKEN> " raw_token
            raw_token=$(printf '%s' "$raw_token" | tr -d ' \t\r\n')
            if [ -z "$raw_token" ] || [ "$raw_token" = "0" ]; then
                continue
            fi
            line_break
            separator_line "="
            content_line "\033[36m$OIX_LOGGING_IN\033[0m"
            if oix_token_login "$raw_token"; then
                content_line "\033[32m$OIX_LOGIN_OK\033[0m"
                separator_line "="
                jump_core_config
            else
                msg_alert "\033[31m${OIX_LOGIN_FAIL}${OIX_LAST_ERROR}\033[0m"
            fi
            ;;
        2)
            if [ "$_oix_logged" != 1 ]; then
                errornum
                continue
            fi
            oix_mode=ON
            Https=$OIX_MANAGED_URL
            Url=''
            setconfig oix_mode ON
            setconfig Https "'$OIX_MANAGED_URL'"
            setconfig Url
            jump_core_config
            ;;
        3)
            line_break
            separator_line "="
            content_line "\033[36m$OIX_CORE_INSTALLING\033[0m"
            if oix_install_core; then
                msg_alert "\033[32m${OIX_CORE_INSTALL_OK} ($core_v)\033[0m" \
                    "\033[36m$OIX_CORE_VARIANT_HINT\033[0m"
            else
                msg_alert "\033[31m$OIX_CORE_INSTALL_FAIL\033[0m" \
                    "\033[33m$OIX_CORE_VARIANT_HINT\033[0m"
            fi
            ;;
        4)
            if [ "$_oix_logged" != 1 ]; then
                errornum
                continue
            fi
            comp_box "\033[33m$OIX_LOGOUT_CONFIRM\033[0m"
            btm_box "1) $CORECFG_YES" \
                "0) $CORECFG_NO_BACK"
            read -r -p "$COMMON_INPUT> " res
            if [ "$res" = "1" ]; then
                oix_logout
                msg_alert "\033[32m$OIX_LOGOUT_OK\033[0m"
            fi
            ;;
        *)
            errornum
            ;;
        esac
    done
}
