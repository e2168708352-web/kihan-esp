#!/system/bin/sh
# scoverlay-watch.sh — ScOverlay（SurfaceControl 悬浮窗）按需生命周期
#
# 为什么需要它：
#   supervisor 只守护 espd daemon。悬浮窗是另一个进程（app_process64），
#   没有任何东西负责「游戏开了要有人画线、游戏退了别再挂着图层」。
#   模块自启路径（service.d）以前只起 daemon，悬浮窗得手工 espd-all.sh，
#   这就是「刷完模块开游戏没线」的根因。
#
# 不变量（每 CHECK_S 校验一次，动作带节流）：
#   游戏在 + overlay 不在 → 起 app_process + scoverlay.dex
#   游戏不在 + overlay 在 → 摘掉 overlay 进程（图层随之销毁）
#
# 第二条约同时落实了 docs/HARDENING.md 的「只在游戏前台建窗，退出销毁」压法：
# 没有常驻图层、没有常驻 app_process 进程，非对局期间暴露面归零。
#
# 判活必须看 cmdline，不能只看 pidof app_process64：
#   系统自己也有 app_process64 进程（如 com.android.commands.*），
#   只比进程名会永远认为「已经起了」，一次都不启动。
set -u

MOD=${1:-/data/adb/modules/esp_local}
DIR=/data/local/tmp/.esp
PIDF=$DIR/scoverlay-watch.pid
LOG=$DIR/espd.log
CHECK_S=5
START_GAP=10      # 两次启动尝试的最小间隔（秒）
STOP_GAP=10

conf_get() {
  f="$1"; k="$2"; d="$3"
  [ -f "$f" ] || { echo "$d"; return; }
  v=$(grep -m1 "^${k}=" "$f" 2>/dev/null | cut -d= -f2- | tr -d ' \r\n')
  [ -n "$v" ] && echo "$v" || echo "$d"
}

CONF=$DIR/espd.conf
[ -f "$CONF" ] || CONF=$MOD/bin/espd.conf
GAME=$(conf_get "$CONF" pkg "com.corlos17.game")

DEX=$DIR/scoverlay.dex
[ -f "$DEX" ] || DEX=$MOD/bin/scoverlay.dex

APPP=/system/bin/app_process64
[ -x "$APPP" ] || APPP=/system/bin/app_process

mkdir -p "$DIR" 2>/dev/null

log() { echo "$(date '+%m-%d %H:%M:%S') scoverlay-watch: $*" >> "$LOG" 2>/dev/null; }

# ---------- 单例：PID 文件 + /proc 校验（sh 脚本不能用 pidof -x） ----------
[ -f "$PIDF" ] && {
  p=$(cat "$PIDF" 2>/dev/null | tr -d ' \n')
  if [ -n "$p" ] && [ -d "/proc/$p" ]; then
    c=$(tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null)
    case "$c" in *scoverlay-watch.sh*) exit 0;; esac
  fi
}
echo $$ > "$PIDF"
trap 'rm -f "$PIDF"; exit 0' INT TERM

# ---------- overlay 存活判定 ----------
is_overlay_pid() {
  [ -r "/proc/$1/cmdline" ] || return 1
  c=$(tr '\0' ' ' < "/proc/$1/cmdline" 2>/dev/null)
  case "$c" in *com.esp.ScOverlay*) return 0;; esac
  return 1
}

overlay_pid() {
  # 先用进程名把候选缩到 0~2 个，再逐个校验 cmdline。
  # 直接遍历 /proc/[0-9]* 每 5s 要读近千个 cmdline，在手机上纯属浪费 IO。
  for pid in $(pidof app_process64 app_process 2>/dev/null); do
    if is_overlay_pid "$pid"; then echo "$pid"; return 0; fi
  done
  return 1
}

start_overlay() {
  if [ ! -f "$DEX" ]; then
    log "no scoverlay.dex ($DEX), cannot start"
    return 1
  fi
  if command -v setsid >/dev/null 2>&1; then
    setsid "$APPP" -Djava.class.path="$DEX" -Dsco.conf="$CONF" \
      /system/bin com.esp.ScOverlay >>"$LOG" 2>&1 </dev/null &
  else
    nohup "$APPP" -Djava.class.path="$DEX" -Dsco.conf="$CONF" \
      /system/bin com.esp.ScOverlay >>"$LOG" 2>&1 </dev/null &
  fi
  sleep 2
  if overlay_pid >/dev/null 2>&1; then return 0; fi
  return 1
}

stop_overlay() {
  pid=$1
  kill -TERM "$pid" 2>/dev/null
  i=0
  while [ $i -lt 6 ]; do
    [ -d "/proc/$pid" ] || return 0
    i=$((i+1))
    sleep 0.5
  done
  # app_process 对 TERM 不一定有处理，再补一刀
  kill -9 "$pid" 2>/dev/null
  sleep 0.3
  [ -d "/proc/$pid" ] && return 1
  return 0
}

LAST_START=0
LAST_STOP=0
log "start pid=$$ pkg=$GAME dex=$DEX app=$APPP"

while true; do
  NOW=$(date +%s)
  GAME_ON=0
  pidof "$GAME" >/dev/null 2>&1 && GAME_ON=1

  OP=$(overlay_pid)
  HAVE=0
  [ -n "${OP:-}" ] && HAVE=1

  if [ "$GAME_ON" = "1" ] && [ "$HAVE" = "0" ] && [ $((NOW - LAST_START)) -ge $START_GAP ]; then
    LAST_START=$NOW
    if start_overlay; then
      log "game on -> overlay started pid=$(overlay_pid)"
    else
      log "game on -> overlay start FAILED (看 $LOG 里 [ScOverlay] 行)"
    fi
  elif [ "$GAME_ON" = "0" ] && [ "$HAVE" = "1" ] && [ $((NOW - LAST_STOP)) -ge $STOP_GAP ]; then
    LAST_STOP=$NOW
    if stop_overlay "$OP"; then
      log "game off -> overlay stopped (was pid=$OP)"
    else
      log "game off -> overlay stop FAILED pid=$OP"
    fi
  fi

  sleep $CHECK_S
done
