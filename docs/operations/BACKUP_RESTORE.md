<!-- GLOBAL_NAV -->
<div align="right">
  <a href="../../README.md"><img src="../assets/icons/home.svg" width="16" align="center" /> <b>Home</b></a> &nbsp;|&nbsp;
  <a href="../README.md"><img src="../assets/icons/book.svg" width="16" align="center" /> <b>Docs Index</b></a>
</div>
<br/>

<div align="center">
  <h1>IMS Database Backup, Restore & Verification Procedures</h1>
  <p><b>Encrypted backups, checksum verification, off-site copy hooks, restore drills, and remaining production hardening</b></p>
  <p>
    <a href="BACKUP_RESTORE.md">English</a> |
    <a href="../../th/docs/operations/BACKUP_RESTORE.md">ไทย</a> |
    <a href="../../zh-CN/docs/operations/BACKUP_RESTORE.md">简体中文</a>
  </p>
</div>

---

> **Audience:** SRE / Operations, database engineers
> **Scope:** the `ims` database in `ims-timescaledb`. The separate `eap_backup` database is a restored plant copy and is not covered by these scripts.
> **Recovery targets:** RTO under 15 minutes and RPO under 1 hour are **targets**, not measured guarantees. With daily-or-manual `pg_dump`, the achievable RPO is the time since the last successful backup.

---

## 1. What ships today

| Command | Script | What it does |
| --- | --- | --- |
| `make backup` | `scripts/backup-db.sh` (Windows: `scripts/backup-db.ps1`) | Runs `pg_dump -Z 6` inside the container, copies the gzip out with `docker cp`, validates gzip, encrypts with `scripts/backup-crypto.js`, removes the plaintext, writes `backups/ims_backup_<timestamp>.sql.gz.enc` plus `.sha256`, optionally copies/uploads off-site, and purges `ims_backup_*` older than 30 days. |
| `make restore FILE=<path>` | `scripts/restore-db.sh` | Accepts `.sql.gz` or `.sql.gz.enc`. For encrypted files it verifies the adjacent `.sha256` when present, refuses a mismatch, decrypts to a private temporary file, tests gzip, asks for confirmation, then restores into the **live** `ims` database. |
| `node scripts/backup-crypto.js …` | `scripts/backup-crypto.js` | `encrypt`, `decrypt`, or `sha256` using OpenSSL-compatible `Salted__` AES-256-CBC with PBKDF2-HMAC-SHA256 (200000 iterations). |
| `./scripts/dr-test.sh backup-restore` | `scripts/dr-test.sh` | Backs up `ims`, restores into a throwaway database `ims_dr_test` and compares them. Never touches the live database. |
| `./scripts/dr-verify-restore.sh …` | `scripts/dr-verify-restore.sh` | Compares tables, columns, indexes, constraints, triggers, extensions, continuous aggregates and policies between two databases, and brackets row counts. Exits non-zero on any mismatch. |
| `node scripts/production-assurance.js --profile=dr` | `scripts/production-assurance.js` | Runs the DR drills and writes one JSON result to `docs/evidence/runtime/`. |

**Shipped in the repository:** AES-256-CBC encryption at rest with PBKDF2-HMAC-SHA256, SHA-256 sidecar checksums, automatic plaintext deletion, optional off-site directory copy with checksum verification, optional upload hook, and restore-side checksum/decryption support. Keys can come from `BACKUP_ENCRYPTION_KEY`, `BACKUP_ENCRYPTION_KEY_FILE`, or the default gitignored `secrets/backup-encryption.key`; scripts fail closed if the key is missing unless `BACKUP_ALLOW_UNENCRYPTED=1` is set explicitly for an emergency.

**Not configured by the repository:** no cloud bucket, remote credentials, or immutable off-site destination is configured by default. Off-site copy runs only when `BACKUP_OFFSITE_DIR` or `BACKUP_OFFSITE_UPLOAD_CMD` is set. There is **no WAL archiving or point-in-time recovery (PITR)**. `./backups/` and `secrets/` are ignored by git; losing the encryption key makes encrypted backups unrecoverable.

---

## 2. Take a backup

### 2.1 Configure the encryption key

Create the default key once, keep an offline copy outside the backup media, and restrict access to the owner:

```bash
mkdir -p secrets
openssl rand -base64 32 > secrets/backup-encryption.key
chmod 600 secrets/backup-encryption.key
```

`secrets/backup-encryption.key` is gitignored. Never store the key in git or alongside backups. To use another location or CI secret, set `BACKUP_ENCRYPTION_KEY_FILE` (path) or `BACKUP_ENCRYPTION_KEY` (process environment only; do not put the passphrase in `.env`). Backups fail closed when no key is available.

### 2.2 Run the backup

```bash
make backup
ls -lh backups/   # ims_backup_YYYYmmdd_HHMMSS.sql.gz.enc and .sha256
```

On Windows, `make backup` calls `scripts/backup-db.ps1`; on POSIX shells it calls `scripts/backup-db.sh`. Both scripts read `POSTGRES_USER` and `POSTGRES_DB` from `.env` (falling back to `ims_admin` and `ims`), write the dump inside the container, copy it out with `docker cp`, verify gzip, encrypt it, delete the plaintext `.sql.gz`, and append progress/errors to `backups/backup.log`. Node is required on `PATH` for encryption and checksums.

### 2.3 Enable off-site copy

Set at least one target before relying on off-site protection:

```bash
# Mounted share, external disk, or UNC path; copied and checksum-verified by the script
export BACKUP_OFFSITE_DIR=/mnt/offsite/ims-backups

# Or an upload hook that receives BACKUP_FILE and BACKUP_SHA256_FILE
export BACKUP_OFFSITE_UPLOAD_CMD='rclone copy "$BACKUP_FILE" remote:ims-backups && rclone copy "$BACKUP_SHA256_FILE" remote:ims-backups'
```

The hook runs only after the encrypted local file and `.sha256` are written; a non-zero exit fails the backup. Use a remote account that cannot delete older versions, and verify the uploaded checksum independently.

---

## 3. Restore, and prove the restore

### 3.1 Rehearse first (safe)

```bash
./scripts/dr-test.sh backup-restore
```

The drill restores into `ims_dr_test` and runs `dr-verify-restore.sh`. Row counts alone do not prove a restore: a TimescaleDB restore can drop constraints, indexes or continuous aggregates while row counts still match. That is why the verifier compares the catalog.

The live database keeps ingesting during the dump, so exact row equality is not expected. For each actively written hypertable, the restored count must fall inside the counts taken just before and just after the dump:

$$\text{Count}_{\text{before}} \le \text{Count}_{\text{restored}} \le \text{Count}_{\text{after}}$$

To exercise the encrypted artifact itself, verify its checksum, decrypt it to a private temporary path, and test gzip before restoring:

```bash
node scripts/backup-crypto.js sha256 backups/ims_backup_YYYYmmdd_HHMMSS.sql.gz.enc
node scripts/backup-crypto.js decrypt backups/ims_backup_YYYYmmdd_HHMMSS.sql.gz.enc /tmp/ims_restore_test.sql.gz
gzip -t /tmp/ims_restore_test.sql.gz
rm -f /tmp/ims_restore_test.sql.gz
```

### 3.2 Restore over the live database (destructive)

```bash
make restore FILE=backups/ims_backup_YYYYmmdd_HHMMSS.sql.gz.enc
```

`restore-db.sh` verifies the `.sha256` sidecar for encrypted backups, decrypts to a temporary file, checks gzip, and asks for confirmation before overwriting `ims`. Stop the writers first (`node-red`, `alarm-api`) so nothing writes during the restore. Start them again afterwards and check them with `make verify`.

---

## 4. Production hardening and remaining gaps

1. **Off-site destination and credentials.** The copy/upload hooks are shipped, but an actual remote/immutable destination and credentials are deployment-specific and must be configured. Test a restore from the off-site copy, not just from the local `backups/` directory.
2. **Key custody.** Keep the encryption key off the backup host or in a secret manager with restricted access, and document rotation. A backup encrypted with a lost key is useless. The current default key file lives at `secrets/backup-encryption.key` and must be protected with host ACLs and backed up separately.
3. **Scheduling and alerting.** The repository does not install a scheduler; use Windows Task Scheduler, cron, or a systemd timer, and alert when the newest encrypted backup is older than the RPO target or when a backup run exits non-zero. On Windows, `scripts/backup-db.ps1` is Task Scheduler friendly and logs to `backups/backup.log`.
4. **Point-in-time recovery**, only if the one-hour RPO target is not enough. This needs `wal_level=replica`, `archive_mode=on` and an `archive_command` added to the TimescaleDB command line in `docker-compose.yaml`. It also needs a base backup (`pg_basebackup`) and archive storage. It is not configured today.

---

## 5. Related

- `docs/operations/DR_TEST_PLAN.md` covers the drill plan and pass criteria.
- `docs/operations-runbook.md` covers the day-to-day operations that surround a restore.

---

[⬅️ Back to Operations Runbook](../operations-runbook.md) | [<img src="../assets/icons/home.svg" width="18" align="center" /> Main Repository](../../README.md)
