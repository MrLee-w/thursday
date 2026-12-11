#!/usr/bin/env bash
# 在 Mac 上运行：把运维脚本传到 VPS 并打开它。
#
#   scripts/to-vps.sh root@1.2.3.4           # 只传脚本并打开菜单（全新部署、日常运维都用这个）
#   scripts/to-vps.sh root@1.2.3.4 --move    # 搬家：停掉本机 Thursday，把住处拷过去，再在 VPS 上部署
#   scripts/to-vps.sh root@新VPS --move-from root@旧VPS   # VPS 之间搬家（住处经这台 Mac 中转）
set -euo pipefail
cd "$(dirname "$0")/.."
HOST=${1:?用法：scripts/to-vps.sh root@VPS地址 [--move | --move-from root@旧VPS]}
MODE=${2:-}
DEST=/home/thursday/thursday
REMOTE_SCRIPT=/root/deploy.sh
EXCLUDES=(--exclude state/ --exclude .venv/ --exclude .tools/ --exclude .env --exclude __pycache__)

scp -q deploy/deploy.sh "$HOST:$REMOTE_SCRIPT"
echo "运维脚本已传到 $HOST:$REMOTE_SCRIPT"

if [ "$MODE" = --move-from ]; then
  OLD=${3:?要给旧 VPS 地址，如 root@旧VPS}
  scp -q deploy/deploy.sh "$OLD:$REMOTE_SCRIPT"
  ssh -t "$OLD" "bash $REMOTE_SCRIPT stop"
  TMP=$(mktemp -d)
  trap 'rm -rf "$TMP"' EXIT
  rsync -a "${EXCLUDES[@]}" "$OLD:$DEST/being/" "$TMP/being/"
  ssh "$HOST" "mkdir -p $DEST"
  rsync -a "$TMP/being/" "$HOST:$DEST/being/"
  echo "住处已从 $OLD 搬到 $HOST（密钥没拷，部署时现场输入）。"
  ssh -t "$HOST" "bash $REMOTE_SCRIPT deploy"
  exit
fi

if [ "$MODE" = --move ]; then
  read -rp "搬家会停掉本机的 Thursday（同一个飞书应用只能有一个长连接）。继续？[y/N] " ok
  [[ "$ok" =~ ^[Yy] ]] || exit 0
  being/body/bin/thursday down
  ssh "$HOST" "mkdir -p $DEST"
  rsync -a "${EXCLUDES[@]}" being/ "$HOST:$DEST/being/"
  echo "住处已拷过去（密钥没拷，部署时现场输入）。"
  exec ssh -t "$HOST" "bash $REMOTE_SCRIPT deploy"
fi

# 同一个飞书应用同时有两条长连接，消息会随机落到其中一个，两边各回各的
if [ -x being/body/bin/thursday ] && { tmux has-session -t thursday 2>/dev/null \
     || pgrep -f "body.cli feishu" >/dev/null || crontab -l 2>/dev/null | grep -q "# thursday"; }; then
  echo
  echo "注意：这台 Mac 上的 Thursday 还在运行（主脑、飞书守护进程或生物钟）。"
  echo "它和 VPS 用同一个飞书应用时，消息会随机落到其中一边，回复会错乱。"
  read -rp "现在停掉本机的（导出会话、卸生物钟、停进程；住处和记忆不动）？[Y/n] " ok
  if [[ ! "$ok" =~ ^[Nn] ]]; then being/body/bin/thursday down; fi
fi

exec ssh -t "$HOST" "bash $REMOTE_SCRIPT"
