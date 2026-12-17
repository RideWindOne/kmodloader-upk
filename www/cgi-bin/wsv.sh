#!/bin/sh
# 内嵌投屏：不用 token，直接把「网关域名 + 端口」放进 iframe
#   GET /cgi-bin/wsv.sh?port=8000
set -u
. "$(dirname "$0")/_ugcommon.sh"

urldecode() {
    printf '%b' "$(printf '%s' "$1" | sed -e 's/+/ /g' -e 's/%/\\x/g')"
}

PORT=""
DIRECT_HOST=""
for kv in $(printf '%s' "${QUERY_STRING:-}" | tr '&' ' '); do
    [ "${kv%%=*}" = "port" ] && PORT="$(urldecode "${kv#*=}")"
done
case "$PORT" in ""|*[!0-9]*) PORT="" ;; esac
[ -f "$DATA_DIR/ws.conf" ] && while IFS='=' read -r k v; do
    [ "$k" = "PORT" ] && [ -n "$v" ] && [ -z "$PORT" ] && PORT="$v"
    [ "$k" = "DIRECT_HOST" ] && [ -n "$v" ] && DIRECT_HOST="$v"
done <"$DATA_DIR/ws.conf"
[ -z "$PORT" ] && PORT="8001"
DIRECT_HOST="${DIRECT_HOST:-}"

HOST="${HTTP_HOST:-}"
[ -z "$HOST" ] && HOST="${SERVER_NAME:-}"
if [ -n "$DIRECT_HOST" ]; then
    SRC="http://${DIRECT_HOST}:${PORT}/"
else
    case "$HOST" in
        app-*-*) SRC="https://app-${PORT}-${HOST#app-*-}" ;;
        "")      SRC="http://127.0.0.1:${PORT}/" ;;
        *)       SRC="http://${HOST%%:*}:${PORT}/" ;;
    esac
fi
case "$SRC" in */) ;; *) SRC="$SRC/" ;; esac
SRC_HTML="$(printf '%s' "$SRC" | sed -e 's/&/\&amp;/g' -e 's/"/\&quot;/g')"

printf 'Content-Type: text/html; charset=utf-8\r\n\r\n'
cat <<EOF
<!DOCTYPE html>
<html lang="zh-CN"><head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title>投屏 ${PORT}</title>
<style>
html,body{margin:0;height:100%;background:#0f1216;overflow:hidden;}
.bar{display:flex;align-items:center;gap:8px;height:46px;padding:0 10px;box-sizing:border-box;
  background:#1c222a;color:#e6e9ef;
  font:14px/1 -apple-system,"PingFang SC","Microsoft YaHei",sans-serif;}
.bar .t{flex:1;font-weight:600;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;}
.bar a{color:#cfe0ff;text-decoration:none;padding:7px 10px;border-radius:7px;background:#2a3040;font-size:13px;}
.bar a.pri{background:#2565d8;color:#fff;}
iframe{display:block;width:100%;height:calc(100% - 46px);border:0;background:#000;}
.addr{position:fixed;left:0;right:0;bottom:0;padding:6px 10px;background:rgba(15,18,22,.88);
  color:#8b93a1;font:11px/1.4 ui-monospace,monospace;word-break:break-all;}
</style></head><body>
<div class="bar"><a href="ws.sh">‹ 返回</a><span class="t">投屏 · ${PORT}</span>
<a href="wsv.sh?port=${PORT}">刷新</a><a class="pri" href="${SRC_HTML}" target="_blank" rel="noopener">新窗口</a></div>
<iframe src="${SRC_HTML}" allow="fullscreen; autoplay; clipboard-read; clipboard-write"></iframe>
<div class="addr">${SRC_HTML}</div>
</body></html>
EOF
