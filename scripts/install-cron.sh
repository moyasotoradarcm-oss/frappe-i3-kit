#!/usr/bin/env bash
# install-cron.sh — Programa el backup nocturno. Idempotente.
# Ajusta BACKUP_DIR/BENCH_DIR/SITE en backup.sh ANTES de correr esto.
set -euo pipefail

CRON_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MARK="# frappe-crm-backup"
# 23:30 por defecto; ajusta con CRON_SCHEDULE="0 2 * * *" si prefieres medianoche.
CRON_SCHEDULE="${CRON_SCHEDULE:-30 23 * * *}"
BACKUP_CMD="$CRON_DIR/backup.sh >> $CRON_DIR/backup.log 2>&1 $MARK"

existing="$(crontab -l 2>/dev/null || true)"
cleaned="$(printf '%s\n' "$existing" | grep -vF "$MARK" || true)"
newlines="$(printf '%s\n' "$cleaned" "$CRON_SCHEDULE $BACKUP_CMD" | sed -e '/^$/N;/\n$/d')"
printf '%s\n' "$newlines" | crontab -

echo "Cron instalado:"
crontab -l | grep -F "$MARK" || true
echo "(log: $CRON_DIR/backup.log)"
