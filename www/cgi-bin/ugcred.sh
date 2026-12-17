#!/bin/sh
# 绿联面板凭证页：粘贴面板的「Copy as cURL」保存，供投屏页换取一次性直开链接
#   GET          -> 凭证状态 + 录入表单
#   POST save    -> 解析 cURL、落盘 0600、立刻自检一次
#   POST clear   -> 删除凭证
set -u
. "$(dirname "$0")/_ugcommon.sh"

WS_PORT_TIP="8001"
[ -f "$DATA_DIR/ws.conf" ] && while IFS='=' read -r k v; do
    [ "$k" = "PORT" ] && [ -n "$v" ] && WS_PORT_TIP="$v"
done <"$DATA_DIR/ws.conf"

ug_load

ACTION=""; F_CURL=""; F_HOST=""
if [ "${REQUEST_METHOD:-GET}" = "POST" ] && [ "${CONTENT_LENGTH:-0}" -gt 0 ]; then
    body="$(dd bs=1 count="$CONTENT_LENGTH" 2>/dev/null)"
    ACTION="$(ug_field "$body" action)"
    F_CURL="$(ug_field "$body" curl)"
    F_HOST="$(ug_field "$body" host)"
fi

MSG=""; MSG_CLS=""
case "$ACTION" in
    save)
        F_HOST="$(printf '%s' "$F_HOST" | tr -d ' \r\n')"
        ug_parse_curl "$F_CURL" "$F_HOST"
        if [ -z "$UG_TOKEN" ]; then
            MSG="没解析出 X-Ugreen-Token：请确认复制的是面板请求的完整 cURL（含 Cookie 与 X-Ugreen-Token 头）"
            MSG_CLS="bad"
        elif [ -z "$UG_COOKIE" ]; then
            MSG="没解析出 Cookie：请确认 cURL 里带 Cookie 头或 -b 参数"
            MSG_CLS="bad"
        elif [ -z "$UG_HOST" ]; then
            MSG="没解析出面板地址：请在下方填写面板域名（如 xxxx.cn89.ug.link）"
            MSG_CLS="bad"
        else
            UG_TS="$(date '+%F %T')"
            if ug_save; then
                ug_load
                if res="$(ug_mint "$WS_PORT_TIP")"; then
                    MSG="凭证已保存，自检通过：已成功为端口 $WS_PORT_TIP 换到一次性链接"
                    MSG_CLS="ok"
                else
                    MSG="凭证已保存，但自检没通过：${res#ERR }"
                    MSG_CLS="warn"
                fi
            else
                MSG="凭证写入失败：数据目录不可写"
                MSG_CLS="bad"
            fi
        fi
        ;;
    clear)
        ug_clear
        MSG="凭证已清除"
        MSG_CLS="ok"
        ;;
esac

[ -z "$F_HOST" ] && F_HOST="$(ug_guess_host)"

if [ "$UG_SAVED" = "1" ]; then
    STATUS='<span class="ok">已保存</span>'
    TOKEN_TAIL="$(printf '%s' "$UG_TOKEN" | sed -n 's/.*\(.\{4\}\)$/\1/p')"
    TOKEN_MASK="****${TOKEN_TAIL}"
else
    STATUS='<span class="off">未保存</span>'
    TOKEN_MASK="—"
fi
HOST_SHOW="${UG_HOST:-—}"
TS_SHOW="${UG_TS:-—}"

echo "Content-Type: text/html; charset=utf-8"
echo "Cache-Control: no-store"
echo ""
cat <<EOF
<!DOCTYPE html>
<html lang="zh-CN"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<style>
  body{margin:0;padding:14px 16px 20px;background:#171b21;color:#e6e9ef;
    font:13px/1.7 -apple-system,"PingFang SC","Microsoft YaHei",sans-serif;}
  .row{display:flex;justify-content:space-between;padding:6px 0;border-bottom:1px solid #232830;gap:12px;}
  .k{color:#9aa3b2;} .v{text-align:right;word-break:break-all;}
  a{color:#6fa8ff;text-decoration:none;}
  .ok{color:#5bd18b;font-weight:600;} .off{color:#f0616d;font-weight:600;}
  .sec{margin:16px 0 8px;color:#8b93a1;font-size:12px;letter-spacing:.5px;}
  input[type=text]{width:100%;box-sizing:border-box;background:#12161b;color:#e6e9ef;
    border:1px solid #2a3040;border-radius:8px;padding:9px 10px;font-size:16px;}
  textarea{width:100%;box-sizing:border-box;background:#12161b;color:#e6e9ef;
    border:1px solid #2a3040;border-radius:8px;padding:8px;font:12px/1.5 ui-monospace,monospace;}
  .btns{display:flex;flex-wrap:wrap;gap:8px;margin-top:10px;}
  button{flex:1 1 42%;min-height:44px;background:#2565d8;color:#fff;border:0;border-radius:8px;
    font-size:14px;font-weight:600;cursor:pointer;}
  button.ghost{background:#2a3040;} button.danger{background:#8c3a42;}
  .hint{color:#6f7887;font-size:11px;margin-top:4px;}
  .msg{margin:10px 0;padding:9px 11px;border-radius:8px;font-size:12px;line-height:1.6;}
  .msg.ok{background:#12301f;color:#7fdca6;border:1px solid #1d4a31;}
  .msg.warn{background:#33280f;color:#f0c463;border:1px solid #4d3a12;}
  .msg.bad{background:#33171a;color:#f18b93;border:1px solid #4d2126;}
  .back{display:flex;align-items:center;justify-content:center;min-height:44px;margin:0 0 12px;
    background:#2a3040;color:#e6e9ef;border-radius:8px;font-size:14px;font-weight:600;
    text-decoration:none;}
  .back:active{background:#333b4d;}
  .foot{margin-top:16px;color:#6f7887;font-size:11px;border-top:1px solid #232830;padding-top:8px;}
  code{color:#9fb4d6;word-break:break-all;}
</style></head><body>

<a class="back" href="ws.sh">‹ 返回投屏容器</a>

<div class="row"><span class="k">凭证状态</span><span class="v">$STATUS</span></div>
<div class="row"><span class="k">面板地址</span><span class="v">$HOST_SHOW</span></div>
<div class="row"><span class="k">Token</span><span class="v">$TOKEN_MASK</span></div>
<div class="row"><span class="k">保存时间</span><span class="v">$TS_SHOW</span></div>
$([ -n "$MSG" ] && printf '<div class="msg %s">%s</div>' "$MSG_CLS" "$(ug_html_escape "$MSG")")

<form method="post" action="ugcred.sh">
  <div class="sec">粘贴面板请求的 cURL</div>
  <textarea name="curl" rows="8" placeholder="面板网页上 F12 → Network → 右键任意请求 → Copy as cURL"></textarea>
  <div class="hint">浏览器里打开面板（桌面版），按 F12 打开开发者工具，在 Network 里随便点一条面板接口，右键 Copy as cURL，整段粘进来。需要里面带 Cookie 与 X-Ugreen-Token 两个头。</div>

  <div class="sec">面板地址（留空按当前页面推断）</div>
  <input type="text" name="host" value="$(ug_html_escape "$F_HOST")">
  <div class="hint">形如 <code>xxxx.cn89.ug.link</code>，不要带 https:// 与路径。粘贴的 cURL 里能解析出来时会以 cURL 为准。</div>

  <div class="btns">
    <button type="submit" name="action" value="save">保存并自检</button>
    <button type="submit" name="action" value="clear" class="danger">清除凭证</button>
  </div>
</form>

<div class="foot">
  凭证等于面板登录态，只存在本机数据目录（权限 0600），页面只显示 Token 后四位。<br>
  面板退出登录、改密码或会话过期后需要重新保存。<br>
  <a class="back" href="ws.sh" style="margin-top:12px">‹ 返回投屏容器</a>
</div>

</body></html>
EOF
