#!/bin/sh
# 在一台机器上给住处装好运行环境：Python 依赖 + 引擎（opencode）。可重复运行。
# 装完之后：Linux 上 `thursday systemd install && thursday cron install`；Mac 上 `thursday up` 再另开终端 `thursday feishu`。
set -e
BEING=$(cd "$(dirname "$0")/.." && pwd)
cd "$BEING"
for c in python3 tmux git crontab; do command -v $c >/dev/null || { echo "缺 $c"; exit 1; }; done
if [ ! -x .venv/bin/python ]; then
  if ! python3 -c "import ensurepip" 2>/dev/null; then
    echo "缺 ensurepip：Debian/Ubuntu 请 apt install python3-venv python$(python3 -c "import sys; print(f'{sys.version_info.major}.{sys.version_info.minor}')")-venv"
    exit 1
  fi
  python3 -m venv .venv
fi
.venv/bin/pip install -q --upgrade pip
.venv/bin/pip install -q -r body/requirements.txt
if ! command -v opencode >/dev/null && [ ! -x "$HOME/.opencode/bin/opencode" ] && [ ! -x .tools/node_modules/.bin/opencode ]; then
  if command -v npm >/dev/null; then npm i -s --prefix .tools opencode-ai@latest
  else curl -fsSL https://opencode.ai/install | bash; fi
fi
chmod +x body/bin/thursday
body/bin/thursday build
body/bin/thursday check
