
. "$CRASHDIR"/libs/check_cmd.sh

start_legacy(){
    ckcmd nohup && _nohup=nohup
    if [ "$2" = "shellcrash" ] && [ -n "$CRASHDIR" ] && [ -f "$CRASHDIR/configs/oix.env" ]; then
        _oix_su_prefix=". '$CRASHDIR/configs/oix.env' && [ -n \"\$OIX_DEVICE_KEY_DIR\" ] || OIX_DEVICE_KEY_DIR='$CRASHDIR/configs/oix'; [ -n \"\$OIX_CLIENT\" ] || OIX_CLIENT='openclash'; export OIX_TOKEN OIX_DEVICE_KEY_DIR OIX_CLIENT; "
    else
        _oix_su_prefix="unset OIX_TOKEN OIX_DEVICE_KEY_DIR OIX_CLIENT; "
    fi
    if ckcmd su && grep -q '^shellcrash:[x!]:0:7890:' /etc/passwd;then
        su shellcrash -c "${_oix_su_prefix}unset LD_PRELOAD LD_AUDIT DYLD_INSERT_LIBRARIES; $_nohup $1 >/dev/null 2>&1 & echo \$! > /tmp/ShellCrash/$2.pid"
    elif ckcmd setsid; then
        (
            if [ "$2" = "shellcrash" ] && [ -n "$CRASHDIR" ] && [ -f "$CRASHDIR/configs/oix.env" ]; then
                . "$CRASHDIR/configs/oix.env"
                [ -z "$OIX_DEVICE_KEY_DIR" ] && OIX_DEVICE_KEY_DIR="$CRASHDIR/configs/oix"
                [ -z "$OIX_CLIENT" ] && OIX_CLIENT='openclash'
                export OIX_TOKEN OIX_DEVICE_KEY_DIR OIX_CLIENT
            else
                unset OIX_TOKEN OIX_DEVICE_KEY_DIR OIX_CLIENT
            fi
            unset LD_PRELOAD LD_AUDIT DYLD_INSERT_LIBRARIES
            $_nohup setsid $1 >/dev/null 2>&1 &
            echo $! > "/tmp/ShellCrash/$2.pid"
        )
    else
        (
            if [ "$2" = "shellcrash" ] && [ -n "$CRASHDIR" ] && [ -f "$CRASHDIR/configs/oix.env" ]; then
                . "$CRASHDIR/configs/oix.env"
                [ -z "$OIX_DEVICE_KEY_DIR" ] && OIX_DEVICE_KEY_DIR="$CRASHDIR/configs/oix"
                [ -z "$OIX_CLIENT" ] && OIX_CLIENT='openclash'
                export OIX_TOKEN OIX_DEVICE_KEY_DIR OIX_CLIENT
            else
                unset OIX_TOKEN OIX_DEVICE_KEY_DIR OIX_CLIENT
            fi
            unset LD_PRELOAD LD_AUDIT DYLD_INSERT_LIBRARIES
            $_nohup $1 >/dev/null 2>&1 &
            echo $! > "/tmp/ShellCrash/$2.pid"
        )
    fi
}
