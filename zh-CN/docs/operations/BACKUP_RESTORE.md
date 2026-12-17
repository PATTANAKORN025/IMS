<!-- GLOBAL_NAV -->
<div align="right">
  <a href="../../README.md"><img src="../../../docs/assets/icons/home.svg" width="16" align="center" /> <b>首页</b></a> &nbsp;|&nbsp;
  <a href="../README.md"><img src="../../../docs/assets/icons/book.svg" width="16" align="center" /> <b>文档索引</b></a>
</div>
<br/>

<div align="center">
  <h1>IMS 数据库备份、恢复与有效性验证流程</h1>
  <p><b>加密备份、校验和验证、异地复制挂钩、恢复演练及仍需完成的生产加固</b></p>
  <p>
    <a href="../../../docs/operations/BACKUP_RESTORE.md">English</a> |
    <a href="../../../th/docs/operations/BACKUP_RESTORE.md">ไทย</a> |
    <a href="BACKUP_RESTORE.md">简体中文</a>
  </p>
</div>

---

> **读者：** SRE / 运维工程师、数据库工程师
> **范围：** `ims-timescaledb` 中的 `ims` 数据库。独立的 `eap_backup` 数据库是还原的工厂数据副本，不在这些脚本的覆盖范围内。
> **恢复目标：** RTO 低于 15 分钟、RPO 低于 1 小时只是**目标**，并非实测保证。使用每日或手动 `pg_dump` 时，实际 RPO 等于距上次成功备份的时间。

---

## 1. 目前提供的功能

| 命令 | 脚本 | 作用 |
| --- | --- | --- |
| `make backup` | `scripts/backup-db.sh`（Windows：`scripts/backup-db.ps1`） | 在容器内执行 `pg_dump -Z 6`，通过 `docker cp` 复制 gzip 文件出来，验证 gzip，用 `scripts/backup-crypto.js` 加密，删除明文，生成 `backups/ims_backup_<timestamp>.sql.gz.enc` 及 `.sha256`，可选复制/上传到异地，并删除超过 30 天的 `ims_backup_*`。 |
| `make restore FILE=<path>` | `scripts/restore-db.sh` | 支持 `.sql.gz` 或 `.sql.gz.enc`。加密文件会验证相邻的 `.sha256`（若存在），不匹配则拒绝恢复；解密到私有临时文件，验证 gzip，确认后导入**正在使用的** `ims` 数据库。 |
| `node scripts/backup-crypto.js …` | `scripts/backup-crypto.js` | 提供 `encrypt`、`decrypt`、`sha256`，使用与 OpenSSL 兼容的 `Salted__` AES-256-CBC 和 PBKDF2-HMAC-SHA256（200000 次迭代）。 |
| `./scripts/dr-test.sh backup-restore` | `scripts/dr-test.sh` | 备份 `ims`，恢复到一次性数据库 `ims_dr_test` 并进行比对，从不触及生产数据库。 |
| `./scripts/dr-verify-restore.sh …` | `scripts/dr-verify-restore.sh` | 比对两个数据库的表、列、索引、约束、触发器、扩展、连续聚合和策略，并检查行数区间；有任何差异时以非零状态退出。 |
| `node scripts/production-assurance.js --profile=dr` | `scripts/production-assurance.js` | 运行 DR 演练，并把结果写成一个 JSON 文件到 `docs/evidence/runtime/`。 |

**仓库已提供：** 使用 PBKDF2-HMAC-SHA256 的 AES-256-CBC 静态加密、SHA-256 校验和文件、自动删除明文、可选的异地目录复制与校验和验证、上传挂钩，以及恢复端校验和验证/解密支持。密钥来源包括 `BACKUP_ENCRYPTION_KEY`、`BACKUP_ENCRYPTION_KEY_FILE`，或默认且被 gitignore 的 `secrets/backup-encryption.key`；缺少密钥时脚本会直接失败，除非明确设置 `BACKUP_ALLOW_UNENCRYPTED=1` 用于应急。

**仓库默认未配置：** 默认没有云存储桶、远端凭据或不可变异地目标。只有设置 `BACKUP_OFFSITE_DIR` 或 `BACKUP_OFFSITE_UPLOAD_CMD` 后才会执行异地复制。**没有 WAL 归档或时间点恢复 (PITR)**。`./backups/` 与 `secrets/` 已被 gitignore；密钥丢失后加密备份无法恢复。

---

## 2. 执行备份

### 2.1 配置加密密钥

首次创建默认密钥，将离线副本保存在备份介质之外，并限制为仅所有者可访问：

```bash
mkdir -p secrets
openssl rand -base64 32 > secrets/backup-encryption.key
chmod 600 secrets/backup-encryption.key
```

`secrets/backup-encryption.key` 已被 gitignore。切勿把密钥放入 git 或与备份放在一起。如需使用其他位置或 CI 密钥，请设置 `BACKUP_ENCRYPTION_KEY_FILE`（路径）或 `BACKUP_ENCRYPTION_KEY`（仅进程环境；不要把口令写入 `.env`）。没有可用密钥时备份会直接失败。

### 2.2 运行备份

```bash
make backup
ls -lh backups/   # ims_backup_YYYYmmdd_HHMMSS.sql.gz.enc and .sha256
```

Windows 上 `make backup` 调用 `scripts/backup-db.ps1`；POSIX shell 上调用 `scripts/backup-db.sh`。两个脚本从 `.env` 读取 `POSTGRES_USER` 和 `POSTGRES_DB`（缺省为 `ims_admin` 和 `ims`），在容器内写入转储并通过 `docker cp` 复制出来，验证 gzip、加密、删除明文 `.sql.gz`，并把进度/错误追加到 `backups/backup.log`。加密与校验和需要 `PATH` 中有 Node。

### 2.3 启用异地复制

在依赖异地保护前，至少设置一个目标：

```bash
# 挂载的共享、外置磁盘或 UNC 路径；脚本会复制并验证校验和
export BACKUP_OFFSITE_DIR=/mnt/offsite/ims-backups

# 或上传挂钩，接收 BACKUP_FILE 和 BACKUP_SHA256_FILE
export BACKUP_OFFSITE_UPLOAD_CMD='rclone copy "$BACKUP_FILE" remote:ims-backups && rclone copy "$BACKUP_SHA256_FILE" remote:ims-backups'
```

仅在本地加密文件和 `.sha256` 成功写入后才会运行挂钩；非零退出会使备份判定失败。请使用无法删除旧版本的远端账号，并独立验证上传后的校验和。

---

## 3. 恢复并证明恢复正确

### 3.1 先演练（安全）

```bash
./scripts/dr-test.sh backup-restore
```

演练会恢复到 `ims_dr_test`，然后运行 `dr-verify-restore.sh`。仅靠行数无法证明恢复正确：TimescaleDB 恢复后，约束、索引或连续聚合可能丢失，而行数仍然一致。因此校验器会比对系统目录。

转储期间生产数据库仍在写入数据，因此行数不要求完全相等。对于持续写入的超表，恢复后的行数必须落在转储前后两次计数之间：

$$\text{Count}_{\text{before}} \le \text{Count}_{\text{restored}} \le \text{Count}_{\text{after}}$$

要验证加密产物本身，请核对校验和、解密到受限权限的临时文件并测试 gzip：

```bash
node scripts/backup-crypto.js sha256 backups/ims_backup_YYYYmmdd_HHMMSS.sql.gz.enc
node scripts/backup-crypto.js decrypt backups/ims_backup_YYYYmmdd_HHMMSS.sql.gz.enc /tmp/ims_restore_test.sql.gz
gzip -t /tmp/ims_restore_test.sql.gz
rm -f /tmp/ims_restore_test.sql.gz
```

### 3.2 覆盖生产数据库（破坏性操作）

```bash
make restore FILE=backups/ims_backup_YYYYmmdd_HHMMSS.sql.gz.enc
```

`restore-db.sh` 会为加密备份验证 `.sha256`、解密到临时文件、测试 gzip，并在覆盖 `ims` 前要求确认。请先停止写入方（`node-red`、`alarm-api`），确保恢复期间没有写入；恢复后重新启动它们，并用 `make verify` 检查。

---

## 4. 生产加固与剩余缺口

1. **异地目标与凭据。** 复制/上传挂钩已提供，但实际的远端/不可变目标和凭据取决于部署环境，必须自行配置。请从异地副本测试恢复，而不仅测试本机 `backups/` 目录。
2. **密钥保管。** 将加密密钥保存在备份主机之外或受限的密钥管理器中，并记录密钥轮换流程。使用丢失密钥加密的备份毫无用处。默认密钥文件位于 `secrets/backup-encryption.key`，必须用主机 ACL 保护并单独备份。
3. **定时与告警。** 仓库不安装调度器；请使用 Windows Task Scheduler、cron 或 systemd timer，并在最新加密备份早于 RPO 目标或备份退出非零时告警。Windows 上 `scripts/backup-db.ps1` 可直接由 Task Scheduler 运行并记录到 `backups/backup.log`。
4. **时间点恢复 (PITR)**，仅在一小时的 RPO 目标不够时才需要。需要在 `docker-compose.yaml` 的 TimescaleDB 命令行中加入 `wal_level=replica`、`archive_mode=on` 和 `archive_command`，还需要基础备份 (`pg_basebackup`) 和归档存储。目前尚未配置。

---

## 5. 相关文档

- `docs/operations/DR_TEST_PLAN.md`：演练计划与通过标准。
- `docs/operations-runbook.md`：与恢复相关的日常运维操作。

---

[⬅️ 返回运维手册](../operations-runbook.md) | [<img src="../../../docs/assets/icons/home.svg" width="18" align="center" /> 主代码仓库](../../README.md)
