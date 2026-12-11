# 部署与运维

服务器上的所有操作都通过运维脚本 [`deploy/deploy.sh`](../deploy/deploy.sh) 完成：部署、更新、换模型、配密钥、看状态、看日志、重启、停止。不需要登录服务器改文件。

## 前提

- Ubuntu 22.04 / 24.04 或 Debian 12，能用 root 登录，能访问 GitHub、飞书和模型 API。
- 代码已推到 GitHub（`being/` 和 `.env` 在 `.gitignore` 里，不会被推上去）。
- 飞书 App ID 和 App Secret。模型 Key 可选：不填就用免费模型，以后在菜单里随时加。
- 私有仓库：部署时脚本会打印本机 SSH 公钥，你加到 GitHub（个人 SSH keys 或仓库 Deploy keys）即可。

## 第一次上线

在 Mac 的仓库根目录运行：

```sh
scripts/to-vps.sh root@你的VPS --move    # 搬家（推荐）：主会话、记忆、规矩都保留
scripts/to-vps.sh root@你的VPS           # 全新：在 VPS 上从种子播一个新的
```

`--move` 会做这几件事：
1. 先确认，然后在本机运行 `thursday down`：导出主会话、卸生物钟、停主脑和飞书守护进程、提交住处。
2. 把住处拷到 VPS 的 `/home/thursday/thursday/being/`。`.env`、`state/`、`.venv/` 不拷。
3. 在 VPS 上运行部署。

部署分 7 步，**前 3 步要你回答问题，之后全自动**（约 3~5 分钟），每一步都显示 `[n/7]`：

1. **准备系统**：装依赖、建运行用户。
2. **代码仓库访问**：第一次问仓库地址（直接回车用默认值）。能直接访问就跳过；访问不了（私有仓库）就打印本机公钥，让你加到 GitHub：
   - 推荐只加到这个仓库：仓库 → Settings → Deploy keys → Add deploy key，不用勾写权限；
   - 或加到账号：https://github.com/settings/keys。

   加好后直接回车，脚本会真正拉一次仓库来检查；不通会说明原因，再回车重试，输入 q 退出。
3. **凭据与模型**：没配过飞书凭据就问 App ID / App Secret；全新部署再选主模型（付费模型当场输入 Key）。
4. 拉取代码 → 5. 住处与凭据 → 6. 运行环境 → 7. 守卫与服务，最后打印状态和对账。

要等的地方（装依赖、拉代码、装运行环境、启动服务）会转圈计时，显示正在做什么，做完打 ✓ 和用时；详细输出不刷屏，记在 `/var/log/thursday-deploy.log`（菜单「看日志」→ 部署过程）。出错时只打印最后几行输出，并提示是在哪一步；修好后重新选「部署 / 更新」即可，每一步都能重复跑。密钥输入不回显，写进 `being/.env`，权限 600。仓库信息记在 `/etc/thursday-ops.conf`，只有 root 能读。

全新部署完成后，在飞书里私聊机器人一句话，第一个私聊的人会被登记为主人。

### 引擎版本

opencode 固定在 `seed/being/body/bootstrap.sh` 里的 `OPENCODE_VERSION`（现在是 1.19.6），从 npm 源下载二进制，不经过 GitHub；主脑启动时关掉了 opencode 的自动升级。要升级：先在本地验证新版本，改这个数字，提交推送，再选「部署 / 更新」。机器上的版本和它不一样时，部署会自动换成固定版本。

## 菜单

```sh
scripts/to-vps.sh root@你的VPS           # 在 Mac 上：同步最新运维脚本并打开菜单
ssh -t root@你的VPS bash deploy.sh   # 或者直接打开菜单
```

菜单顶上会显示当前状态（还没部署 / 都在运行 / 哪个没在跑）。**平时只需要直接回车**：

| 菜单 | 做什么 |
|---|---|
| 1 部署 / 更新 / 修复（默认） | 见下面「重复运行会怎样」。服务挂了、代码有更新、第一次部署，都选它 |
| 2 状态与对账 | 模型、两个服务是否在跑、守卫最近一次巡检、磁盘、完整对账 |
| 3 换模型 | 从列表选（免费 DeepSeek V4.1 Flash / DeepSeek V4.1 Flash 1017 / DeepSeek V4 Pro / Claude Sonnet 5.5 / GPT-6.1 Sol / 手动输入）。选的模型会用 opencode 核对，它不认识的不让选，并列出可用的 id。缺 Key 就提示输入；换完重建必读页，重启主脑，续接原会话 |
| 4 飞书与密钥 | 只显示每个 Key 有没有设置，不显示内容；可以新增、更换、删除。换了飞书应用会清掉旧应用下的主人和联系人 id，因为 open_id 按应用区分；之后私聊新机器人一句话即可重新登记主人 |
| 5 更多 | 跟它说一句话、看主脑（tmux 界面，出来按 Ctrl-b 再按 d）、看日志（含部署过程）、重启、用种子覆盖身体、停止（搬家前） |

### 重复运行会怎样

「部署 / 更新」随时可以重复运行，**不会重置**：

- 记忆、会话、流水、`.env` 里的密钥都不动；问过的问题不再问。
- 没变化的部分跳过：系统依赖齐了不装，Python 依赖和 opencode 没变不重装。
- 身体代码：它**没自己改过**的，自动跟上种子（先提交，装依赖并冒烟测试，不过就回滚）；它自己改过的，保留它的。要强制覆盖，用「更多」→「用种子覆盖身体」。
- 服务只在需要时重启，并说明原因：飞书凭据或身体代码变了才重启飞书守护进程；宪法、守卫或身体代码变了才重启主脑（续接原会话）。没在跑的会被拉起来。什么都没变时，正在跑的服务完全不碰。

每一项也能直接带动作运行：`bash deploy.sh status`。可用的动作有 `deploy`、`status`、`model`、`keys`、`say`、`attach`、`logs`、`restart`、`upgrade`、`stop`。

自动配 Key 的厂商有 deepseek、anthropic、openai、openrouter、google、moonshotai、zhipuai。其他厂商在「密钥」菜单里按变量名手动加，然后在「换模型」里手动输入模型名。模型的具体名字以 opencode 支持的为准。

## 部署 / 更新做了什么

1. 缺系统依赖就装：git、tmux、cron、python3-venv、rsync、e2fsprogs。时区设为 Asia/Shanghai。
2. 建运行用户 `thursday`，开启 linger，退出登录后服务继续跑。
3. 由 root 拉取最新代码到 `/home/thursday/thursday`。运维脚本如果有新版，会顺带替换自己。
4. 没有住处就从种子播一个；有就保留。它自己改过的身体代码不会被覆盖。
5. 缺飞书凭据就问。
6. 运行 `body/bootstrap.sh`：建 Python 虚拟环境、装依赖和 opencode，生成必读页，跑冒烟测试。
7. 以 root 安装宪法和守卫：
   - 宪法和插件放进 `/etc/thursday/`，归 root 所有，加 `chattr +i`；
   - 巡检由 `/etc/cron.d/thursday-guard` 每 5 分钟运行一次，日志在 `/var/log/thursday-guard.log`。第一次装时会重启主脑，让它带上插件。主人 open_id 第一次出现时会被钉在 `/var/lib/thursday-guard/owner`。
8. 用 systemd 用户服务托管主脑和飞书守护进程，装生物钟：每分钟检查提醒，每两小时醒来，23:40 每日对齐。
9. 跑一次守卫巡检，打印状态和对账。

## 再搬到另一台 VPS

在 Mac 上运行：

```sh
scripts/to-vps.sh root@新VPS --move-from root@旧VPS
```

它会依次：
1. 在旧 VPS 上运行「停止」；
2. 把住处经过 Mac 中转拷到新 VPS；
3. 在新 VPS 上部署，主脑启动时导入原会话。

详见 [REVIVE.md](REVIVE.md)。

## 改宪法

改 `deploy/guard/constitution.md`，提交推送，然后在菜单里选「部署 / 更新」。它自己改不了宪法。
