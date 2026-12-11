# 搬家与复活

「它」就是住处目录 `being/`。里面有必读页分片、记忆、日记、流水、对话原文、配置、身体代码 `body/`，还有主会话号和主会话导出 `sessions/`，它自己是一个 git 仓库。`state/`（索引、心跳）和 `.env`（密钥）不进住处仓库。

主会话在每日对齐和 `thursday down` 时导出到 `sessions/opencode-main.json`。新机器上主脑第一次启动时，如果本机没有这个会话，就会自动导入，然后用原会话号接着跑。

## 搬到另一台机器

在 Mac 的仓库根目录运行一条命令：

```sh
scripts/to-vps.sh root@VPS --move                      # 从这台 Mac 搬到 VPS
scripts/to-vps.sh root@新VPS --move-from root@旧VPS    # 从一台 VPS 搬到另一台
```

它会做三件事：
1. 先停掉旧机器上的 Thursday：导出主会话、卸生物钟、停服务、提交住处。同一个飞书应用只能有一个长连接，所以旧机器一定要先停。
2. 拷住处。`.env`、`state/`、`.venv/` 不拷，密钥在新机器上现场输入。
3. 在新机器上部署（见 [DEPLOY.md](DEPLOY.md)）。

搬完后，在运维菜单里选「跟它说一句话」，让它确认自己：

> 你刚搬到新机器。读 AGENTS.md，说你是谁、住在哪、记得哪些事；把搬家写进 self/30_recent.md，然后 thursday build，再用 thursday say --to owner 告诉我。

尽量保持住处路径不变（`/home/thursday/thursday/being`）。路径变了也能跑，必读页的「实际结构」一节会跟着变；但引擎导出的会话里记着旧目录。

## 还缺的

- 异地备份：在 `config/being.json` 里填 `backup_remote`（一个 git 远端），每日对齐后会推过去。更频繁的同步留给它自己加。
- 机器外的存活监控：看 `state/feishu.heartbeat.json` 是否新鲜，以及 `tmux has-session -t thursday`。
