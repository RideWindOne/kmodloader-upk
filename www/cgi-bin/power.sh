#!/bin/sh
# 内核模块加载总开关
#   GET              -> {"enabled":bool,"loaded":{...},"state":"..."}
#   POST action=on   开启
#   POST action=off  关闭（只停止加载，不卸载已插入的模块）
set -u

if [ -n "${DATA_DIR:-}" ]; then
    :
elif [ -d /user-data ]; then
    DATA_DIR=/user-data
else
    DATA_DIR=/data
fi
ENABLE_FILE="$DATA_DIR/kmod.enable"
STATE_FILE="$DATA_DIR/kmod.state"

ACTION=""
if [ "${REQUEST_METHOD:-GET}" = "POST" ] && [ "${CONTENT_LENGTH:-0}" -gt 0 ]; then
    body="$(dd bs=1 count="$CONTENT_LENGTH" 2>/dev/null)"
    old_ifs="$IFS"; IFS='&'
    for kv in $body; do
        [ "${kv%%=*}" = "action" ] && ACTION="${kv#*=}"
    done
    IFS="$old_ifs"
fi

case "$ACTION" in
    on|1)
        printf '1\n' >"$ENABLE_FILE" 2>/dev/null
        printf '%s %s\n' "$(date '+%F %T')" "开关打开：恢复模块加载" >>"$DATA_DIR/kmod.log" 2>/dev/null
        ;;
    off|0)
        printf '0\n' >"$ENABLE_FILE" 2>/dev/null
        printf '%s %s\n' "$(date '+%F %T')" "开关关闭：停止加载模块（未卸载已加载的）" >>"$DATA_DIR/kmod.log" 2>/dev/null
        ;;
esac

enabled=false
[ "$(cat "$ENABLE_FILE" 2>/dev/null | tr -d ' \t\r\n')" = "0" ] || enabled=true

loaded_mod() {
    grep -q "^$1 " /proc/modules 2>/dev/null && echo true || echo false
}

state="$(cat "$STATE_FILE" 2>/dev/null | tr -d '\r\n')"
state="$(printf '%s' "$state" | sed -e 's/"/\\"/g')"

echo "Content-Type: application/json; charset=utf-8"
echo "Cache-Control: no-store"
echo ""
printf '{"enabled":%s,"binder":%s,"dma":%s,"state":"%s","writable":%s}\n' \
    "$enabled" "$(loaded_mod binder_linux)" "$(loaded_mod rk_dma32_heap)" "$state" \
    "$([ -w "$DATA_DIR" ] && echo true || echo false)"