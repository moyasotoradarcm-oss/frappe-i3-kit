#!/usr/bin/env bash
# bootstrap.sh — Etapa 0 del kit frappe-i3 (se corre EN LA I3)
#
# Precondición: el kit ya fue clonado (git clone <repo> frappe-i3)
# Uso:  bash frappe-i3/scripts/bootstrap.sh
#
# Idempotente: puede repetirse; solo crea/actualiza lo necesario.

set -euo pipefail

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"   # raiz del kit
BASE="${BASE_DIR:-/microsd/frappe}"

echo "▶ [1/3] Estructura de datos en ${BASE}"
sudo mkdir -p \
  "${BASE}/mariadb-data" \
  "${BASE}/redis-data" \
  "${BASE}/frappe-bench" \
  "${BASE}/backups" \
  "${BASE}/custom"

echo "▶ [2/3] App custom 'ficha' -> ${BASE}/custom/ficha"
if [ -d "${SRC}/ficha" ]; then
  sudo cp -r "${SRC}/ficha" "${BASE}/custom/ficha"
  echo "   OK: $(find "${SRC}/ficha" -type f | wc -l | tr -d ' ') archivos de ficha colocados"
else
  echo "ERROR: no encuentro ${SRC}/ficha (¿el clon del kit está completo?)" >&2
  exit 1
fi

echo "▶ [3/3] Etapa 0: check-host.sh (solo lectura, no muta nada)"
bash "${SRC}/scripts/check-host.sh"

echo ""
echo "✔ bootstrap completado."
echo "  Siguiente paso: RUNBOOK.md — Etapa 1 (stack Docker), con gating '▶ MUTA'."
