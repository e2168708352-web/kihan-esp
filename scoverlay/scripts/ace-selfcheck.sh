#!/system/bin/sh
# ace-selfcheck.sh — ACE 对抗自查表（每次使用前跑一次）
#
# 用法：
#   adb shell "su -c 'sh /data/local/tmp/ace-selfcheck.sh'"
#
# 检查 5 项：官方包 / 无注入 / 无 ptrace / 不写游戏目录 / 图层名不可识别
# 输出 PASS / WARN / FAIL

PASS=0; WARN=0; FAIL=0
ok()   { echo "  [PASS] $*"; PASS=$((PASS+1)); }
warn() { echo "  [WARN] $*"; WARN=$((WARN+1)); }
bad()  { echo "  [FAIL] $*"; FAIL=$((FAIL+1)); }

echo "=============================================="
echo " ACE 对抗自查表"
echo " $(date)"
echo "=============================================="

# 包名从 espd.conf 读：脚本会跟着换游戏走，硬编码 com.tencent.KiHan 时
# 换目标后这里所有检查都会「游戏未安装，跳过」，等于自查全绿但其实什么都没查。
CONF=/data/local/tmp/.esp/espd.conf
[ -f "$CONF" ] || CONF=/data/adb/modules/esp_local/bin/espd.conf
GAME=$(grep -m1 '^pkg=' "$CONF" 2>/dev/null | cut -d= -f2- | tr -d ' \r\n')
[ -z "$GAME" ] && GAME=com.corlos17.game
echo " 目标包: $GAME（来源 $CONF）"

PID=$(pidof $GAME 2>/dev/null | awk '{print $1}')

echo ""
echo "--- 1. 游戏是否为官方包 ---"
APK=$(pm path $GAME 2>/dev/null | head -n1 | sed 's/package://')
if [ -z "$APK" ]; then
    warn "游戏未安装，跳过"
else
    echo "  apk=$APK"
    # 检查是否有重打包迹象：目录结构、签名
    if command -v apksigner >/dev/null 2>&1; then
        SIG=$(apksigner verify --print-certs "$APK" 2>/dev/null | head -n3)
        echo "  签名: $SIG"
    fi
    # 关键：检查 APK 是否在正常安装路径
    case "$APK" in
        /data/app/*) ok "安装在标准路径 /data/app/" ;;
        *) bad "APK 路径异常: $APK（可能被重打包）" ;;
    esac
    # 检查是否有 lspatch/npatch 痕迹
    if unzip -l "$APK" 2>/dev/null | grep -qiE 'lspatch|npatch|xposed'; then
        bad "APK 内含 LSPatch/NPatch 痕迹"
    else
        ok "APK 无注入框架痕迹"
    fi
fi

echo ""
echo "--- 2. 游戏进程是否被注入 ---"
if [ -z "$PID" ]; then
    warn "游戏未运行，跳过"
else
    # 检查外来 so
    N=$(su -c "grep -cE 'frida|gum-js|gmain|xposed|lspatch|substrate|libhw\.so' /proc/$PID/maps 2>/dev/null")
    if [ "${N:-0}" -eq 0 ]; then
        ok "maps 无注入框架痕迹"
    else
        bad "maps 发现 $N 条可疑映射"
        su -c "grep -E 'frida|gum-js|xposed|lspatch' /proc/$PID/maps" 2>/dev/null | head -n5 | sed 's/^/      /'
    fi
    # 检查线程名
    TN=$(su -c "ls /proc/$PID/task/ 2>/dev/null | wc -l")
    echo "  线程数: $TN"
fi

echo ""
echo "--- 3. ptrace / TracerPid ---"
if [ -z "$PID" ]; then
    warn "游戏未运行，跳过"
else
    TP=$(su -c "grep TracerPid /proc/$PID/status 2>/dev/null" | awk '{print $2}')
    if [ "$TP" = "0" ]; then
        ok "TracerPid = 0（无调试器附加）"
    else
        bad "TracerPid = $TP（有调试器！）"
    fi
fi

echo ""
echo "--- 4. 游戏目录是否被写 ---"
if [ -d "/data/data/$GAME" ]; then
    W=$(su -c "ls -la /data/data/$GAME/files/ 2>/dev/null | grep -cE '\.dh$|\.esp$|localconfig'")
    if [ "${W:-0}" -eq 0 ]; then
        ok "游戏 files 目录无异常文件"
    else
        bad "发现 $W 个可疑文件（.dh/.esp/localconfig）"
        su -c "ls -la /data/data/$GAME/files/ 2>/dev/null | grep -E '\.dh$|\.esp$|localconfig'" | sed 's/^/      /'
    fi
else
    warn "游戏数据目录不存在"
fi

echo ""
echo "--- 5. 悬浮窗图层名 ---"
N=$(dumpsys SurfaceFlinger --list 2>/dev/null | grep -ci 'esp')
if [ "$N" -eq 0 ]; then
    ok "SurfaceFlinger 里搜不到 esp（图层名已伪装）"
else
    bad "SurfaceFlinger 发现 $N 条含 esp 的图层"
    dumpsys SurfaceFlinger --list 2>/dev/null | grep -i 'esp' | head -n5 | sed 's/^/      /'
fi

echo ""
echo "--- 6. root 暴露面（参考项，不是铁证）---"
M=$(grep -c kernelsu /proc/modules 2>/dev/null)
if [ "${M:-0}" -eq 0 ]; then
    ok "/proc/modules 无 kernelsu"
else
    warn "/proc/modules 有 kernelsu（临时 root 必然产物，软信号）"
fi
if [ -e /system/bin/su ]; then
    warn "/system/bin/su 存在（软信号）"
else
    ok "无 su 二进制"
fi
T=$(getprop ro.build.tags)
[ "$T" = "release-keys" ] && ok "ro.build.tags=release-keys" || warn "ro.build.tags=$T"
D=$(getprop ro.debuggable)
[ "$D" = "0" ] && ok "ro.debuggable=0" || warn "ro.debuggable=$D"

echo ""
echo "=============================================="
echo " 汇总: PASS=$PASS  WARN=$WARN  FAIL=$FAIL"
echo "=============================================="
echo ""
if [ "$FAIL" -gt 0 ]; then
    echo " ⚠ 有 FAIL 项！这是在踩四类铁证，先修掉再用。"
    exit 1
elif [ "$WARN" -gt 0 ]; then
    echo " 有 WARN 项，属于软信号，可接受但要知道。"
    exit 0
else
    echo " 全绿。"
    exit 0
fi
