#!/bin/sh
# 在一台机器上给住处装好运行环境：Python 依赖 + 引擎（opencode）。可重复运行。
# 以 "==> " 开头的输出行是阶段名，部署脚本靠它显示进度。
# 装完之后：Linux 上 `thursday systemd install && thursday cron install`；Mac 上 `thursday up` 再另开终端 `thursday feishu`。
set -e
BEING=$(cd "$(dirname "$0")/.." && pwd)
cd "$BEING"
for c in python3 tmux git crontab; do command -v $c >/dev/null || { echo "缺 $c"; exit 1; }; done
[ -x .venv/bin/pip ] || rm -rf .venv
if [ ! -x .venv/bin/python ]; then
  if ! python3 -c "import ensurepip" 2>/dev/null; then
    echo "缺 ensurepip：Debian/Ubuntu 请 apt install python3-venv python$(python3 -c "import sys; print(f'{sys.version_info.major}.{sys.version_info.minor}')")-venv"
    exit 1
  fi
  echo "==> 创建 Python 虚拟环境"
  python3 -m venv .venv
fi
# 默认源连不上或太慢（比如国内机器）就换镜像；也可以事先用 PIP_MIRROR / NPM_REGISTRY 指定
PIP_MIRROR=${PIP_MIRROR:-https://pypi.tuna.tsinghua.edu.cn/simple}
# opencode 固定版本：验证过才改这里（改了之后部署会自动换上）；设成 latest 就装最新版
OPENCODE_VERSION=${OPENCODE_VERSION:-1.19.6}
OC="$HOME/.opencode/bin/opencode"
pip_install() {
  .venv/bin/pip install -q --disable-pip-version-check --timeout 20 --retries 1 "$@" && return 0
  echo "默认 PyPI 装不上，改用镜像 $PIP_MIRROR"
  .venv/bin/pip install -q --disable-pip-version-check --timeout 30 -i "$PIP_MIRROR" "$@"
}

oc_platform() {
  os=$(uname -s | tr 'A-Z' 'a-z')
  case "$(uname -m)" in x86_64|amd64) arch=x64 ;; aarch64|arm64) arch=arm64 ;; *) return 1 ;; esac
  p="$os-$arch"
  if [ "$os" = linux ] && [ "$arch" = x64 ] && ! grep -qw avx2 /proc/cpuinfo 2>/dev/null; then p="$p-baseline"; fi
  if [ "$os" = linux ] && ls /lib/ld-musl-* >/dev/null 2>&1; then p="$p-musl"; fi
  echo "$p"
}

# 不走 GitHub：直接从 npm 源下 opencode 的平台二进制包（官方安装脚本要访问 GitHub API，国内常失败）
install_opencode() {
  pkg="opencode-$(oc_platform)" || { echo "不支持的 CPU 架构 $(uname -m)"; return 1; }
  regs="https://registry.npmjs.org https://registry.npmmirror.com"
  t=$(curl -o /dev/null -s -w '%{time_total}' --max-time 6 https://registry.npmjs.org/ || echo 99)
  if awk "BEGIN{exit !($t > 2)}"; then regs="https://registry.npmmirror.com https://registry.npmjs.org"; fi
  for reg in ${NPM_REGISTRY:-} $regs; do
    ver=$(curl -fsSL --max-time 15 "$reg/$pkg/$OPENCODE_VERSION" | python3 -c 'import json,sys; print(json.load(sys.stdin)["version"])' 2>/dev/null) || continue
    echo "从 $reg 下载 $pkg@${ver}（约 80MB）"
    tmp=$(mktemp -d)
    if curl -fL --connect-timeout 15 --speed-limit 20000 --speed-time 30 --progress-bar -o "$tmp/oc.tgz" "$reg/$pkg/-/$pkg-$ver.tgz" \
       && tar xzf "$tmp/oc.tgz" -C "$tmp" && mkdir -p "$HOME/.opencode/bin" \
       && install -m 755 "$tmp/package/bin/opencode" "$OC.new" && mv -f "$OC.new" "$OC" \
       && "$OC" --version >/dev/null 2>&1; then
      rm -rf "$tmp"
      echo "opencode $ver 装好了"
      return 0
    fi
    rm -rf "$tmp"
    echo "$reg 下载失败，换下一个源"
  done
  echo "npm 源都下不下来，试官方安装脚本"
  if [ "$OPENCODE_VERSION" = latest ]; then curl -fsSL --max-time 30 https://opencode.ai/install | bash
  else curl -fsSL --max-time 30 https://opencode.ai/install | bash -s -- --version "$OPENCODE_VERSION"; fi
}

oc_version() { "$1" --version 2>/dev/null | tail -n 1 | tr -d '[:space:]v'; }

echo "==> 安装 Python 依赖"
pip_install -r body/requirements.txt
if [ -x "$OC" ]; then
  have=$(oc_version "$OC")
  if [ "$OPENCODE_VERSION" != latest ] && [ "$have" != "$OPENCODE_VERSION" ]; then
    echo "==> 安装 opencode 引擎 ${OPENCODE_VERSION}（现在是 ${have:-未知}）"
    install_opencode
  fi
elif [ -x .tools/node_modules/.bin/opencode ] || command -v opencode >/dev/null; then
  other=$(command -v opencode || echo .tools/node_modules/.bin/opencode)
  have=$(oc_version "$other")
  if [ "$OPENCODE_VERSION" != latest ] && [ "$have" != "$OPENCODE_VERSION" ]; then
    echo "==> 安装 opencode 引擎 ${OPENCODE_VERSION}（$other 是 ${have:-未知}，不动它）"
    install_opencode
  fi
else
  echo "==> 安装 opencode 引擎 $OPENCODE_VERSION"
  install_opencode
fi
chmod +x body/bin/thursday
echo "==> 生成必读页"
body/bin/thursday build
echo "==> 冒烟测试"
body/bin/thursday check
