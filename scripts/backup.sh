#!/usr/bin/env bash
# backup.sh — Backup nocturno: db + archivos + segunda línea en GitHub.
# Ajustar las rutas al despliegue real.
set -euo pipefail

# ---- Ajusta estas variables a tu i3 -------------------------------------
# Layout del blueprint: /microsd/frappe. Override: BENCH_DIR=... bash backup.sh
BENCH_DIR="${BENCH_DIR:-/microsd/frappe/frappe-bench}"     # carpeta bench
SITE="${SITE:-crm.geosolve.local}"                        # nombre del site
BACKUP_DIR="${BACKUP_DIR:-/microsd/frappe/backups}"         # destino de respaldos
REPO_DIR="${REPO_DIR:-/microsd/frappe/frappe-bench}"        # repo git a empujar
RETENTION_DAYS="${RETENTION_DAYS:-7}"                       # retención
KEEP_GIT_PUSH="${KEEP_GIT_PUSH:-1}"                         # 1 = git push diario
# ---------------------------------------------------------------------------

TS="$(date +%Y%m%d_%H%M%S)"
mkdir -p "$BACKUP_DIR"

log() { echo "[$(date '+%F %T')] $*"; }

# 1) Backup de Frappe (db + private files) vía bench
#    El site corre dentro de Docker; bench está en el host contra el stack Docker,
#    así que `bench backup` apunta a la BD por red. Ajusta --mariadb-host si hace falta.
log "bench backup $SITE -> $BACKUP_DIR"
( cd "$BENCH_DIR" && bench backup --file-path "$BACKUP_DIR" 2>&1 ) || {
  log "bench backup falló; usando mysqldump en el contenedor"
  DBPW="$(cd "$BENCH_DIR" && bench get-config db_password 2>/dev/null || true)"
  docker exec frappe-mariadb sh -c \
    "mysqldump -uroot -p\"${DBPW:-}\" --all-databases" | \
    gzip > "$BACKUP_DIR/${SITE}_all_${TS}.sql.gz"
  log "mysqldump -> $BACKUP_DIR/${SITE}_all_${TS}.sql.gz"
}

# 2) Retención: borrar respaldos con más de RETENTION_DAYS
log "limpiando respaldos > $RETENTION_DAYS días"
find "$BACKUP_DIR" -maxdepth 1 -type f \( -name '*.sql.gz' -o -name '*.frappe.tar.gz' -o -name '*.tgz' \) \
  -mtime +"$RETENTION_DAYS" -print -delete 2>/dev/null || true

# 3) Segunda línea de respaldo: git push diario del repo
if [ "$KEEP_GIT_PUSH" = "1" ]; then
  log "git push del repo (segunda línea de respaldo)"
  if git -C "$REPO_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    ( cd "$REPO_DIR" && git add -A && \
      git -c commit.gpgsign=false commit -m "backup: snapshot $(date -u +%Y-%m-%dT%H:%M:%SZ)" --allow-empty -q && \
      git push 2>&1 ) || log "AVISO: git push falló (¿sin red? ¿sin remote?) — revisar"
  else
    log "AVISO: $REPO_DIR no es un repo git — saltando git push"
  fi
fi

log "backup terminado: $TS"
