#!/usr/bin/env bash
# 装宪法和守卫（root）。部署脚本会调用；改了 constitution.md 之后，主人再跑一次：
#   sudo RUN_USER=thursday BEING=/home/thursday/thursday/being bash deploy/guard/install.sh
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "要用 root 运行" >&2; exit 1; }
RUN_USER=${RUN_USER:-thursday}
BEING=${BEING:?要给 BEING=住处路径}
SRC=$(cd "$(dirname "$0")" && pwd)
ETC=/etc/thursday
LIB=/var/lib/thursday-guard

[ -d "$ETC" ] && chattr -R -i "$ETC" 2>/dev/null || true
mkdir -p "$ETC/opencode/plugins" "$LIB"
install -m 644 "$SRC/constitution.md" "$ETC/constitution.md"
install -m 644 "$SRC/opencode/plugins/thursday-guard.js" "$ETC/opencode/plugins/thursday-guard.js"
printf 'RUN_USER=%s\nBEING=%s\n' "$RUN_USER" "$BEING" > "$ETC/guard.conf"
# opencode 启动时要往配置目录写这个文件，目录锁死后写不进就直接退出；预先放好，它就不再写
printf 'node_modules\npackage.json\npackage-lock.json\nbun.lock\n.gitignore' > "$ETC/opencode/.gitignore"
chown -R root:root "$ETC" "$LIB"
chmod 755 "$ETC" "$ETC/opencode" "$ETC/opencode/plugins" "$LIB"
python3 - "$ETC" "$LIB" <<'EOF'
import hashlib, json, sys
from pathlib import Path
etc, lib = Path(sys.argv[1]), Path(sys.argv[2])
files = [etc / "constitution.md", etc / "opencode/plugins/thursday-guard.js"]
(lib / "sha256.json").write_text(json.dumps({str(f): hashlib.sha256(f.read_bytes()).hexdigest() for f in files}, indent=2))
EOF
if ! chattr -R +i "$ETC" 2>/dev/null; then
  echo "提示：这个文件系统不支持 chattr +i，宪法只靠 root 属主保护（巡检会一直报这一条）" >&2
fi

install -m 755 "$SRC/guard.py" /usr/local/sbin/thursday-guard
echo "*/5 * * * * root /usr/local/sbin/thursday-guard >> /var/log/thursday-guard.log 2>&1" > /etc/cron.d/thursday-guard
chmod 644 /etc/cron.d/thursday-guard
echo "宪法和守卫已装，巡检每 5 分钟一次（日志 /var/log/thursday-guard.log）。主脑重启后才会带上插件。"
