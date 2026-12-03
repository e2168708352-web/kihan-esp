#!/system/bin/sh
# ============================================================================
# probe-corlos17.sh — corlos17 适配：真机自动探测脚本
#
# 作用：在已 root 的设备上，自动找出 corlos17 的包名/进程，并用 espd 的
#       scan 模式探测 il2cpp 类与字段，把结果汇总成可直接填入 espd.conf 的片段。
#
# 用法（Windows 下必须走脚本文件，不能内联 su -c '...'）：
#   adb push tools\probe-corlos17.sh /data/local/tmp/
#   adb shell 'su -c "sh /data/local/tmp/probe-corlos17.sh"'
#
# 产物：/data/local/tmp/.esp/corlos17-probe.txt （探测报告）
# ============================================================================

DIR=/data/local/tmp/.esp
MOD=/data/adb/modules/esp_local
BIN=$MOD/bin/espd-arm64
[ -x "$BIN" ] || BIN=$DIR/bin/espd-arm64
# 刷入的二进制不一定带执行位，先补一次再判断
[ -f "$BIN" ] && [ ! -x "$BIN" ] && chmod 755 "$BIN" 2>/dev/null
OUT=$DIR/corlos17-probe.txt
CONF=$DIR/espd.conf

mkdir -p "$DIR" 2>/dev/null
: > "$OUT"
say() { echo "$*" | tee -a "$OUT" 2>/dev/null; }

say "==== corlos17 probe $(date '+%F %T') ===="
say "ctx=$(cat /proc/self/attr/current 2>/dev/null | tr -d '\0') uid=$(id -u)"
[ -x "$BIN" ] || { say "!! 找不到 espd-arm64，请先刷模块或编译"; exit 1; }

# ---------- 1. 找包名 ----------
say ""
say "[1] 定位 corlos17 包名"
PKG=$(grep -m1 '^pkg=' "$CONF" 2>/dev/null | cut -d= -f2-)
if [ -n "$PKG" ] && pidof "$PKG" >/dev/null 2>&1; then
  say "    配置里的包名已在运行: $PKG (pid=$(pidof $PKG))"
else
  say "    配置包名未运行，尝试从已安装第三方包里按关键字匹配 corlos / game / seventeen ..."
  FOUND=""
  for p in $(pm list packages -3 2>/dev/null | sed 's/^package://'); do
    case "$p" in
      *corlos*|*corlo*|*seventeen*|*c17*) FOUND="$FOUND $p" ;;
    esac
  done
  if [ -n "$FOUND" ]; then
    say "    候选包:$FOUND"
    say "    ★ 从中挑出真正在玩的那个，写进 espd.conf 的 pkg= 行"
  else
    say "    !! 没匹配到。请手动在游戏里时执行："
    say "       dumpsys activity activities | grep mResumedActivity"
    say "       或： adb shell 'pm list packages -3' 找可疑包名"
  fi
fi

# 若已拿到可运行包名，做一次 probe
if [ -n "$PKG" ] && pidof "$PKG" >/dev/null 2>&1; then
  say ""
  say "[2] probe $PKG"
  "$BIN" probe --pkg "$PKG" --dir "$DIR" 2>&1 | tee -a "$OUT"
fi

# ---------- 2. 扫描候选类 ----------
say ""
say "[3] 扫描 il2cpp 类（依次尝试常见 PVP/玩家状态类）"
say "    说明：corlos17 若是 Unity il2cpp，类名未必叫 PVPStatis。"
say "    下面按常见命名逐个 scan；命中的会打印字段+偏移。"
CLASSES="PVPStatis PVPState PlayerState CharacterState BattleStat PvPManager PlayerCtrl CharacterCtrl Actor"
for c in $CLASSES; do
  say "---- scan $c (ns=Assembly-CSharp) ----"
  "$BIN" scan "$c" Assembly-CSharp --pkg "$PKG" --dir "$DIR" 2>&1 | tee -a "$OUT" | head -40
done

# ---------- 3. Unity 标准类 ----------
say ""
say "[4] Unity 标准类（相机/变换，一般固定）"
for c in Camera Transform; do
  say "---- scan $c (ns=UnityEngine) ----"
  "$BIN" scan "$c" UnityEngine --pkg "$PKG" --dir "$DIR" 2>&1 | tee -a "$OUT" | head -30
done

say ""
say "==== 完成。报告: $OUT ===="
say "下一步：把命中类的 ns/类名/字段名按 [docs/CORLOS17.md] 填进 espd.conf，"
say "        然后重启 supervisor（espd_boot.sh），开游戏验证 → 看 status.json 的 pvp=1。"
