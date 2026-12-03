#!/data/data/com.termux/files/usr/bin/sh
# espd-all.sh v2 — kihan-esp 完整一键（临时 root 专用）
#
# 用法（Termux）:
#   sh ~/espd-all.sh
#
# v2 修复：
#   F1  日志标签错位（写 espd.log 实际读 scoverlay.log）
#   F2  espd.conf 不存在时 cp 报错
#   F3  进程检测用 ps -A 而非 pgrep（pgrep 在某些时机漏）
#   F4  overlay 启动后验证 UDP 端口真的在监听
#   F5  加 stop 子命令
set -u
# 两个端口别混用：5555 是 adb over TCP，UDP 端口从 espd.conf 读（默认 29000）。
# 以前同一个 $PORT 变量先后承载这两个值，读到一半就被覆盖，改端口时极易踩坑。
ADB_PORT=5555
UDP_PORT=
# HOME 在 su -c 下可能为空，硬编码 Termux 路径兜底
HOMEK=${HOME:-/data/data/com.termux/files/home}/kihan
[ -d "$HOMEK" ] || HOMEK=/data/data/com.termux/files/home/kihan
TMP=/data/local/tmp
LOGD=$TMP/.esp

exec 2>&1

# ---------- stop 子命令 ----------
if [ "${1:-}" = "stop" ]; then
    echo "停止 supervisor + espd + ScOverlay..."
    # 先杀 supervisor：只杀 espd 会被 5s 内重新拉起
    for f in "$LOGD/supervisor.pid" "$LOGD/scoverlay-watch.pid"; do
        [ -f "$f" ] && su -c "kill -9 $(cat "$f" 2>/dev/null)" 2>/dev/null
    done
    su -c "pkill -9 -f com.esp.ScOverlay" 2>/dev/null
    su -c "pkill -9 -f 'espd-arm64 daemon'" 2>/dev/null
    sleep 2
    echo "已停（supervisor 想长驻就别忘了它自己也是进程）"
    exit 0
fi

echo "===== $(date) espd-all ====="

# ---------- 1. root 域 ----------
CTX=$(su -c cat /proc/self/attr/current 2>/dev/null | tr -d '\r\n')
if [ "$CTX" != "u:r:ksu:s0" ]; then
    echo "✗ 域=[${CTX:-无}]，不是 u:r:ksu:s0"
    echo "  先跑：sh ~/root2-now.sh"
    exit 1
fi
echo "[1/5] root ok: $CTX"

# ---------- 2. 资产就位 ----------
mkdir -p $LOGD
# 设备上已有文件、但本地重新编译过（大小不同）时必须重推：
# 原逻辑只在「设备上缺文件」时推，改完代码跑一键脚本会静默用旧二进制，
# 表现为「修了 bug 但行为没变」，非常难查。
for f in espd-arm64 espd.conf scoverlay.dex; do
    [ -f "$HOMEK/$f" ] || { echo "✗ 缺 $HOMEK/$f"; exit 1; }
    LSZ=$(stat -c %s "$HOMEK/$f" 2>/dev/null || echo 0)
    RSZ=$(su -c "stat -c %s $TMP/$f 2>/dev/null" | tr -d '\r')
    [ -z "$RSZ" ] && RSZ=0
    if [ "$LSZ" != "$RSZ" ]; then
        adb connect "127.0.0.1:$ADB_PORT" >/dev/null 2>&1
        sleep 1
        adb -s "127.0.0.1:$ADB_PORT" push "$HOMEK/$f" "$TMP/$f" 2>&1 | tail -n 1
    fi
done

su -c "chmod 755 $TMP/espd-arm64"
# F2: 只在源存在时 cp
if [ -f "$TMP/espd.conf" ]; then
    su -c "[ -f $LOGD/espd.conf ] || cp -f $TMP/espd.conf $LOGD/espd.conf"
else
    echo "⚠ 缺 $TMP/espd.conf"
fi
su -c "chmod 644 $LOGD/espd.conf 2>/dev/null"
ESZ=$(su -c "stat -c %s $TMP/espd-arm64 2>/dev/null" | tr -d '\r')
OSZ=$(su -c "stat -c %s $TMP/scoverlay.dex 2>/dev/null" | tr -d '\r')
echo "[2/5] 资产: espd=${ESZ:-0}B overlay=${OSZ:-0}B"

# ---------- 3. 停旧 APK 悬浮窗 ----------
if su -c "pm list packages" 2>/dev/null | grep -q deskhelper; then
    su -c "am stopservice com.sys.deskhelper/.DeskService" >/dev/null 2>&1 || true
    su -c "pkill -f deskhelper" >/dev/null 2>&1 || true
    echo "[3/5] 旧 APK 悬浮窗已停"
else
    echo "[3/5] 无旧 APK 悬浮窗"
fi

# ---------- 4. espd daemon ----------
# F3: 用 ps -A -o ARGS 并按 "espd-arm64 daemon" 精确匹配：
# 只看进程名会把正在跑的 `espd-arm64 selftest/scan` 也算成「已在跑」，
# 于是 daemon 永远没被启动。注意 ps 的 NAME 列没有参数，必须读 ARGS。
RUN=$(su -c "ps -A -o PID,ARGS 2>/dev/null | grep 'espd-arm64 daemon' | grep -v grep | awk '{print \$1}' | head -n1" | tr -d '\r')
if [ -n "$RUN" ]; then
    echo "[4/5] espd 已在跑: pid=$RUN"
else
    su -c "cd $TMP && setsid nohup ./espd-arm64 daemon > $LOGD/run.log 2>&1 </dev/null &"
    sleep 3
    RUN=$(su -c "ps -A -o PID,ARGS 2>/dev/null | grep 'espd-arm64 daemon' | grep -v grep | awk '{print \$1}' | head -n1" | tr -d '\r')
    if [ -n "$RUN" ]; then
        echo "[4/5] espd 启动: pid=$RUN"
    else
        echo "✗ espd 没起来"; su -c "tail -n8 $LOGD/run.log"
        exit 1
    fi
fi

# ---------- 5. ScOverlay ----------
# 判活必须看 cmdline：`grep app_process64` 会命中系统自己的 app_process 进程，
# 于是脚本认为「overlay 已在跑」，实际一次都没启动（端口当然永远没人听）。
ovr_pid() {
    for p in $(su -c "pidof app_process64 app_process 2>/dev/null" 2>/dev/null); do
        c=$(su -c "tr '\0' ' ' < /proc/$p/cmdline 2>/dev/null" 2>/dev/null)
        case "$c" in *com.esp.ScOverlay*) echo "$p"; return 0;; esac
    done
    return 1
}

OVR=$(ovr_pid 2>/dev/null | head -n1); OVR=${OVR:-}
if [ -n "$OVR" ]; then
    echo "[5/5] ScOverlay 已在跑: pid=$OVR"
else
    su -c "setsid nohup /system/bin/app_process64 -Djava.class.path=$TMP/scoverlay.dex -Dsco.conf=$LOGD/espd.conf /system/bin com.esp.ScOverlay > $LOGD/scoverlay.log 2>&1 </dev/null &"
    sleep 4
    OVR=$(ovr_pid 2>/dev/null | head -n1); OVR=${OVR:-}
    if [ -n "$OVR" ]; then
        echo "[5/5] ScOverlay 启动: pid=$OVR"
        # F4: 验证 UDP 监听（端口从 conf 读，不硬编码；socket 绑 127.0.0.1 属 IPv4，
        #     同时查 /proc/net/udp 与 udp6，避免误判）
        UDP_PORT=$(grep -m1 '^port=' $LOGD/espd.conf 2>/dev/null | cut -d= -f2 | tr -d '\r\n ')
        [ -z "$UDP_PORT" ] && UDP_PORT=29000
        PH=$(printf '%04X' "$UDP_PORT")
        UDP4=$(grep -ci ":$PH " /proc/net/udp  2>/dev/null || echo 0)
        UDP6=$(grep -ci ":$PH " /proc/net/udp6 2>/dev/null || echo 0)
        if [ "$UDP4" -gt 0 ] || [ "$UDP6" -gt 0 ]; then
            echo "      UDP $UDP_PORT 监听 ✓ (udp=$UDP4 udp6=$UDP6)"
        else
            echo "      ⚠ UDP $UDP_PORT 未监听"
        fi
    else
        echo "✗ ScOverlay 没起来"; su -c "tail -n8 $LOGD/scoverlay.log"
        exit 1
    fi
fi

# ---------- 状态 ----------
echo ""
echo "===== 状态 ====="
su -c "cat $LOGD/status.json 2>/dev/null" | sed 's/^/  /'
echo "  overlay 日志:"; su -c "tail -n3 $LOGD/scoverlay.log 2>/dev/null" | sed 's/^/    /'
# 包名从 espd.conf 读（与 corlos17-adapt 分支保持一致，不硬编码火影）
PKG=$(grep -m1 '^pkg=' $LOGD/espd.conf 2>/dev/null | cut -d= -f2 | tr -d '\r\n ')
[ -z "$PKG" ] && PKG=com.corlos17.game
GAME=$(su -c "pidof $PKG 2>/dev/null" | awk '{print $1}' | tr -d '\r')
[ -n "$GAME" ] && echo "  游戏($PKG): pid=$GAME" || echo "  游戏($PKG)未运行 —— 开游戏后自动接管"
echo ""
echo "完成。无 APK、无包名、无权限声明。停止：sh ~/espd-all.sh stop"
