#!/usr/bin/env bash
set -euo pipefail

if [ -z "${1:-}" ]; then
    echo "Usage: ./restore-db.sh <backup-file.sql.gz|backup-file.sql.gz.enc>"
    exit 1
fi

BACKUP_FILE="$1"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

env_value() { # read KEY from .env without sourcing it
  [ -f "$ROOT/.env" ] || return 0
  sed -n "s/^$1=//p" "$ROOT/.env" 2>/dev/null | tail -n 1 | sed -e "s/^['\"]//" -e "s/['\"]\$//"
}
DB_USER="${POSTGRES_USER:-$(env_value POSTGRES_USER)}"
DB_NAME="${POSTGRES_DB:-$(env_value POSTGRES_DB)}"
DB_USER="${DB_USER:-ims_admin}"
DB_NAME="${DB_NAME:-ims}"

RESTORE_FILE="$BACKUP_FILE"
TMP_DECRYPTED=""
cleanup() {
  if [ -n "$TMP_DECRYPTED" ]; then rm -f "$TMP_DECRYPTED"; fi
}
trap cleanup EXIT

if [ "${BACKUP_FILE##*.}" = "enc" ]; then
  SHA_FILE="${BACKUP_FILE}.sha256"
  if [ -f "$SHA_FILE" ]; then
    EXPECTED_HASH="$(awk 'NR==1 {print $1}' "$SHA_FILE")"
    ACTUAL_HASH="$(node "${ROOT}/scripts/backup-crypto.js" sha256 "$BACKUP_FILE")"
    if [ "$EXPECTED_HASH" != "$ACTUAL_HASH" ]; then
      echo "ERROR: checksum mismatch for ${BACKUP_FILE}; refusing to restore." >&2
      exit 1
    fi
    echo "Checksum verified: ${ACTUAL_HASH}"
  else
    echo "WARNING: ${SHA_FILE} not found; skipping checksum verification." >&2
  fi
  TMP_DECRYPTED="$(mktemp "${TMPDIR:-/tmp}/ims_restore_XXXXXX.sql.gz")"
  node "${ROOT}/scripts/backup-crypto.js" decrypt "$BACKUP_FILE" "$TMP_DECRYPTED"
  RESTORE_FILE="$TMP_DECRYPTED"
fi

gzip -t "$RESTORE_FILE"

echo "⚠️  This will OVERWRITE the current database ${DB_NAME}. Press Ctrl+C to cancel, or Enter to continue."
read -r

gunzip -c "$RESTORE_FILE" | docker compose --project-directory "$ROOT" exec -T timescaledb psql -U "$DB_USER" "$DB_NAME"

echo "Restore complete. Verify with: docker compose exec timescaledb psql -U ${DB_USER} ${DB_NAME} -c '\dt'"
