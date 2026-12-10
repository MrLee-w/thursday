# 远端原文镜像（upstream）

把 `cloud.infero.net/pages/` 上与 Thursday 相关的原文落到本地，避免远端不可访问时丢基准；并记录版本，便于日后对齐更新。

## 已同步页面

| 远端路径 | 本地目录 | 说明 |
|----------|----------|------|
| [`/pages/bg-a4796aec3f/`](https://cloud.infero.net/pages/bg-a4796aec3f/) | [`bg-a4796aec3f/`](./bg-a4796aec3f/) | 《养一个 being：搭建指南》草稿 |

本仓库的产品规划见 [`../BEING_PRODUCT_PLAN.md`](../BEING_PRODUCT_PLAN.md)，以本地规划为准；upstream 只作原文对照，不直接当实现规格改。

## 版本记录

每个页面目录内有 `SYNC.json`，字段含义：

- `source_url` / `files`：抓取地址与本地文件
- `document_version`：文内标注的草稿版本（如 `v0.5`）
- `document_date`：文内日期
- `http_last_modified` / `http_etag`：远端 HTTP 元数据
- `sha256`：本地文件内容哈希（对齐时以这个为准）
- `synced_at`：本次同步时间（ISO 8601，本地时区）

## 重新同步

```bash
./scripts/sync-upstream.sh
```

脚本会重新拉取文件、重写 `SYNC.json`，并打印相对上次的 sha256 是否变化。有变更时再人工看 diff，决定是否改动 `docs/BEING_PRODUCT_PLAN.md`。
