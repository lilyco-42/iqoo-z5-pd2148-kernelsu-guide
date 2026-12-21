#!/data/data/com.termux/files/usr/bin/bash
export PREFIX=/data/data/com.termux/files/usr
export HOME=/data/data/com.termux/files/home
export PATH="$PREFIX/bin:$PATH"
export TMPDIR="$PREFIX/tmp"
export LD_LIBRARY_PATH="$PREFIX/lib"
LOG="$HOME/reroot.log"
mkdir -p "$TMPDIR"
log() { printf '%s %s\n' "$(date '+%m-%d %H:%M:%S')" "$*" >> "$LOG"; }
LOCK="$HOME/.reroot.lock"
if ! mkdir "$LOCK" 2>/dev/null; then
  if [ -f "$LOCK/pid" ] && kill -0 "$(cat "$LOCK/pid")" 2>/dev/null; then
    echo "另一个重获 root 任务正在运行，跳过"
    exit 0
  fi
  rm -rf "$LOCK"
  mkdir "$LOCK" 2>/dev/null || exit 0
fi
echo $$ > "$LOCK/pid"
trap 'rm -rf "$LOCK" 2>/dev/null' EXIT INT TERM
printf '==== %s start\n' "$(date '+%F %T')" >> "$LOG"
ADB="$PREFIX/bin/adb"
"$ADB" start-server >/dev/null 2>&1
ok=0
for i in $(seq 1 45); do
  "$ADB" connect 127.0.0.1:5555 >>"$LOG" 2>&1
  if "$ADB" -s 127.0.0.1:5555 shell true >/dev/null 2>&1; then ok=1; break; fi
  sleep 2
done
if [ "$ok" != "1" ]; then
  log "adb tcp not ready"
  echo "ADB 127.0.0.1:5555 未就绪"
  exit 1
fi
if "$ADB" -s 127.0.0.1:5555 shell '[ -e /sys/module/kernelsu ]' >/dev/null 2>&1; then
  log "kernelsu already loaded"
  echo "KernelSU 已加载，无需重跑"
  exit 0
fi
for attempt in 1 2; do
  log "attempt $attempt"
  "$ADB" -s 127.0.0.1:5555 shell '/data/local/tmp/ghostlock54 -f' >>"$LOG" 2>&1
  rc=$?
  sleep 2
  if "$ADB" -s 127.0.0.1:5555 shell '[ -e /sys/module/kernelsu ]' >/dev/null 2>&1; then
    log "success attempt $attempt"
    "$ADB" -s 127.0.0.1:5555 shell 'am force-stop me.weishu.kernelsu' >/dev/null 2>&1
    if ! "$ADB" -s 127.0.0.1:5555 shell 'su -c "pidof vectord >/dev/null 2>&1"' >/dev/null 2>&1; then
      log "starting soft-reboot for NeoZygisk + Vector"
      "$ADB" -s 127.0.0.1:5555 shell 'su -c "killall -9 zygisk-ptrace64 zygiskd64 vectord 2>/dev/null || true; sleep 1; nohup /data/adb/ksud soft-reboot >/dev/null 2>&1 &"' >/dev/null 2>&1
    fi
    echo "KernelSU 临时 root 已就绪，请打开 KernelSU 管理器授权应用"
    exit 0
  fi
  log "attempt $attempt failed rc=$rc"
  for j in $(seq 1 20); do
    "$ADB" connect 127.0.0.1:5555 >>"$LOG" 2>&1
    if "$ADB" -s 127.0.0.1:5555 shell true >/dev/null 2>&1; then break; fi
    sleep 2
  done
done
log "all attempts failed"
echo "重获 root 失败，请查看 $LOG"
exit 1
