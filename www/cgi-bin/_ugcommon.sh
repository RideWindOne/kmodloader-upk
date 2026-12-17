#!/bin/sh
# 绿联面板凭证与 dockerToken 换取，供 ws.sh / ugcred.sh / uglink.sh 共用
#
# 凭证等价于面板会话：只落盘在数据目录（0600），不写日志、不回显到页面。
# 换 token 走面板的 dockerToken 接口，拿到一次性 redirect_url（约 60 秒、用一次即废）。
# 这套接口与 lanbrowser 的 ugmode 线是同一套实现，改参数时两边对齐。

if [ -n "${DATA_DIR:-}" ]; then
    :
elif [ -d /user-data ]; then
    DATA_DIR=/user-data
else
    DATA_DIR=/data
fi
UG_CONF="$DATA_DIR/ugcred.conf"

UG_COOKIE=""; UG_TOKEN=""; UG_SKEY=""; UG_CLIENTID=""; UG_HOST=""; UG_TS=""
UG_SAVED=0
UG_ERR=""

ug_load() {
    UG_SAVED=0
    [ -f "$UG_CONF" ] || return 0
    UG_SAVED=1
    while IFS='=' read -r k v; do
        case "$k" in
            COOKIE) UG_COOKIE="$v" ;;
            TOKEN) UG_TOKEN="$v" ;;
            SKEY) UG_SKEY="$v" ;;
            CLIENTID) UG_CLIENTID="$v" ;;
            HOST) UG_HOST="$v" ;;
            TS) UG_TS="$v" ;;
        esac
    done <"$UG_CONF"
}

ug_save() {
    ( umask 077; {
        printf 'COOKIE=%s\n' "$UG_COOKIE"
        printf 'TOKEN=%s\n' "$UG_TOKEN"
        printf 'SKEY=%s\n' "$UG_SKEY"
        printf 'CLIENTID=%s\n' "$UG_CLIENTID"
        printf 'HOST=%s\n' "$UG_HOST"
        printf 'TS=%s\n' "$UG_TS"
    } >"$UG_CONF" )
    chmod 600 "$UG_CONF" 2>/dev/null
}

ug_clear() {
    rm -f "$UG_CONF" 2>/dev/null
    UG_COOKIE=""; UG_TOKEN=""; UG_SKEY=""; UG_CLIENTID=""; UG_HOST=""; UG_TS=""
    UG_SAVED=0
}

# 表单体 -> 单个字段值（已 urldecode）
ug_field() {
    v="$(printf '%s' "$1" | tr '&' '\n' | sed -n "s/^$2=//p" | head -1)"
    [ -n "$v" ] && printf '%b' "$(printf '%s' "$v" | sed -e 's/+/ /g' -e 's/%/\\x/g')"
}

# 从页面域名推断面板域名：app-8099-winugnas.cn89.ugdocker.link -> winugnas.cn89.ug.link
ug_guess_host() {
    h="${HTTP_HOST:-}"
    [ -z "$h" ] && h="${SERVER_NAME:-}"
    h="${h%%:*}"
    case "$h" in
        app-*-*)
            r="${h#app-}"
            r="${r#*-}"
            case "$r" in
                *.ugdocker.link) printf '%s\n' "${r%.ugdocker.link}.ug.link" ;;
                *) printf '%s\n' "$r" ;;
            esac
            ;;
        "") ;;
        *) printf '%s\n' "$h" ;;
    esac
}

# 从「Copy as cURL」文本抠出 Cookie / X-Ugreen-Token / Security-Key / Client-Id / 面板域名
# 结果直接写进 UG_* 变量；$2 非空时作为面板域名强制覆盖
ug_parse_curl() {
    txt="$1"

    ck="$(printf '%s' "$txt" | grep -o -i "\-H ['\"]Cookie:[^'\"]*" | head -1 \
        | sed -e "s/^-H ['\"][^:]*://" -e 's/^ *//')"
    [ -z "$ck" ] && ck="$(printf '%s' "$txt" | grep -o -i "\(-b\|--cookie\) ['\"][^'\"]*" | head -1 \
        | sed -e "s/^[-a-z]* ['\"]//")"

    tk="$(printf '%s' "$txt" | grep -o -i "X-Ugreen-Token:[^'\"]*" | head -1 | cut -d: -f2- | tr -d ' \r')"
    sk="$(printf '%s' "$txt" | grep -o -i "X-Ugreen-Security-Key:[^'\"]*" | head -1 | cut -d: -f2- | tr -d ' \r')"
    ci="$(printf '%s' "$txt" | grep -o -i "Client-Id:[^'\"]*" | head -1 | cut -d: -f2- | tr -d ' \r')"

    u="$(printf '%s' "$txt" | grep -o -i "https\?://[^'\"]*" | head -1)"
    h=""
    if [ -n "$u" ]; then
        h="$(printf '%s' "$u" | sed -e 's#^[a-zA-Z]*://##' -e 's#/.*##')"
        h="${h%%:*}"
    fi

    [ -n "$ck" ] && UG_COOKIE="$ck"
    [ -n "$tk" ] && UG_TOKEN="$tk"
    [ -n "$sk" ] && UG_SKEY="$sk"
    [ -n "$ci" ] && UG_CLIENTID="$ci"

    if [ -n "${2:-}" ]; then
        UG_HOST="$2"
    elif [ -n "$h" ]; then
        UG_HOST="$h"
    fi
}

# 换取一次性直开链接：$1=端口
#   输出一行 "OK <url>" 或 "ERR <原因>"，并由返回码表示成败
#   （调用方用 $(...) 取输出，错误信息也走 stdout，避免子 shell 丢变量）
ug_mint() {
    port="$1"
    UG_ERR=""
    [ -f "$UG_CONF" ] || { UG_ERR="尚未保存绿联凭证"; printf 'ERR %s\n' "$UG_ERR"; return 1; }
    [ -n "$UG_TOKEN" ] || { UG_ERR="凭证里缺少 X-Ugreen-Token"; printf 'ERR %s\n' "$UG_ERR"; return 1; }
    host="$UG_HOST"
    [ -n "$host" ] || { UG_ERR="凭证里缺少面板地址"; printf 'ERR %s\n' "$UG_ERR"; return 1; }

    cid="$UG_CLIENTID"; [ -n "$cid" ] || cid="44510b2c-4d82-45fe-a2af-WEB"
    skey="$UG_SKEY"; [ -n "$skey" ] || skey="bc0e70f963197fc7f39cf2764f1bbb29"

    body="$(wget -q -O - --timeout=12 \
        --header="Accept: application/json, text/plain, */*" \
        --header="Client-Id: $cid" \
        --header="Client-Version: 80752" \
        --header="Client-Version-Str: 1.22.0" \
        --header="Referer: https://$host/desktop/?os=ugospro" \
        --header="UG-Agent: PC/WEB" \
        --header="X-Specify-Language: zh-CN" \
        --header="X-Ugreen-Security-Key: $skey" \
        --header="X-Ugreen-Token: $UG_TOKEN" \
        --header="Cookie: $UG_COOKIE" \
        -U "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36" \
        "https://$host/ugreen/v1/gateway/proxy/dockerToken?port=$port" 2>/dev/null)"

    body="$(printf '%s' "$body" | tr -d '\r\n')"
    url="$(printf '%s' "$body" | sed -n 's/.*"redirect_url"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1)"
    url="$(printf '%s' "$url" | sed -e 's#\\/#/#g' -e 's/\\u0026/\&/g' -e 's/\\u003d/=/g')"

    if [ -z "$url" ]; then
        code="$(printf '%s' "$body" | sed -n 's/.*"code"[[:space:]]*:[[:space:]]*\(-\{0,1\}[0-9]\{1,\}\).*/\1/p' | head -1)"
        msg="$(printf '%s' "$body" | sed -n 's/.*"msg"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1)"
        case "$code" in
            1010) UG_ERR="面板没认出凭证（Token 为空或格式不对），请重新复制 cURL 保存" ;;
            1001|1002|401|403) UG_ERR="凭证已失效（code=$code），请在面板重新登录后复制新的 cURL" ;;
            "") UG_ERR="连不上面板或返回异常，请检查面板地址、网络与登录状态" ;;
            *) UG_ERR="换取失败（code=$code${msg:+，$msg}）" ;;
        esac
        printf 'ERR %s\n' "$UG_ERR"
        return 1
    fi
    printf 'OK %s\n' "$url"
}

# 直开链接的宿主端口取当前的投屏端口，便于换端口后直接复用
ug_html_escape() {
    printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g'
}
