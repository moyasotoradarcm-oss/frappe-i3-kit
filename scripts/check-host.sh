#!/usr/bin/env bash
# check-host.sh — Gating ANTES de tocar nada en la i3.
# Correr como el usuario que levantará Docker. Solo lee; no muta.
# Uso: bash scripts/check-host.sh
set -uo pipefail

ok()   { printf '  [OK]   %s\n' "$1"; }
warn() { printf '  [WARN] %s\n' "$1"; }
fail() { printf '  [FAIL] %s\n' "$1"; }

echo "=== Gating — i3 (Acer, 4GB RAM, SSD 128GB, Debian 14) ==="

# 1. Arquitectura (ARM vs x86). Acer i3 => x86_64, pero confirmamos imágenes.
arch="$(uname -m)"
echo "Arquitectura: $arch"
case "$arch" in
  x86_64|amd64) ok "x86_64 — imágenes estándar (mariadb:10.8, redis:7, frappe/bench version-15)" ;;
  aarch64)      warn "ARM64 — usar variantes -arm64 / -linux/arm64 de cada image" ;;
  *)            fail "Arquitectura no soportada: $arch" ;;
esac

# 2. RAM: 4GB reales. Frappe v15 corre en 4GB; ERPNext completo NO.
free_gb="$(awk '/MemTotal/{printf "%d", $2/1024/1024}' /proc/meminfo)"
echo "RAM total: ${free_gb} GB"
if [ "${free_gb:-0}" -ge 4 ]; then
  ok "RAM >= 4 GB — viable para Frappe CRM sin ERPNext"
else
  fail "RAM < 4 GB — insuficiente para Frappe"
fi

# 3. Disco: solo hay un disco (SSD 128GB). Confirmar >10GB libres y que no se desborde.
#    Layout del blueprint: /microsd/frappe. Override: BASE_DIR=/otra/ruta bash check-host.sh
BASE="${BASE_DIR:-/microsd/frappe}"
echo "Base de trabajo: $BASE"
if [ -d "$BASE" ] || [ -d "$(dirname "$BASE")" ]; then
  df -BG "$(dirname "$BASE")" 2>/dev/null | tail -1 | awk '{printf "  Disco: %s libres de %s en %s\n", $4, $2, $6}'
  free_blocks="$(df -BG "$(dirname "$BASE")" | tail -1 | awk '{print $4}')"
  free_blocks="${free_blocks%G}"
  if [ "${free_blocks:-0}" -ge 10 ]; then ok "Disco >= 10 GB libres"
  else warn "Disco < 10 GB libres — Frappe+Docker+DB puede no caber (30-45 GB aprox.)"; fi
else
  warn "Ruta base $BASE no existe aún — se creará en el Paso 1"
fi

# 4. Docker + compose
for t in docker; do
  if command -v "$t" >/dev/null 2>&1; then ok "$t instalado: $(command -v $t)"; else fail "$t no está instalado (sudo apt install docker.io docker-compose-plugin)"; fi
done
docker version --format '{{.Server.Version}}' 2>/dev/null >/dev/null && ok "daemon Docker accesible" || warn "daemon Docker no accesible (¿sudo? ¿corriendo?)"

# 5. Tailscale
if command -v tailscale >/dev/null 2>&1; then
  tailscale status 2>/dev/null | grep -q "online" && ok "Tailscale online" || warn "Tailscale presente pero no online (tailscale up)"
else warn "Tailscale no instalado (acceso web al CRM + MCP)"; fi

# 6. Cron
if crontab -l 2>/dev/null | grep -q .; then ok "crontab del usuario presente"; else warn "sin crontab todavía (la crea install-cron.sh)"; fi

# 7. Anthropic key (gating 3)
if [ -n "${ANTHROPIC_API_KEY:-}" ]; then ok "ANTHROPIC_API_KEY en entorno"
else warn "ANTHROPIC_API_KEY no visible — se cargará en frappe.conf (ver RUNBOOK)"; fi

echo
echo "=== Gating resuelto: 1,2,3 => pasar a Code. 4 (Meta), 5 (Twilio) => Paso 5, pueden llegar después ==="
