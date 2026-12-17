#!/bin/sh
# 换取一次性直开链接（JSON 接口）
#   GET  /cgi-bin/uglink.sh?port=8001
#   返回 {"ok":true,"url":"..."} 或 {"ok":false,"error":"..."}
#   链接约 60 秒内有效、用一次即废，别缓存。
set -u
. "$(dirname "$0")/_ugcommon.sh"

urldecode() {
    printf '%b' "$(printf '%s' "$1" | sed -e 's/+/ /g' -e 's/%/\\x/g')"
}

PORT=""
for kv in $(printf '%s' "${QUERY_STRING:-}" | tr '&' ' '); do
    [ "${kv%%=*}" = "port" ] && PORT="$(urldecode "${kv#*=}")"
done
if [ "${REQUEST_METHOD:-GET}" = "POST" ] && [ "${CONTENT_LENGTH:-0}" -gt 0 ]; then
    body="$(dd bs=1 count="$CONTENT_LENGTH" 2>/dev/null)"
    P="$(ug_field "$body" port)"
    [ -n "$P" ] && PORT="$P"
fi

json_esc() {
    printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
}

echo "Content-Type: application/json; charset=utf-8"
echo "Cache-Control: no-store"
echo ""

case "$PORT" in
    ""|*[!0-9]*)
        printf '{"ok":false,"error":"port 必须是数字"}\n'
        exit 0
        ;;
esac

ug_load
if res="$(ug_mint "$PORT")"; then
    printf '{"ok":true,"port":"%s","url":"%s"}\n' "$PORT" "$(json_esc "${res#OK }")"
else
    printf '{"ok":false,"port":"%s","error":"%s"}\n' "$PORT" "$(json_esc "${res#ERR }")"
fi
