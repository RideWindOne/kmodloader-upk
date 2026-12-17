#!/bin/sh
# 打开投屏：用保存的绿联凭证换一次性链接，再 302 过去
#   GET /cgi-bin/open.sh?port=8000
#   网关地址（app-*-*）下才换 token；局域网 IP 直接打开原地址
set -u
. "$(dirname "$0")/_ugcommon.sh"

urldecode() {
    printf '%b' "$(printf '%s' "$1" | sed -e 's/+/ /g' -e 's/%/\\x/g')"
}

PORT=""
for kv in $(printf '%s' "${QUERY_STRING:-}" | tr '&' ' '); do
    [ "${kv%%=*}" = "port" ] && PORT="$(urldecode "${kv#*=}")"
done
case "$PORT" in ""|*[!0-9]*) PORT="" ;; esac
DIRECT_HOST=""
if [ -f "$DATA_DIR/ws.conf" ]; then
    while IFS='=' read -r k v; do
        [ "$k" = "PORT" ] && [ -n "$v" ] && [ -z "$PORT" ] && PORT="$v"
        [ "$k" = "DIRECT_HOST" ] && [ -n "$v" ] && DIRECT_HOST="$v"
    done <"$DATA_DIR/ws.conf"
fi
[ -z "$PORT" ] && PORT="8001"

HOST="${HTTP_HOST:-}"
[ -z "$HOST" ] && HOST="${SERVER_NAME:-}"
HOST="${HOST%%:*}"

# 局域网 / 直连场景：网关域名不存在，token 也换不出来，直接开原地址
case "$HOST" in
    app-*-*) ;;
    "")
        printf 'Status: 302 Found\r\nLocation: http://127.0.0.1:%s/\r\n\r\n' "$PORT"
        exit 0
        ;;
    *)
        # 直连场景优先用配置的直连主机（如 docker bridge 网关），否则用访问用的主机名
        LAND="$HOST"
        [ -n "$DIRECT_HOST" ] && LAND="$DIRECT_HOST"
        printf 'Status: 302 Found\r\nLocation: http://%s:%s/\r\n\r\n' "$LAND" "$PORT"
        exit 0
        ;;
esac

ug_load
if res="$(ug_mint "$PORT")" && case "$res" in "OK "*) true ;; *) false ;; esac; then
    printf 'Status: 302 Found\r\nLocation: %s\r\nCache-Control: no-store\r\n\r\n' "${res#OK }"
    exit 0
fi

ERR="${res#ERR }"
echo "Content-Type: text/html; charset=utf-8"
echo "Cache-Control: no-store"
echo ""
cat <<EOF
<!DOCTYPE html>
<html lang="zh-CN"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<style>
  body{margin:0;padding:26px 18px;background:#171b21;color:#e6e9ef;
    font:14px/1.7 -apple-system,"PingFang SC","Microsoft YaHei",sans-serif;}
  h1{font-size:16px;margin:0 0 10px;}
  .err{padding:11px 12px;border-radius:8px;font-size:13px;line-height:1.6;
    background:#33171a;color:#f18b93;border:1px solid #4d2126;}
  .btns{display:flex;flex-wrap:wrap;gap:10px;margin-top:16px;}
  .btn{flex:1 1 42%;min-height:46px;display:flex;align-items:center;justify-content:center;
    background:#2565d8;color:#fff;border-radius:8px;font-size:15px;font-weight:600;text-decoration:none;}
  .btn.ghost{background:#2a3040;color:#e6e9ef;}
  .hint{color:#6f7887;font-size:12px;margin-top:14px;}
</style></head><body>
<h1>打不开投屏</h1>
<div class="err">$(ug_html_escape "$ERR")</div>
<div class="btns">
  <a class="btn" href="open.sh?port=$PORT">重试</a>
  <a class="btn ghost" href="ugcred.sh">检查凭证</a>
</div>
<div class="hint">面板重新登录或会话过期后，需要回到「凭证设置」重新粘贴一次 cURL。</div>
</body></html>
EOF
