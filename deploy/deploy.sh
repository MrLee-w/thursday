#!/usr/bin/env bash
# Thursday 运维脚本（Ubuntu / Debian VPS）。部署、更新、配置、查看都从这里进，不用直接动服务器上的文件：
#
#   sudo bash deploy.sh           # 出菜单；直接回车 = 部署 / 更新
#   sudo bash deploy.sh status    # 也可以直接带动作：deploy model keys status say attach logs restart upgrade stop
#
# 第一次运行会问代码仓库，并引导你把本机 SSH 公钥加到 GitHub；飞书凭据和模型也会现场问。
# 仓库信息记在 /etc/thursday-ops.conf（仅 root 可读）。每次更新后，这个脚本会用仓库里的最新版替换自己。
set -euo pipefail
[ "$(id -u)" = 0 ] || exec sudo -E bash "$0" "$@"

SELF=$(readlink -f "$0")
OPS_CONF=/etc/thursday-ops.conf
REPO_URL=git@github.com:MrLee-w/thursday.git
BRANCH=main
RUN_USER=thursday
TIMEZONE=Asia/Shanghai
# shellcheck disable=SC1090
[ -f "$OPS_CONF" ] && . "$OPS_CONF"

MODELS=(
  "opencode/deepseek-v4.1-flash-free|免费 DeepSeek（OpenCode Zen 免费额度，不要 Key）"
  "deepseek/deepseek-chat|DeepSeek 官方（付费，要 DEEPSEEK_API_KEY）"
  "anthropic/claude-sonnet-4-5|Claude Sonnet（付费，要 ANTHROPIC_API_KEY）"
  "openai/gpt-5|GPT（付费，要 OPENAI_API_KEY）"
)

# ---------- 小工具 ----------

say() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m%s\033[0m\n' "$*" >&2; }
ask() { local v; read -rp "$1${2:+ [$2]}: " v; echo "${v:-${2:-}}"; }
ask_secret() { local v; read -rsp "$1（输入不回显）: " v; echo >&2; echo "$v"; }
confirm() { local v; read -rp "$1 [y/N]: " v; [[ "$v" =~ ^[Yy] ]]; }
pause() { read -rp "回车返回菜单…" _ || true; }

save_ops_conf() {
  umask 077
  printf 'REPO_URL=%q\nBRANCH=%q\nRUN_USER=%q\nTIMEZONE=%q\n' \
    "$REPO_URL" "$BRANCH" "$RUN_USER" "$TIMEZONE" > "$OPS_CONF"
}

to_ssh_url() {
  local u="$1"
  if [[ "$u" =~ ^https://github.com/([^/]+)/([^/]+)(\.git)?/?$ ]]; then
    echo "git@github.com:${BASH_REMATCH[1]}/${BASH_REMATCH[2]%.git}.git"
  elif [[ "$u" =~ ^git@github.com: ]]; then
    echo "$u"
  else
    echo "$u"
  fi
}

ensure_ssh_key() {
  local sshdir="$UHOME/.ssh" key="$UHOME/.ssh/id_ed25519"
  mkdir -p "$sshdir"
  chmod 700 "$sshdir"
  chown "$RUN_USER:" "$sshdir"
  if [ ! -f "$key" ]; then
    say "为运行用户 ${RUN_USER} 生成 SSH 密钥"
    sudo -u "$RUN_USER" -H ssh-keygen -t ed25519 -N "" -f "$key" -C "thursday@$(hostname -s)"
  fi
  chmod 600 "$key"
  chmod 644 "$key.pub"
  PUBKEY=$(cat "$key.pub")
}

git_ssh_ok() {
  sudo -u "$RUN_USER" -H env HOME="$UHOME" \
    ssh -i "$UHOME/.ssh/id_ed25519" -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=accept-new \
    -T git@github.com 2>&1 | grep -qiE 'successfully authenticated|^Hi '
}

setup_git_access() {
  ensure_ssh_key
  say "把下面这行公钥加到 GitHub（私有仓库必须加，否则拉不下代码）"
  echo
  printf '\033[1m%s\033[0m\n' "$PUBKEY"
  echo
  echo "加到哪里（二选一）："
  echo "  · 个人账号：https://github.com/settings/keys  →  New SSH key"
  echo "  · 仅本仓库：仓库 Settings → Deploy keys → Add deploy key（只读即可）"
  echo
  read -rp "加好后回车继续…" _
  if git_ssh_ok; then
    echo "GitHub SSH 已通。"
  else
    warn "还连不上 GitHub。多半是公钥没加好，或这台机器访问不了 github.com。"
    if confirm "再显示一次公钥并重试"; then
      setup_git_access
    else
      warn "继续往下跑很可能会在拉代码时失败。"
    fi
  fi
}

user_vars() {
  UHOME=$(getent passwd "$RUN_USER" | cut -d: -f6)
  UID_N=$(id -u "$RUN_USER")
  REPO="$UHOME/thursday"
  BEING="$REPO/being"
  T="$BEING/body/bin/thursday"
  ENVF="$BEING/.env"
}

as_user() {
  sudo -u "$RUN_USER" -H env XDG_RUNTIME_DIR="/run/user/$UID_N" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$UID_N/bus" \
    HOME="$UHOME" TERM="${TERM:-xterm-256color}" bash -lc "$*"
}

deployed() {
  if id "$RUN_USER" >/dev/null 2>&1; then
    user_vars
    [ -x "$T" ] && return 0
  fi
  warn "还没部署过，先选「部署 / 更新」。"
  return 1
}

git_root() {
  sudo -u "$RUN_USER" -H env HOME="$UHOME" \
    GIT_SSH_COMMAND="ssh -i $UHOME/.ssh/id_ed25519 -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new" \
    git -c "safe.directory=*" "$@"
}

env_has() { [ -f "$ENVF" ] && grep -q "^$1=.\+" "$ENVF"; }

set_env_key() {
  touch "$ENVF"
  K="$1" V="$2" F="$ENVF" python3 - <<'PY'
import os
k, v, f = os.environ["K"], os.environ["V"], os.environ["F"]
lines = [l for l in open(f).read().splitlines() if l and not l.startswith(k + "=")]
open(f, "w").write("\n".join(lines + ([f"{k}={v}"] if v else [])) + "\n")
PY
  chown "$RUN_USER:" "$ENVF"; chmod 600 "$ENVF"
}

key_var() {
  case "${1%%/*}" in
    deepseek) echo DEEPSEEK_API_KEY ;;
    anthropic) echo ANTHROPIC_API_KEY ;;
    openai) echo OPENAI_API_KEY ;;
    openrouter) echo OPENROUTER_API_KEY ;;
    google) echo GOOGLE_GENERATIVE_AI_API_KEY ;;
    moonshotai|moonshot) echo MOONSHOT_API_KEY ;;
    zhipuai) echo ZHIPU_API_KEY ;;
    *) echo "" ;;
  esac
}

current_model() {
  as_user "cd '$BEING' && python3 -c \"import json; print(json.load(open('config/engine.json')).get('model',''))\"" 2>/dev/null || true
}

write_model() {
  as_user "cd '$BEING' && python3 - <<PY
import json; p='config/engine.json'; d=json.load(open(p)); d['model']='$1'; json.dump(d, open(p,'w'), ensure_ascii=False, indent=2)
PY"
}

restart_brain() {
  say "重启主脑（续接原会话）"
  as_user "'$T' brain stop >/dev/null; systemctl --user restart thursday-brain"
  as_user "'$T' brain status" || true
}

commit_home() { as_user "cd '$BEING' && git add -A && git commit -qm '$1' || true"; }

# 选模型，并确保对应的 Key 在 .env 里。选中的模型名放在 PICKED。
pick_model() {
  local cur="${1:-}" i=1 entry choice key val
  PICKED=""
  echo "可选模型（当前：${cur:-未设置}）："
  for entry in "${MODELS[@]}"; do
    printf '  %d) %-38s %s\n' "$i" "${entry%%|*}" "${entry#*|}"
    i=$((i + 1))
  done
  printf '  %d) 手动输入（格式：厂商/模型）\n' "$i"
  choice=$(ask "选一个" 1)
  if [ "$choice" -ge 1 ] 2>/dev/null && [ "$choice" -lt "$i" ]; then
    PICKED=${MODELS[$((choice - 1))]%%|*}
  elif [ "$choice" = "$i" ]; then
    PICKED=$(ask "模型（如 deepseek/deepseek-reasoner）")
  else
    PICKED=$choice
  fi
  [[ "$PICKED" == */* ]] || { warn "模型名要写成「厂商/模型」"; PICKED=""; return 1; }
  key=$(key_var "$PICKED")
  if [ -n "$key" ]; then
    if env_has "$key" && ! confirm "$key 已经配过，要换新的吗"; then
      return 0
    fi
    val=$(ask_secret "$key")
    if [ -n "$val" ]; then
      set_env_key "$key" "$val"; echo "已写入 $key"; KEY_CHANGED=1
    elif ! env_has "$key"; then
      warn "没有 ${key}，$PICKED 用不了"; PICKED=""; return 1
    fi
  elif [ "${PICKED%%/*}" != opencode ]; then
    warn "不认识厂商「${PICKED%%/*}」，没法自动配 Key。可以在「密钥」菜单里按变量名手动加。"
  fi
}

# ---------- 部署 / 更新 ----------

first_run_questions() {
  if [ ! -f "$OPS_CONF" ]; then
    say "第一次运行：代码仓库"
    REPO_URL=$(ask "仓库地址" "$REPO_URL")
    BRANCH=$(ask "分支" "$BRANCH")
    REPO_URL=$(to_ssh_url "$REPO_URL")
    save_ops_conf
  else
    REPO_URL=$(to_ssh_url "$REPO_URL")
  fi
  if ! git_ssh_ok; then
    setup_git_access
  else
    ensure_ssh_key
    echo "GitHub SSH 已可用（用户 ${RUN_USER}）。"
  fi
}

venv_ok() { python3 -c 'import ensurepip' >/dev/null 2>&1; }

install_deps() {
  say "系统依赖"
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  local pyver
  pyver=$(python3 -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")' 2>/dev/null || true)
  # Debian/Ubuntu 要装带版本号的包，光装 python3-venv 经常没有 ensurepip
  apt-get install -y -qq git tmux cron python3 python3-venv python3-pip rsync curl ca-certificates e2fsprogs \
    ${pyver:+python${pyver}-venv} >/dev/null
}

system_setup() {
  if ! command -v tmux >/dev/null || ! command -v git >/dev/null || ! command -v crontab >/dev/null \
     || ! command -v rsync >/dev/null || ! venv_ok; then
    install_deps
  fi
  systemctl enable --now cron >/dev/null 2>&1 || true
  timedatectl set-timezone "$TIMEZONE" 2>/dev/null || true
  id "$RUN_USER" >/dev/null 2>&1 || { say "建运行用户 $RUN_USER"; useradd -m -s /bin/bash "$RUN_USER"; }
  loginctl enable-linger "$RUN_USER"
  user_vars
  for _ in $(seq 1 20); do [ -d "/run/user/$UID_N" ] && break; sleep 0.5; done
}

update_code() {
  say "代码：${REPO}（${BRANCH}）"
  mkdir -p "$REPO"
  chown -R "$RUN_USER:" "$REPO"
  if [ -d "$REPO/.git" ]; then
    git_root -C "$REPO" remote set-url origin "$REPO_URL" 2>/dev/null || true
    git_root -C "$REPO" fetch -q origin "$BRANCH"
    git_root -C "$REPO" checkout -q "$BRANCH"
    git_root -C "$REPO" merge -q --ff-only "origin/$BRANCH"
  elif [ -d "$REPO" ] && [ "$(ls -A "$REPO" 2>/dev/null)" ]; then
    # 先拷过来了住处（搬家）：就地接上仓库；being/ 在 .gitignore 里，不会被动到
    git_root -C "$REPO" init -q
    git_root -C "$REPO" remote add origin "$REPO_URL" 2>/dev/null || git_root -C "$REPO" remote set-url origin "$REPO_URL"
    git_root -C "$REPO" fetch -q origin "$BRANCH"
    git_root -C "$REPO" checkout -q -f -B "$BRANCH" "origin/$BRANCH"
  else
    git_root clone -q -b "$BRANCH" "$REPO_URL" "$REPO"
  fi
  chown -R "$RUN_USER:" "$REPO"
  git_root -C "$REPO" log -1 --format='当前版本：%h %s（%cr）'
  local new="$REPO/deploy/deploy.sh"
  if [ -f "$new" ] && [ "$SELF" != "$(readlink -f "$new")" ] && ! cmp -s "$new" "$SELF"; then
    cp "$new" "$SELF" && chmod +x "$SELF" && echo "运维脚本本身也更新了，下次运行就是新版。"
  fi
}

seed_home() {
  FRESH=0
  if [ ! -d "$BEING/body" ]; then
    say "播种新住处：$BEING"
    as_user "cd '$REPO' && rsync -a --ignore-existing seed/being/ being/ && chmod +x being/body/bin/thursday being/body/bootstrap.sh"
    FRESH=1
  elif ! diff -rq --exclude __pycache__ "$REPO/seed/being/body" "$BEING/body" >/dev/null 2>&1; then
    echo "提示：种子里的身体和住处里的不一样（多半是它自己改过），这里保留它的。要用种子覆盖，选菜单「升级身体」。"
  fi
}

ensure_secrets() {
  if ! env_has FEISHU_APP_ID || ! env_has FEISHU_APP_SECRET; then
    say "飞书凭据（写进 ${ENVF}，权限 600，不进 git）"
    set_env_key FEISHU_APP_ID "$(ask "FEISHU_APP_ID")"
    set_env_key FEISHU_APP_SECRET "$(ask_secret "FEISHU_APP_SECRET")"
  fi
  if [ "$FRESH" = 1 ]; then
    say "选主模型（以后在菜单「换模型」里随时改）"
    until pick_model ""; do :; done
    write_model "$PICKED"
  fi
}

runtime() {
  say "运行环境（Python 依赖、opencode、必读页、冒烟测试）"
  if ! venv_ok; then
    install_deps
  fi
  # 上次失败可能留下半截 .venv
  if [ -d "$BEING/.venv" ] && [ ! -x "$BEING/.venv/bin/python" ]; then
    rm -rf "$BEING/.venv"
  fi
  if ! as_user "'$BEING/body/bootstrap.sh'"; then
    warn "bootstrap 失败，补装 python-venv 后重试一次"
    install_deps
    rm -rf "$BEING/.venv"
    as_user "'$BEING/body/bootstrap.sh'"
  fi
  if [ -d "$BEING/.git" ]; then
    as_user "cd '$BEING' && { git config user.name >/dev/null || git config user.name Thursday; } && { git config user.email >/dev/null || git config user.email thursday@localhost; }"
  else
    as_user "'$T' init"
  fi
}

install_guard() {
  say "宪法和守卫（root 所有，being 改不了）"
  [ -d /etc/thursday ] || NEED_RESTART=1
  RUN_USER="$RUN_USER" BEING="$BEING" bash "$REPO/deploy/guard/install.sh"
}

services() {
  say "托管与生物钟"
  as_user "'$T' systemd install"
  as_user "'$T' cron install" >/dev/null
  as_user "systemctl --user restart thursday-feishu"
  if [ "$NEED_RESTART" = 1 ]; then restart_brain; fi
  commit_home deploy
  sleep 3
  /usr/local/sbin/thursday-guard >> /var/log/thursday-guard.log 2>&1 || true
}

do_deploy() {
  NEED_RESTART=0
  system_setup
  first_run_questions
  update_code
  seed_home
  ensure_secrets
  runtime
  install_guard
  services
  do_status
  echo
  [ "$FRESH" = 1 ] && echo "新住处：在飞书里私聊机器人一句话，第一个私聊的人会被登记为主人。"
  echo "同一个飞书应用只能有一个长连接：别的机器上的 Thursday 要先停掉。"
}

# ---------- 其他操作 ----------

do_status() {
  deployed || return 0
  say "状态"
  echo "模型：$(current_model)"
  local u
  for u in thursday-brain thursday-feishu; do
    printf '%-16s %s\n' "$u" "$(as_user "systemctl --user is-active $u" 2>/dev/null || true)"
  done
  echo "守卫最近一次：$(grep -v '^  ' /var/log/thursday-guard.log 2>/dev/null | tail -n 1 || true)"
  echo "磁盘余量：$(df -h "$UHOME" | awk 'NR==2{print $4}')"
  echo
  as_user "'$T' reconcile" || true
}

do_model() {
  deployed || return 0
  say "换模型"
  local old
  old=$(current_model)
  KEY_CHANGED=0
  pick_model "$old" || return 0
  if [ "$PICKED" = "$old" ] && [ "$KEY_CHANGED" = 0 ]; then echo "没有变化。"; return 0; fi
  write_model "$PICKED"
  as_user "'$T' build" >/dev/null
  commit_home "换模型：$old → $PICKED"
  restart_brain
  echo "已换成 ${PICKED}。可以选「看主脑」确认没有报错。"
}

do_keys() {
  deployed || return 0
  say "密钥（只显示有没有，不显示内容）"
  local k
  for k in FEISHU_APP_ID FEISHU_APP_SECRET DEEPSEEK_API_KEY ANTHROPIC_API_KEY OPENAI_API_KEY; do
    printf '  %-20s %s\n' "$k" "$(env_has "$k" && echo 已设置 || echo 未设置)"
  done
  echo
  echo "  1) 换飞书应用或凭据"
  echo "  2) 设置或更换某个 Key（按变量名）"
  echo "  3) 删除某个 Key"
  echo "  0) 返回"
  case "$(ask "选一个" 0)" in
    1) change_feishu ;;
    2)
      k=$(ask "变量名（如 DEEPSEEK_API_KEY、ANTHROPIC_API_KEY、OPENAI_API_KEY）")
      [ -n "$k" ] || return 0
      set_env_key "$k" "$(ask_secret "$k")"
      echo "已写入 $k"
      if confirm "现在重启主脑让它生效吗"; then restart_brain; fi ;;
    3)
      k=$(ask "要删除的变量名")
      if [ -n "$k" ] && confirm "确定删除 $k"; then set_env_key "$k" ""; echo "已删除 $k"; fi ;;
  esac
}

change_feishu() {
  local old_id new_id
  old_id=$(grep '^FEISHU_APP_ID=' "$ENVF" 2>/dev/null | cut -d= -f2- || true)
  new_id=$(ask "FEISHU_APP_ID" "$old_id")
  set_env_key FEISHU_APP_ID "$new_id"
  set_env_key FEISHU_APP_SECRET "$(ask_secret "FEISHU_APP_SECRET")"
  if [ -n "$old_id" ] && [ "$new_id" != "$old_id" ]; then
    # open_id 按应用区分：换应用后，旧应用下的主人、联系人 id 全部作废
    say "换了飞书应用，清掉旧应用下的主人和联系人 id"
    as_user "cd '$BEING' && python3 - <<'PY'
import json; p='config/feishu.json'; d=json.load(open(p))
d.update(owner_open_id='', owner_chat_id='', contacts={})
json.dump(d, open(p,'w'), ensure_ascii=False, indent=2)
PY"
    rm -f /var/lib/thursday-guard/owner
    as_user "'$T' build" >/dev/null
    commit_home "换飞书应用"
    echo "换好后，用飞书私聊新机器人一句话，第一个私聊的人会被重新登记为主人。"
  fi
  as_user "systemctl --user restart thursday-feishu"
  restart_brain
}

do_say() {
  deployed || return 0
  local text
  text=$(ask "要对它说的话（以主人身份送进主脑）")
  [ -n "$text" ] || return 0
  as_user "'$T' inject --kind owner $(printf '%q' "$text")"
  echo "要回复的话它会发到你的飞书；也可以选「看主脑」看它在做什么。"
}

do_attach() {
  deployed || return 0
  echo "进入主脑界面，可以直接打字跟它说话。出来按 Ctrl-b 再按 d；不要按 Ctrl-c，那会把它停掉。"
  read -rp "回车进入…" _
  as_user "tmux attach -t thursday" || warn "主脑没在跑，选「重启」把它拉起来。"
}

do_logs() {
  deployed || return 0
  echo "  1) 飞书守护进程（实时，Ctrl-c 退出）"
  echo "  2) 守卫巡检"
  echo "  3) 生物钟"
  echo "  4) 今天的流水"
  case "$(ask "选一个" 1)" in
    1) as_user "journalctl --user -u thursday-feishu -n 50 -f" || true ;;
    2) tail -n 40 /var/log/thursday-guard.log 2>/dev/null || echo "还没有守卫日志" ;;
    3) tail -n 40 "$BEING/state/cron.log" 2>/dev/null || echo "还没有生物钟日志" ;;
    4) cat "$BEING/ledger/$(date +%F).md" 2>/dev/null || echo "今天还没有流水" ;;
  esac
}

do_restart() {
  deployed || return 0
  echo "  1) 主脑（续接原会话）"
  echo "  2) 飞书守护进程"
  echo "  3) 都重启"
  case "$(ask "选一个" 3)" in
    1) restart_brain ;;
    2) as_user "systemctl --user restart thursday-feishu" && echo "飞书守护进程已重启" ;;
    3) as_user "systemctl --user restart thursday-feishu"; restart_brain ;;
  esac
}

do_upgrade() {
  deployed || return 0
  say "升级身体：用仓库种子里的 body/ 覆盖它住处里的 body/"
  echo "它自己改过的身体代码会被覆盖。覆盖前先提交（git 历史里能找回）；冒烟测试不过就自动回滚。"
  confirm "确定覆盖" || return 0
  commit_home "升级身体前"
  as_user "rsync -a --delete --exclude __pycache__ '$REPO/seed/being/body/' '$BEING/body/' && chmod +x '$T'"
  if as_user "'$T' check"; then
    as_user "'$T' build" >/dev/null
    commit_home "升级身体"
    as_user "systemctl --user restart thursday-feishu"
    restart_brain
  else
    warn "新身体冒烟测试没过，已回滚"
    as_user "cd '$BEING' && git checkout -- body/"
  fi
}

do_stop() {
  deployed || return 0
  say "停止（搬到别的机器前用）"
  echo "会导出主会话、卸掉生物钟、停掉并禁用主脑和飞书守护进程，再提交住处。"
  confirm "确定停止" || return 0
  as_user "'$T' down" || true
  as_user "systemctl --user disable --now thursday-brain thursday-feishu" >/dev/null 2>&1 || true
  echo "已停止。要在这台机器上恢复，选「部署 / 更新」。"
}

# ---------- 入口 ----------

run() {
  case "$1" in
    deploy|update) do_deploy ;;
    status) do_status ;;
    model) do_model ;;
    keys) do_keys ;;
    say) do_say ;;
    attach) do_attach ;;
    logs) do_logs ;;
    restart) do_restart ;;
    upgrade) do_upgrade ;;
    stop) do_stop ;;
    *) warn "不认识的动作：$1（可用：deploy status model keys say attach logs restart upgrade stop）"; return 1 ;;
  esac
}

if [ $# -gt 0 ]; then
  run "$1"
  exit
fi

while true; do
  cat <<'EOF'

  Thursday 运维
  ─────────────────────────────
   1) 部署 / 更新（默认）
   2) 状态与对账
   3) 换模型
   4) 密钥与飞书应用
   5) 跟它说一句话
   6) 看主脑
   7) 看日志
   8) 重启
   9) 升级身体（用种子覆盖它的代码）
  10) 停止（搬家前）
   0) 退出
EOF
  case "$(ask "选一个" 1)" in
    1) do_deploy; pause ;;
    2) do_status; pause ;;
    3) do_model; pause ;;
    4) do_keys; pause ;;
    5) do_say; pause ;;
    6) do_attach ;;
    7) do_logs; pause ;;
    8) do_restart; pause ;;
    9) do_upgrade; pause ;;
    10) do_stop; pause ;;
    0|q) exit 0 ;;
    *) warn "没有这个选项" ;;
  esac
done
