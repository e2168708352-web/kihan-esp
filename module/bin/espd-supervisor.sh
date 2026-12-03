#!/system/bin/sh
# ============================================================================
# espd-supervisor.sh — espd 的守护外壳
#
# 单例机制：PID 文件 + /proc 校验（不依赖 flock，Android toybox 的 flock
# 在 shell 里行为不一致，实测会报 Bad file descriptor）。
#   启动时读 supervisor.pid，若该 PID 仍存活且 cmdline 含本脚本名 → 退出。
#
# 由 service.d/97_espd.sh 或 espd_boot.sh 以 nohup 拉起，全程 u:r:ksu:s0。
# ============================================================================

MOD=${1:-/data/adb/modules/esp_local}
DIR=/data/local/tmp/.esp
LOG=$DIR/espd.log
BIN=$MOD/bin/espd-arm64
# 模块目录被清理时，回退到 espd_boot.sh 同步出来的副本
# （否则 espd_boot 里那句「同步到 /data/local/tmp/.esp/bin 防清理」是空话）
[ -x "$BIN" ] || BIN=$DIR/bin/espd-arm64
CONF=$MOD/bin/espd.conf
PIDF=$DIR/supervisor.pid

# corlos17 适配：包名不再硬编码，统一从 espd.conf 读取。
# 配置由 supervisor 拷到 $DIR/espd.conf 后，daemon 与这里读的是同一份。
conf_get() {
  f="$1"; k="$2"; d="$3"
  [ -f "$f" ] || { echo "$d"; return; }
  v=$(grep -m1 "^${k}=" "$f" 2>/dev/null | cut -d= -f2- | tr -d ' \r\n')
  [ -n "$v" ] && echo "$v" || echo "$d"
}
RCONF=$DIR/espd.conf
[ -f "$RCONF" ] || RCONF=$CONF
GAME=$(conf_get "$RCONF" pkg "com.corlos17.game")
OVERLAY=$(conf_get "$RCONF" overlay_pkg "com.sys.deskhelper")
SVC=$OVERLAY/com.lcs.esp.OverlayService

mkdir -p "$DIR" 2>/dev/null

log() {
  echo "$(date '+%m-%d %H:%M:%S') $*" >> "$LOG" 2>/dev/null
}

rotate() {
  SZ=$(wc -c < "$LOG" 2>/dev/null || echo 0)
  if [ "$SZ" -gt 262144 ] 2>/dev/null; then
    tail -n 200 "$LOG" > "$LOG.tmp" 2>/dev/null && mv -f "$LOG.tmp" "$LOG"
  fi
}

# ---------- 单例：PID 文件 + /proc 校验 ----------
is_sup_alive() {
  [ -f "$PIDF" ] || return 1
  p=$(cat "$PIDF" 2>/dev/null | tr -d ' \n')
  [ -n "$p" ] || return 1
  [ -d "/proc/$p" ] || return 1
  c=$(tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null)
  case "$c" in
    *espd-supervisor.sh*|*/bin/supervisor.sh*) return 0 ;;
    *) return 1 ;;
  esac
}

if is_sup_alive; then
  log "supervisor: already running pid=$(cat $PIDF), exit"
  exit 0
fi

# 抢占地写入自己的 PID（$$ 是当前 shell）
echo $$ > "$PIDF"
# 再校验一次，防止并发写覆盖
sleep 0.3
if [ "$(cat "$PIDF" 2>/dev/null | tr -d ' \n')" != "$$" ]; then
  log "supervisor: lost pid race, exit"
  exit 0
fi

log "=== supervisor start pid=$$ mod=$MOD"
log "ctx=$(cat /proc/self/attr/current 2>/dev/null) uid=$(id -u)"
# 模块 zip 里的二进制未必带执行位：先补，再判断。
# 以前直接 `[ -x ] || FATAL` 会让「刷模块后开游戏没反应」变成一句无解日志。
[ -f "$BIN" ] || { log "FATAL: $BIN 不存在"; exit 1; }
[ -x "$BIN" ] || chmod 755 "$BIN" 2>/dev/null
[ -x "$BIN" ] || { log "FATAL: $BIN 无法置为可执行"; exit 1; }

# ---------- 配置：首次写入，已存在不覆盖 ----------
if [ ! -f "$DIR/espd.conf" ] && [ -f "$CONF" ]; then
  cp -f "$CONF" "$DIR/espd.conf"
  chmod 644 "$DIR/espd.conf"
  log "wrote espd.conf"
fi

# ---------- 后台拉起工具 ----------
# App 通过 su -c 调用本脚本时，su 会话结束会连带回收子进程；
# setsid 让子进程成为独立会话首进程（父进程变 init），nohup 只是兜底。
spawn_bg() {
  if command -v setsid >/dev/null 2>&1; then
    setsid "$@" </dev/null >/dev/null 2>&1 &
  else
    nohup "$@" </dev/null >/dev/null 2>&1 &
  fi
}

# ---------- 悬浮窗：ScOverlay 优先，legacy APK 仅兜底 ----------
# 当前方案是 SurfaceControl（无 APK / 无包名 / 无权限声明）。
# 这里必须能自己把 ScOverlay 拉起来，否则「刷模块 + service.d 自启」这条路
# 只有 daemon 在跑、没人画线，用户还得手工执行 espd-all.sh。
DEX=$DIR/scoverlay.dex
[ -f "$DEX" ] || DEX=$MOD/bin/scoverlay.dex
SW=$MOD/bin/scoverlay-watch.sh

if [ -f "$DEX" ]; then
  log "overlay: surfacecontrol ($DEX)"
  if [ -f "$SW" ]; then
    chmod 755 "$SW" 2>/dev/null
    spawn_bg sh "$SW" "$MOD"
    log "scoverlay-watch started"
  else
    log "WARN: 缺少 $SW —— ScOverlay 不会自启"
  fi
else
  # 旧 APK 方案（仅兼容历史部署，评分 3/10，新设备不要走这条）
  if [ -f "$MOD/esp/esp.apk" ]; then
    if ! pm list packages 2>/dev/null | grep -q "package:$OVERLAY"; then
      i=0
      while [ $i -lt 5 ]; do
        log "install legacy overlay try=$i"
        if pm install -r -g "$MOD/esp/esp.apk" >>"$LOG" 2>&1; then break; fi
        i=$((i+1))
        sleep 10
      done
    fi
    DW=$MOD/bin/desk-watch.sh
    if [ -f "$DW" ]; then
      chmod 755 "$DW" 2>/dev/null
      spawn_bg sh "$DW"
      log "legacy desk-watch started"
    fi
  else
    log "WARN: 既无 scoverlay.dex 也无 esp.apk —— 只起 daemon，没有悬浮窗"
  fi
fi

# ---------- 主循环 ----------
trap 'rm -f "$PIDF"; exit 0' INT TERM

fails=0
last=0
while true; do
  # 已有 daemon（上一次 supervisor 被 kill -9 后残留）→ 只监控，不抢锁重启。
  # 抢锁重启会让 daemon 退出码 11、nap 一路涨到 60s，日志刷无用行。
  if pidof espd-arm64 >/dev/null 2>&1; then
    sleep 10
    continue
  fi

  rotate

  "$BIN" daemon --dir "$DIR" --pkg "$GAME"
  rc=$?

  now=$(date +%s)
  if [ $((now - last)) -lt 30 ]; then
    fails=$((fails+1))
  else
    fails=0
  fi
  last=$now

  case $fails in
    0|1) nap=5 ;;
    2)   nap=15 ;;
    *)   nap=60 ;;
  esac
  log "espd exit rc=$rc fails=$fails nap=${nap}s"
  sleep $nap
done
