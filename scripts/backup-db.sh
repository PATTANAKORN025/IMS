#!/usr/bin/env bash
# IMS database backup. pg_dump writes a gzipped plain-SQL dump inside the
# container (-Z) and docker cp copies the file out, so the bytes never pass
# through a host pipe or shell encoding. Role and database come from .env.
#
# Dumps are encrypted at rest with scripts/backup-crypto.js (AES-256-CBC,
# PBKDF2-HMAC-SHA256, OpenSSL-compatible Salted__ format), then the plaintext
# .sql.gz is removed and a .sha256 checksum is written. Configure the key via
# BACKUP_ENCRYPTION_KEY, BACKUP_ENCRYPTION_KEY_FILE, or the default gitignored
# secrets/backup-encryption.key.
#
# Optional off-site copy:
#   BACKUP_OFFSITE_DIR         directory/UNC/mounted remote share to copy into
#   BACKUP_OFFSITE_UPLOAD_CMD  shell hook run with BACKUP_FILE and
#                              BACKUP_SHA256_FILE exported (rclone/aws/etc.)
set -euo pipefail
# Git Bash on Windows rewrites /tmp/... arguments into host paths; docker exec needs them verbatim.
export MSYS_NO_PATHCONV=1

cd "$(dirname "$0")/.."
ROOT="$(pwd)"

env_value() { # read KEY from .env without sourcing it
  [ -f .env ] || return 0
  sed -n "s/^$1=//p" .env 2>/dev/null | tail -n 1 | sed -e "s/^['\"]//" -e "s/['\"]\$//"
}
setting_value() { # process env takes precedence over .env
  local key="$1"
  local val="${!key:-}"
  if [ -n "$val" ]; then
    printf '%s' "$val"
  else
    env_value "$key"
  fi
}

DB_USER="${POSTGRES_USER:-$(env_value POSTGRES_USER)}"
DB_NAME="${POSTGRES_DB:-$(env_value POSTGRES_DB)}"
DB_USER="${DB_USER:-ims_admin}"
DB_NAME="${DB_NAME:-ims}"

CONTAINER="ims-timescaledb"
BACKUP_DIR="${BACKUP_DIR:-./backups}"
RETENTION_DAYS="${RETENTION_DAYS:-30}"
MAX_WAIT_SECONDS="${MAX_WAIT_SECONDS:-600}"
TIMESTAMP=$(date +%Y%m%d_%H%M%S)
FILENAME="ims_backup_${TIMESTAMP}.sql.gz"
TMP="/tmp/${FILENAME}"
DEST="${BACKUP_DIR}/${FILENAME}"
CRYPTO_SCRIPT="${ROOT}/scripts/backup-crypto.js"

if ! command -v node >/dev/null 2>&1; then
  echo "ERROR: node not found on PATH; required for backup encryption/checksums." >&2
  exit 1
fi

ALLOW_UNENCRYPTED="$(setting_value BACKUP_ALLOW_UNENCRYPTED || true)"
if [ "${ALLOW_UNENCRYPTED:-0}" != "1" ] && [ -z "${BACKUP_ENCRYPTION_KEY:-}" ]; then
  if [ -z "${BACKUP_ENCRYPTION_KEY_FILE:-}" ]; then
    KEY_FILE_FROM_ENV="$(env_value BACKUP_ENCRYPTION_KEY_FILE || true)"
    BACKUP_ENCRYPTION_KEY_FILE="${KEY_FILE_FROM_ENV:-${ROOT}/secrets/backup-encryption.key}"
  fi
  if [ ! -f "$BACKUP_ENCRYPTION_KEY_FILE" ]; then
    echo "ERROR: backup encryption key not configured. Create ${ROOT}/secrets/backup-encryption.key, set BACKUP_ENCRYPTION_KEY_FILE, or set BACKUP_ENCRYPTION_KEY. Set BACKUP_ALLOW_UNENCRYPTED=1 only for an explicit unencrypted emergency backup." >&2
    exit 1
  fi
  export BACKUP_ENCRYPTION_KEY_FILE
fi

mkdir -p "$BACKUP_DIR"

echo "Checking if container ${CONTAINER} is running and ready..."
START_TIME=$(date +%s)
CONTAINER_READY=0

while [ $(( $(date +%s) - START_TIME )) -lt "$MAX_WAIT_SECONDS" ]; do
  if [ -n "$(docker ps -q --filter "name=^${CONTAINER}\$" --filter status=running)" ]; then
    if docker exec "$CONTAINER" pg_isready -U "$DB_USER" -d "$DB_NAME" >/dev/null 2>&1; then
      CONTAINER_READY=1
      break
    fi
  fi
  REMAINING=$(( MAX_WAIT_SECONDS - ($(date +%s) - START_TIME) ))
  echo "Waiting for ${CONTAINER} to become ready... (${REMAINING}s remaining)"
  sleep 10
done

if [ "$CONTAINER_READY" -ne 1 ]; then
  echo "ERROR: ${CONTAINER} did not become ready within ${MAX_WAIT_SECONDS}s." >&2
  exit 1
fi

INCOMPLETE_FILE=""
cleanup_backup() {
  if [ -n "$INCOMPLETE_FILE" ]; then rm -f "$INCOMPLETE_FILE"; fi
  docker exec "$CONTAINER" rm -f "$TMP" >/dev/null 2>&1 || true
}
trap cleanup_backup EXIT

echo "Backing up ${DB_NAME} to ${DEST}..."
INCOMPLETE_FILE="$DEST"
docker exec "$CONTAINER" pg_dump -U "$DB_USER" -d "$DB_NAME" -Z 6 -f "$TMP"
docker cp "${CONTAINER}:${TMP}" "$DEST"
docker exec "$CONTAINER" rm -f "$TMP" >/dev/null 2>&1 || true
gzip -t "$DEST"

FINAL_DEST="$DEST"
if [ "${ALLOW_UNENCRYPTED:-0}" != "1" ]; then
  ENC_DEST="${DEST}.enc"
  INCOMPLETE_FILE="$ENC_DEST"
  node "$CRYPTO_SCRIPT" encrypt "$DEST" "$ENC_DEST"
  if [ ! -s "$ENC_DEST" ]; then
    echo "ERROR: encrypted backup ${ENC_DEST} is missing or empty." >&2
    exit 1
  fi
  rm -f "$DEST"
  INCOMPLETE_FILE=""
  FINAL_DEST="$ENC_DEST"
  echo "Encrypted: ${FINAL_DEST}"
else
  INCOMPLETE_FILE=""
  echo "WARNING: BACKUP_ALLOW_UNENCRYPTED=1 -- backup left unencrypted at ${FINAL_DEST}" >&2
fi

HASH="$(node "$CRYPTO_SCRIPT" sha256 "$FINAL_DEST")"
SHA_DEST="${FINAL_DEST}.sha256"
printf '%s  %s\n' "$HASH" "$(basename "$FINAL_DEST")" > "$SHA_DEST"
echo "Checksum: ${SHA_DEST} (${HASH})"

OFFSITE_DONE=0
OFFSITE_DIR="$(setting_value BACKUP_OFFSITE_DIR || true)"
if [ -n "$OFFSITE_DIR" ]; then
  mkdir -p "$OFFSITE_DIR"
  OFFSITE_FILE="${OFFSITE_DIR}/$(basename "$FINAL_DEST")"
  OFFSITE_SHA="${OFFSITE_FILE}.sha256"
  cp -p "$FINAL_DEST" "$OFFSITE_FILE"
  cp -p "$SHA_DEST" "$OFFSITE_SHA"
  OFFSITE_HASH="$(node "$CRYPTO_SCRIPT" sha256 "$OFFSITE_FILE")"
  if [ "$OFFSITE_HASH" != "$HASH" ]; then
    rm -f "$OFFSITE_FILE" "$OFFSITE_SHA"
    echo "ERROR: off-site copy checksum mismatch for ${OFFSITE_FILE}." >&2
    exit 1
  fi
  echo "Off-site copy verified: ${OFFSITE_FILE}"
  OFFSITE_DONE=1
fi

UPLOAD_CMD="$(setting_value BACKUP_OFFSITE_UPLOAD_CMD || true)"
if [ -n "$UPLOAD_CMD" ]; then
  BACKUP_FILE="$FINAL_DEST" BACKUP_SHA256_FILE="$SHA_DEST" sh -c "$UPLOAD_CMD"
  echo "Off-site upload command completed"
  OFFSITE_DONE=1
fi

if [ "$OFFSITE_DONE" -ne 1 ]; then
  echo "WARN: no off-site target configured (BACKUP_OFFSITE_DIR or BACKUP_OFFSITE_UPLOAD_CMD); encrypted backup is local only" >&2
fi

echo "Done: ${FINAL_DEST}"

# Delete backups/checksums older than the retention period
find "$BACKUP_DIR" -maxdepth 1 -name 'ims_backup_*' -mtime +"$RETENTION_DAYS" -delete
