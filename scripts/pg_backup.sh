#!/usr/bin/env bash
#
# Nightly PostgreSQL backup for WalletCore.
#   - Dumps the DB from the running Docker Compose "db" service
#   - Compresses with gzip
#   - Keeps only the last N days (rotation)
#
# Run manually to test:   ./pg_backup.sh
# Scheduled via cron:      see scripts/crontab.example
#
# Override any value with an env var, e.g.:
#   RETENTION_DAYS=14 ./pg_backup.sh

set -euo pipefail

# ---- config (override via env) ---------------------------------------------
BACKUP_DIR="${BACKUP_DIR:-$HOME/backups}"
RETENTION_DAYS="${RETENTION_DAYS:-7}"
DB_USER="${DB_USER:-wallet}"
DB_NAME="${DB_NAME:-walletcore}"
COMPOSE_DIR="${COMPOSE_DIR:-$HOME/walletcore}"   # where WalletCore's docker-compose.yml lives
# ----------------------------------------------------------------------------

log() { echo "[$(date -Is)] $*"; }

timestamp="$(date +%Y%m%d_%H%M%S)"
outfile="${BACKUP_DIR}/walletcore_${timestamp}.sql.gz"

mkdir -p "$BACKUP_DIR"
log "starting backup -> ${outfile}"

# pg_dump runs *inside* the db container; we stream it out and gzip on the host.
# --clean --if-exists makes the dump safe to restore onto an existing DB.
docker compose -f "${COMPOSE_DIR}/docker-compose.yml" exec -T db \
  pg_dump -U "$DB_USER" -d "$DB_NAME" --clean --if-exists \
  | gzip > "$outfile"

# Guard against a silent empty dump (e.g. container was down).
if [[ ! -s "$outfile" ]]; then
  log "ERROR: backup file is empty — removing and failing"
  rm -f "$outfile"
  exit 1
fi

log "backup OK ($(du -h "$outfile" | cut -f1))"

# Rotation: delete dumps older than the retention window.
deleted="$(find "$BACKUP_DIR" -name 'walletcore_*.sql.gz' -mtime "+${RETENTION_DAYS}" -print -delete | wc -l | tr -d ' ')"
log "rotation: removed ${deleted} backup(s) older than ${RETENTION_DAYS} days"

log "current backups:"
ls -1sh "$BACKUP_DIR"/walletcore_*.sql.gz 2>/dev/null || true

# ---------------------------------------------------------------------------
# RESTORE (for reference — run by hand when you actually need it):
#   gunzip -c walletcore_YYYYMMDD_HHMMSS.sql.gz \
#     | docker compose -f "$COMPOSE_DIR/docker-compose.yml" exec -T db \
#       psql -U wallet -d walletcore
# ---------------------------------------------------------------------------
