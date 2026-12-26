# RUNBOOK — Frappe CRM en la i3 (Acer, 4 GB RAM, SSD 128 GB, Debian 14, tapa cerrada 24/7)

Este runbook es la secuencia copy-paste, de arriba a abajo, para desplegar y operar el CRM.
El layout en disco sigue el blueprint: todo persistente vive en `/microsd/frappe/`.

Conveniones:
- Los bloques `bash` se pegan tal cual en la i3.
- `CAMBIAR` = valor que debes sustituir. Ningún secreto va en este archivo:
  las contraseñas viven en `.env` y la clave Anthropic en `frappe.conf` (nunca en `.env`).
- Gating del blueprint: **cada paso que muta confirma antes** (marcado `▶ MUTA`).
  Si algo se desvía del blueprint, detente y pregunta antes de improvisar.
- Todo corre como el usuario que levanta Docker (en el blueprint, el usuario del i3, no root).

## Layout en disco (blueprint)
```
/microsd/frappe/
├── mariadb-data/     # volúmenes de MariaDB
├── redis-data/       # volúmenes de Redis (AOF)
├── frappe-bench/     # repo bench (frappe + apps)  → git push a GitHub (segunda línea)
├── backups/          # respaldos, retención 7 días
└── custom/ficha/     # app custom "ficha" (Ficha Cliente + Cotización + IA)
```

---

## Etapa 0 — Gating (read-only, no muta)

**Flujo recomendado (2 líneas):** clona el kit y corre `bootstrap.sh`. Este crea
`/microsd/frappe/*`, copia la app `ficha` a `/microsd/frappe/custom/ficha` y, al
final, ejecuta `check-host.sh` (solo lectura). Idempotente: puede repetirse.

```bash
git clone https://github.com/moyasotoradarcm-oss/frappe-i3-kit.git frappe-i3
bash frappe-i3/scripts/bootstrap.sh
```

**Si ya tienes el kit en disco** (ej. copiado por otro medio) o quieres solo el
pre-flight sin mutar nada:

```bash
cd /ruta/donde/dejaste/frappe-i3
bash scripts/check-host.sh
```

> Solo lectura: `check-host.sh` no crea ni borra nada. `bootstrap.sh` sí muta
> (crea directorios y copia archivos), pero es idempotente y no toca el `.env`,
> la base de datos ni los contenedores.

Línea de paso 1 (Anthropic): si salta `[WARN] ANTHROPIC_API_KEY no visible`, no pasa nada —
se cargará en `frappe.conf` en la Etapa 2 con `bench set-config -g`.

---

## Etapa 1 — Stack Docker (MariaDB + Redis + Frappe bench)
▶ MUTA: crea directorios, genera `.env` y levanta los contenedores.

```bash
# 1) Directorios persistentes del layout
sudo mkdir -p /microsd/frappe/{mariadb-data,redis-data,frappe-bench,backups,custom}

# 2) .env a partir del ejemplo (NUNCA se commitea; ya existe .gitignore que lo excluye)
cd /ruta/donde/dejaste/frappe-i3
[ -f .env ] || cp .env.example .env

# 3) Genera contraseñas robustas (base64 24 bytes ≈ 32 caracteres)
openssl rand -base64 24   # usa el resultado para DB_ROOT_PASSWORD
openssl rand -base64 24   # usa el resultado para DB_PASSWORD
```
Edita `.env` y reemplaza cada `CHANGE_ME` (DB_ROOT_PASSWORD, DB_PASSWORD).
La contraseña de admin **no** va en `.env`: se fija una sola vez en `bench new-site` (Etapa 2).

Pin de la imagen del bench (el blueprint pide fijar digest, no `:latest`):
```bash
docker manifest inspect frappe/bench:latest
# 1) copia el sha256 del digest y fija en .env:  FRAPE_BENCH_IMAGE=frappe/bench@sha256:<...>
```
Nota: Frappe v16 NO se elige por la tag de la imagen (no existe `frappe-16`),
sino con `bench init --frappe-branch version-16` en la Etapa 2.

Levanta el stack (healthchecks + depends_on service_healthy; puertos solo en 127.0.0.1:8090):
```bash
cd /ruta/donde/dejaste/frappe-i3
docker compose up -d
docker compose ps          # los tres (mariadb, redis, frappe) deben quedar healthy
docker compose logs -f frappe   # espera a que bench arranque (primera vez compila)
```
Verificación rápida del sitio web (solo localhost, acceso real por Tailscale):
```bash
curl -sSf http://127.0.0.1:8090 >/dev/null && echo "HTTP 200 — Frappe sirve en 127.0.0.1:8090"
```

---

## Etapa 2 — Site + apps (dentro del contenedor bench)
▶ MUTA: crea el site, instala `crm` y `ficha`, migra y fija la clave IA.

Accede al shell bench del contenedor:
```bash
docker compose exec frappe bash
cd /home/frappe/frappe-bench
```

Crea el site (el admin password se fija **una sola vez aquí**):
```bash
bench new-site crm.geosolve.local --db-name crm --admin-password 'CAMBIAR:password_seguro'
```

Instala la app CRM de Frappe:
```bash
bench get-app crm
bench install-app crm
```

Instala la app custom `ficha` (apunta al layout del blueprint):
```bash
bench get-app /microsd/frappe/custom/ficha   # si falla: bench install-app ficha tras clonarla en apps/
bench install-app ficha
```

Migra y fíjate que los doctypes quedaron:
```bash
bench migrate
bench list-apps                 # debe listar: frappe, crm, ficha
```

Clave de IA → `frappe.conf` (NO en `.env`):
```bash
bench set-config -g anthropic_api_key 'sk-ant-...'
# opcional, cambia el modelo por defecto (claude-haiku-4-5):
# bench set-config -g anthropic_model claude-haiku-4-5
```

Sales del contenedor:
```bash
exit
```

---

## Etapa 3 — Desk (web, por Tailscale)
▶ MUTA: roles, cliente script y usuario MCP. Se hace en la UI, no por terminal.

Accede vía Tailscale: `http://127.0.0.1:8090` (túnel) o la IP de Tailscale de la i3.

```
1) Roles: Datos > Role > crea "Ventas" y "Admin Comercial"
   (los permisos de los doctypes ya están definidos en ficha/*.json).
2) Cliente Script: Datos > Client Script > nuevo
   - DocType: "Ficha Cliente"
   - pega el contenido de  ficha/client_script.js
   - Activo: sí  →  guarda
3) Usuario MCP: sigue mcp-user.md (rol "MCP Agente" mínimo, NUNCA System Manager/admin).
   Corre la checklist de verificación de mcp-user.md ANTES de exponer /api/v2/mcp por Tailscale.
```

Prueba de IA end-to-end: abre una Ficha Cliente con un PDF adjunto → botón "Analizar con IA".
Éxito = alert verde "Analisis vN guardado (modelo ..., output ... tokens)".

---

## Etapa 4 — Respaldos y cron
▶ MUTA: programa el cron y valida un respaldo manual.

```bash
cd /ruta/donde/dejaste/frappe-i3

# 4a) Cron nocturno (idempotente; por defecto 30 23 * * *).
#     Si tu BENCH_DIR/SITE/BACKUP_DIR difieren, ajusta las variables de backup.sh antes.
bash scripts/install-cron.sh
crontab -l | grep frappe-crm-backup

# 4b) Respaldo manual de validación (debe correr a mano antes de confiar en el cron)
bash scripts/backup.sh
ls -lh /microsd/frappe/backups/
```
Retención: 7 días. Segunda línea: `git push` diario del repo bench (KEEP_GIT_PUSH=1).
Verifica el log de respaldo: `tail -n 40 frappe-i3/scripts/backup.log` (lo crea install-cron.sh).

---

## Operación y rollback

Reiniciar solo el stack:
```bash
cd /ruta/donde/dejaste/frappe-i3
docker compose ps            # estado
docker compose restart frappe
docker compose logs -f frappe
```

Restaurar un respaldo de bench:
```bash
docker compose exec frappe bash -lc "
  cd /home/frappe/frappe-bench &&
  bench restore /microsd/frappe/backups/<archivo_respaldo> --site crm.geosolve.local
"
```

Rotación trimestral del usuario MCP (según mcp-user.md):
```bash
# desde el host: resetea la contraseña del usuario MCP en Frappe (Datos > User)
# y actualiza la entrada del vault; revisa el Activity Log con rol "Ventas".
```

---

## Checklist final antes de dar por desplegado
```
[x] Etapa 0: check-host.sh sin [FAIL]
[x] Etapa 1: 3 contenedores healthy; digest fijado en .env
[x] Etapa 2: bench list-apps muestra crm y ficha; migrate sin errores
[x] Etapa 2: set-config -g anthropic_api_key aplicada
[x] Etapa 3: roles Ventas + Admin Comercial; client script activo; mcp-user checklist OK
[x] Etapa 3: botón "Analizar con IA" genera alert verde
[x] Etapa 4: cron instalado; backup.sh manual genera archivo en /microsd/frappe/backups/
```
