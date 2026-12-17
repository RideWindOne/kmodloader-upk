#!/bin/sh
set -u

# 数据目录：安装参数选了共享文件夹时 compose 会多挂 /user-data，优先用它；
# 没选（参数留空）则用固定挂载的 /data。两条都不存在时 mkdir 兜底。
if [ -n "${DATA_DIR:-}" ]; then
    :
elif [ -d /user-data ]; then
    DATA_DIR=/user-data
else
    DATA_DIR=/data
fi
mkdir -p "$DATA_DIR" 2>/dev/null || true
LOG="$DATA_DIR/kmod.log"
STATE="$DATA_DIR/kmod.state"
# 模块加载总开关：文件内容 1=加载（默认），0=不加载（升级模式）
ENABLE_FILE="$DATA_DIR/kmod.enable"

log() {
    line="$(date '+%F %T') $*"
    printf '%s\n' "$line"
    printf '%s\n' "$line" >>"$LOG" 2>/dev/null || true
}

# 模块加载总开关：只有显式写成 0 才停加载，文件缺失/其他值都按开启处理，
# 保证老部署升级镜像后行为不变。
kmod_enabled() {
    v="$(cat "$ENABLE_FILE" 2>/dev/null | tr -d ' \t\r\n')"
    [ "$v" = "0" ] && return 1
    return 0
}

# insmod 幂等：/proc/modules 里已有就跳过；内核返回 File exists 也视为已加载
ensure_module() {
    mod="$1"
    ko="/opt/kmod/${mod}.ko"

    if grep -q "^${mod} " /proc/modules 2>/dev/null; then
        return 2   # 2 = 本来就已加载
    fi
    if [ ! -f "$ko" ]; then
        log "[$mod] 模块文件缺失: $ko"
        return 1
    fi

    out="$(insmod "$ko" 2>&1)"
    if [ $? -eq 0 ]; then
        log "[$mod] 加载成功"
        return 0
    fi
    case "$out" in
        *"File exists"*)
            log "[$mod] 已存在（File exists），视为已加载"
            return 2
            ;;
        *)
            log "[$mod] 加载失败: $out"
            return 1
            ;;
    esac
}

# 容器自己的 /dev 是 docker 私有 tmpfs，看不到宿主新注册的 dma heap；
# compose 把宿主 /dev/dma_heap 只读挂到 /host-dma-heap，这里优先读那份真状态
dma_heaps() {
    ls /host-dma-heap 2>/dev/null | tr '\n' ' ' || ls /dev/dma_heap 2>/dev/null | tr '\n' ' '
}

# UGOS 桌面/App 打开应用时先请求 /api/ugreen/auth?token=…&system_type=ugospro，
# 非 200 会被 shell 判定为"应用不可用"（桌面弹"无法访问，请联系技术支持"，App 弹"操作失败!"）。
# 本应用不需要 UGOS 身份，只需应答 200，因此放一个静态 JSON 文件即可。
mkdir -p /www/api/ugreen 2>/dev/null || true
printf '%s\n' '{"code":0,"success":true}' >/www/api/ugreen/auth 2>/dev/null || true

# 前端路由器：把 ws-scrcpy（宿主 8000）反代到本容器 8099，含 WebSocket，
# 这样手机不在同一局域网时也能由后端直连打开投屏。没有二进制时退回 httpd 独占 8099。
WSPORT="$(sed -n 's/^PORT=//p' "$DATA_DIR/ws.conf" 2>/dev/null | head -1 | tr -d ' \r')"
case "$WSPORT" in ''|*[!0-9]*) WSPORT=8000 ;; esac
GW="$(ip route 2>/dev/null | awk '/^default/{print $3; exit}')"
WSTARGET="${GW:-127.0.0.1}:$WSPORT"
# 自签证书里要写进的 NAS 局域网地址。容器自己只有 docker 网段网卡，看不到 br0；
# 只有 pid:host 时才能进宿主网络命名空间取到。取不到就让 DIRECT_HOST 保持 auto，
# 由 wsrouter 在有人用新 IP 访问时自己补签证书 —— 换 IP 不需要改任何配置。
host_ip_list() {
    [ "$(readlink /proc/1/ns/net 2>/dev/null)" = "$(readlink /proc/self/ns/net 2>/dev/null)" ] && return 0
    nsenter -t 1 -n ip -4 -o addr show scope global 2>/dev/null \
      | awk '$2 !~ /^(lo|docker|br-|veth|virbr|tun|tap)/ {print $4}' \
      | cut -d/ -f1 | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$'
}
HOST_IPS="$(host_ip_list | awk '!seen[$0]++')"
# 优先非 docker 默认桥网段（172.17~172.29），全被过滤时退第一个
HOST_IP="$(printf '%s\n' "$HOST_IPS" | grep -vE '^172\.(1[7-9]|2[0-9])\.' | head -1)"
[ -z "$HOST_IP" ] && HOST_IP="$(printf '%s\n' "$HOST_IPS" | head -1)"
OLD_HOST="$(sed -n 's/^DIRECT_HOST=//p' "$DATA_DIR/ws.conf" 2>/dev/null | head -1 | tr -d ' \r')"
DIRECT_HOST_IP="$OLD_HOST"
case "$OLD_HOST" in
    ''|auto|AUTO|AUTO_DETECT|0) DIRECT_HOST_IP="${HOST_IP:-auto}" ;;
    *) [ -n "$HOST_IP" ] && { printf '%s\n' "$HOST_IPS" | grep -qx "$OLD_HOST" || DIRECT_HOST_IP="$HOST_IP"; } ;;
esac
if [ "$OLD_HOST" != "$DIRECT_HOST_IP" ] && [ -n "$DIRECT_HOST_IP" ]; then
    if grep -q '^DIRECT_HOST=' "$DATA_DIR/ws.conf" 2>/dev/null; then
        sed -i "s|^DIRECT_HOST=.*|DIRECT_HOST=$DIRECT_HOST_IP|" "$DATA_DIR/ws.conf"
    else
        echo "DIRECT_HOST=$DIRECT_HOST_IP" >>"$DATA_DIR/ws.conf"
    fi
    log "局域网地址自动更新：${OLD_HOST:-空} → $DIRECT_HOST_IP"
fi

if [ -x /usr/local/bin/wsrouter ]; then
    HTTPD_PORT=8098
else
    HTTPD_PORT=8099
fi

# busybox-extras 的 httpd 提供状态页
if [ -x /usr/sbin/httpd ]; then
    /usr/sbin/httpd -p 127.0.0.1:$HTTPD_PORT -h /www 2>>"$LOG" || log "状态页 httpd 启动失败"
else
    busybox httpd -p 127.0.0.1:$HTTPD_PORT -h /www 2>>"$LOG" || log "状态页 httpd 不可用"
fi

if [ -x /usr/local/bin/wsrouter ]; then
    TLS_HOSTS=""
    case "$DIRECT_HOST_IP" in ''|auto|AUTO|0) ;; *) TLS_HOSTS="$DIRECT_HOST_IP" ;; esac
    if [ -n "$HOST_IPS" ]; then
        ALL_IPS="$(printf '%s\n' "$HOST_IPS" | tr '\n' ',' | sed 's/,$//')"
        if [ -z "$TLS_HOSTS" ]; then
            TLS_HOSTS="$ALL_IPS"
        else
            case ",$ALL_IPS," in *",$TLS_HOSTS,"*) TLS_HOSTS="$ALL_IPS" ;; *) TLS_HOSTS="$TLS_HOSTS,$ALL_IPS" ;; esac
        fi
    fi
    ROUTER_LISTEN=0.0.0.0:8099 ROUTER_HTTPD=127.0.0.1:8098 ROUTER_TARGET="$WSTARGET" \
        ROUTER_TLS_HOSTS="$TLS_HOSTS" \
        /usr/local/bin/wsrouter >>"$LOG" 2>&1 &
    log "wsrouter 已启动：8099 → $WSTARGET（httpd 127.0.0.1:$HTTPD_PORT）"
fi

log "kmod-loader 启动，内核 $(uname -r)，dma_heap: [$(dma_heaps)]，模块加载 $(kmod_enabled && echo 开启 || echo 关闭)"
if ! kmod_enabled; then
    log "开关为关闭：跳过加载，已插入的模块不会卸载；系统升级请重启 NAS 后再打开开关"
fi

# 伴生逻辑（原 open-fixer 容器已合并进来）：安装收尾后补 portInfo 并让 app_serv 重新注册。
# 后台跑，不影响下面的模块巡检主循环。
if [ -x /opt/bin/open-fixer.sh ]; then
    # 脚本自己就写 $DATA_DIR/fixer.log，这里再重定向会让每行重复两遍
    /opt/bin/open-fixer.sh >/dev/null 2>&1 &
fi

# 常驻：每 30 秒核对一次，模块被卸载（或被别的应用抢先加载）时自动补上。
# 开关关掉后本循环空转，但每轮重读开关文件，页面上打开后 30 秒内自动恢复加载。
last=""
while :; do
    if ! kmod_enabled; then
        if [ "$last" != "disabled" ]; then
            printf '%s\n' "disabled" >"$STATE" 2>/dev/null || true
            log "状态 disabled（模块加载开关已关闭，跳过巡检）"
            last="disabled"
        fi
        sleep 30
        continue
    fi

    ensure_module binder_linux;  b=$?
    ensure_module rk_dma32_heap; d=$?
    # 模块是本轮才插进去的：若 redroid 已经先一步被 docker 自启动，它启动时没有 binder，
    # 表现就是投屏黑屏。这里把它重启一次，让新进程重新打开 /dev/binder 与 dma heap。
    if [ "$b" = "0" ] || [ "$d" = "0" ]; then
        if docker ps --format '{{.Names}}' 2>/dev/null | grep -qx redroid; then
            log "模块刚加载，redroid 已先启动，重启它以拿到 binder / dma heap"
            docker restart redroid >>"$LOG" 2>&1 && log "redroid 重启完成"
        fi
    fi
    now="binder=${b} dma=${d} heaps=[$(dma_heaps)]"
    if [ "$now" != "$last" ]; then
        printf '%s\n' "$now" >"$STATE" 2>/dev/null || true
        log "状态 $now"
        last="$now"
    fi
    sleep 30
done
