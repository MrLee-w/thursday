#!/bin/sh
# 从种子播一个新住处：scripts/new-being.sh [目标目录，默认 ./being]
# 已经存在的文件不覆盖。之后在住处里跑 body/bootstrap.sh。
set -e
REPO=$(cd "$(dirname "$0")/.." && pwd)
DEST=${1:-$REPO/being}
mkdir -p "$DEST"
rsync -a --ignore-existing "$REPO/seed/being/" "$DEST/"
chmod +x "$DEST/body/bin/thursday" "$DEST/body/bootstrap.sh"
"$DEST/body/bin/thursday" init
echo "下一步：cd $DEST && body/bootstrap.sh"
