# mastodon-docker

trpg.cloud 的部署配置：Mastodon（镜像来自 [PainterPuppets/mastodon](https://github.com/PainterPuppets/mastodon) 构建的 `ghcr.io/painterpuppets/mastodon`）+ 本机 PostgreSQL 17 + Redis，入口是 Cloudflare Tunnel。

主机上的目录是 `~/mastodon`，布局和这个仓库一致，另外还有不进仓库的：

| 文件 | 内容 |
|---|---|
| `.env` | compose 变量：`MASTODON_TAG`、数据库密码、R2 备份密钥、备份加密口令。格式见 `.env.example` |
| `.env.production` | Mastodon 自己的配置 |
| `public/system`、`redis/` | 运行数据 |

## 部署新版本

1. 在 PainterPuppets/mastodon 构建出镜像，拿到 tag（比如 `sha-38ff50b`）。
2. 在本仓库 Actions → **Deploy to production** → Run workflow，填 tag。

workflow 经 Cloudflare Access（服务令牌）SSH 到主机，执行 `deploy.sh <tag>`：

1. 拉 `mastodon` 和 `mastodon-streaming` 镜像，拉不到就退出，不做任何改动
2. pgBackRest 差异备份，作为迁移前的还原点
3. 部署前迁移（`SKIP_POST_DEPLOYMENT_MIGRATIONS=true`）
4. 把 `.env` 的 `MASTODON_TAG` 改成新 tag，重建 web/streaming/sidekiq，等健康检查
5. 部署后迁移
6. 冒烟检查（`/health`、streaming health、`/api/v2/instance` 的版本号）

第 4 步之后任何一步失败，会自动把三个服务换回旧 tag。数据库迁移不会自动回滚，需要的话用第 2 步的备份恢复。日志在主机的 `~/mastodon/deploy.log`。

也可以在主机上直接跑：`~/mastodon/deploy.sh sha-xxxxxxx`。

### 改 compose 或脚本

workflow 只换镜像 tag，不会同步仓库里的其他文件。改了 `docker-compose.yml`、`postgres/Dockerfile` 或脚本，合并后要到主机上手动更新对应文件，再 `docker compose up -d`。

### 需要的 Secrets 和 Variables（仓库级）

workflow 用了 `environment: production`，第一次运行时 GitHub 会自动建这个环境，用来记录部署历史。仓库管理员可以给它加审批或限定只能从 main 部署。


| 名称 | 类型 | 内容 |
|---|---|---|
| `DEPLOY_SSH_KEY` | secret | 部署私钥。公钥在主机 `~/.ssh/authorized_keys`，带 `command="…/deploy.sh",restrict`，只能执行部署 |
| `CF_ACCESS_CLIENT_ID` / `CF_ACCESS_CLIENT_SECRET` | secret | Cloudflare Access 服务令牌 "github-actions mastodon-docker deploy"，在 "mastodon ssh" 应用里有一条 Service Auth 策略。2027-12 到期，需要续期 |
| `DEPLOY_HOST` | variable | `ssh-mastodon.dicecho.com` |
| `DEPLOY_USER` | variable | 主机上的用户 |
| `DEPLOY_KNOWN_HOSTS` | variable | 主机 SSH 公钥（`ssh-mastodon.dicecho.com ssh-ed25519 …`） |

## 备份

`postgres/Dockerfile` 在官方 postgres 镜像里加了 pgBackRest。WAL 持续归档、每天定时备份到 R2 私有桶 `trpgcloud-db-backup`，仓库加密。

- `backup.sh`：cron 每天调用，周日全量、其余差异；结果写 `backup.log` 和 `backup.status`
- `restore-drill.sh`：把最新备份恢复到 `/srv/restore-test` 并起一个临时实例，用来演练恢复
