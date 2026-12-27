# RUNBOOK — Frappe CRM en la i3 (Acer, 4 GB RAM, SSD 128 GB, Debian 14, tapa cerrada 24/7)

Este runbook es la secuencia copy-paste, de arriba a abajo, para desplegar y operar el CRM.
El layout en disco sigue el blueprint: todo persistente vive en `/microsd/frappe/`.

Conveniones:
- Los bloques `bash` se pegan tal cual en la i3.
- `CAMBIAR` = valor que debes sustituir. Ningún secreto va en este archivo:
  las contraseñas viven en `.env` y la clave de IA en `frappe.conf` (nunca en `.env`).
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

> **Convención de volúmenes (importante):** `FRAPE_DATA_DIR` en el `.env` es la
> **BASE** (`/microsd/frappe`), y cada servicio del compose le pega su subcarpeta
> (`${FRAPE_DATA_DIR}/mariadb-data`, `.../redis-data`, `.../frappe-bench`). Nunca
> apuntes los 3 servicios a la misma carpeta: si colapsan sobre la base, los
> archivos de Frappe se escriben encima de los de MariaDB (incidencia del 26/12).
> Verificación rápida: `sudo docker inspect $(sudo docker compose ps -q) -f '{{.Name}}: {{range .Mounts}}{{.Source}} => {{.Destination}} {{end}}'`
> debe mostrar una subcarpeta distinta por contenedor.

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

Línea de paso 7 (clave de IA): si salta `[WARN] llm_api_key no visible`, no pasa nada —
se cargará en `frappe.conf` en la Etapa 2 con `bench set-config -g` (ver sección "Clave de IA").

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
▶ MUTA: inicializa el bench, crea el site, instala `crm` y `ficha`, migra y fija la clave IA.

> En la i3, `mario` NO está en el grupo `docker`: **cada comando `docker` va con `sudo`.**
> Los secretos se extraen del `.env` local (host) y se pasan al contenedor; no se re-escapan.

Accede al shell bench del contenedor:
```bash
sudo docker compose exec -it frappe bash
cd /home/frappe/frappe-bench
```

Inicializa el bench si aún no lo está (crea `apps/` + `sites/`; sin esto `new-site` no existe).
Dos flags son obligatorios en el contenedor de i3:
- `--ignore-exist` → el dir de bind-mount `/microsd/frappe/frappe-bench` pre-existe en el host.
- `--skip-redis-config-generation` → el contenedor `frappe/bench:latest` **no trae el binario `redis-server`**,
  así que la generación por defecto de `redis_config` crashea (exit 127) y desciende al rollback.
```bash
bench init --frappe-branch version-16 --no-procfile --ignore-exist --skip-redis-config-generation .
```

Al saltar la generación de redis, `bench init` deja en `sites/common_site_config.json` los defaults de
localhost (`redis://127.0.0.1:13000` / `:11000`), que **no son alcanzables dentro del contenedor**
(`127.0.0.1` ahí es el contenedor, no el servicio `redis`). `new-site` fallaría. Antes de crear el
site, reescribe las 3 keys (`redis_cache`, `redis_queue`, `redis_socketio`) a `redis://redis:6379`
(nombre del servicio del compose + puerto 6379):
```bash
sed -i -e 's#redis://127.0.0.1:13000#redis://redis:6379#g' \
       -e 's#redis://127.0.0.1:11000#redis://redis:6379#g' \
       sites/common_site_config.json
grep -n 'redis_' sites/common_site_config.json   # las 3 líneas deben decir redis://redis:6379
```

Crea el site. En este bench el comando es **`new-site`** (`create-site` no existe; el `new-site --help`
confirma los flags `--db-name`, `--db-host`, `--db-port`, `--db-user`, `--db-password`,
`--db-root-password` y `--admin-password`). Acepta `--force` (fuerza restaurar si el site/DB ya
existe), pero en la creación inicial **no** lo pongas. Extrae los secretos del `.env` del host
(en i3, antes de entrar al contenedor):
```bash
# EN EL HOST (i3), no dentro del contenedor:
cd ~/frappe-i3
DBPW=$(grep '^DB_PASSWORD=' .env | cut -d= -f2-)
ROOTPW=$(grep '^DB_ROOT_PASSWORD=' .env | cut -d= -f2-)
ADMPW=$(grep '^ADMIN_PASSWORD=' .env | cut -d= -f2-)
# luego ejecuta desde el host: $DBPW/$ROOTPW/$ADMPW se expanden en el shell
# del host ANTES de entrar al contenedor. NO escapes el $ (el contenedor no
# tiene esas variables). --db-root-username root evita que pregunte nada.
# IMPORTANTE en la i3: la imagen de MariaDB pre-crea la BD `crm` (MYSQL_DATABASE),
# así que la PRIMERA vez sale "Database crm already exists ... pass --force".
# Añade --force al final del comando de new-site para que tire la BD vacía,
# la recree e instale el esquema de Frappe.
sudo docker compose exec frappe bash -lc \
  "cd /home/frappe/frappe-bench && \
   bench new-site crm.geosolve.local \
     --db-name crm --db-host mariadb --db-port 3306 \
     --db-root-username root --db-user crm --db-password \"$DBPW\" \
     --db-root-password \"$ROOTPW\" --admin-password \"$ADMPW\" --force"
```

Instala la app CRM de Frappe:
```bash
bench get-app crm            # rama version-16 por defecto de get-app
bench install-app crm
```

Instala la app custom `ficha`. El bench está bind-montado al host
(`/home/frappe/frappe-bench` = `/microsd/frappe/frappe-bench`), así que basta un
`cp` de host directo a la carpeta `apps/` (no hace falta `docker cp`):
```bash
# EN EL HOST (i3): la app ficha está en /microsd/frappe/custom/ficha (la copió bootstrap.sh)
sudo cp -r /microsd/frappe/custom/ficha /microsd/frappe/frappe-bench/apps/ficha
# dentro del contenedor:
bench install-app ficha
```

Migra y fíjate que los doctypes quedaron:
```bash
bench migrate
bench list-apps                 # debe listar: frappe, crm, ficha
```

Clave de IA → `frappe.conf` (NO en `.env`). La app usa la interfaz
**OpenAI-compatible**, así que sirve con Gemini (gratis), DeepSeek, Qwen, Groq u OpenAI.

Configuración Gemini (gratis, sin tarjeta):
```bash
# clave: crea una gratis en https://aistudio.google.com (Google AI Studio) → Get API key
bench set-config -g llm_api_key '<tu-clave-gemini>'
bench set-config -g llm_base_url 'https://generativelanguage.googleapis.com/v1beta/openai/'
bench set-config -g llm_model 'gemini-3.5-flash-lite'
```

Para otro proveedor (ej. DeepSeek), cambia solo `llm_base_url` y `llm_model`:
```bash
# bench set-config -g llm_api_key '<clave-deepseek>'
# bench set-config -g llm_base_url 'https://api.deepseek.com'
# bench set-config -g llm_model 'deepseek-chat'
```

> `llm_model` es opcional: si no lo pones, la app usa `gemini-3.5-flash-lite` por defecto.

Sales del contenedor:
```bash
exit
```

---

## Reconexión a la i3 (WiFi, IP inestable)

La i3 va por **WiFi**, por lo que su IP puede cambiar. Dos formas de entrar desde el Mac:
```bash
ssh mario@192.168.100.25     # IP directa (puede dejar de responder si cambió)
ssh mario@debianMM.local     # mDNS (confiable; hostname = debianMM). Preferir este.
```
Si `debianMM.local` no resuelve, `ping -c1 debianMM.local` o abre el navegador en
`http://debianMM.local:8090`. Para que el mDNS resuelva en el Mac puede hacer falta
`sudo avahi-daemon start` (paquete `avahi`), o `brew install avahi && brew services start avahi`.

La i3 va con la tapa cerrada y **en suspensión bloqueada** (targets de sueño enmascarados):
`sudo systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target`.
Verifica: `systemctl is-enabled sleep.target` → `masked`. Si la i3 "se va", casi siempre es
el enmascarado; revívalo antes de pensar que el stack cayó.
Fija el IP con una reserva DHCP en el router (o IP estática) para no perseguir el cambio.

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

Arrancar el web server (gunicorn):
- El contenedor `frappe` corre en modo `sleep infinity`; el web NO se levanta solo.
- Tras `docker compose restart frappe` o reinicio de la i3, hay que volver a arrancarlo:
```bash
# 1) Matar gunicorn a medias (si hay; || true evita error si no)
sudo docker compose exec frappe bash -lc "pkill -f 'gunicorn.*frappe' || true"
# 2) Que la raíz (/) sirva al sitio (sin esto, / da 404; el sitio vive en /crm-axionlab)
sudo docker compose exec frappe bash -lc "cd /home/frappe/frappe-bench && bench set-config -g default_site crm-axionlab"
# 3) Levantar el web (1 worker; 4 GB RAM en la i3). Log en gunicorn-web.log.
sudo docker compose exec -d frappe bash -lc "cd /home/frappe/frappe-bench && exec env/bin/gunicorn -b 0.0.0.0:80 -w 1 -t 120 frappe.app:application > /home/frappe/frappe-bench/gunicorn-web.log 2>&1"
# 4) Verificar (espera ~25 s; primera vez compila)
sleep 25 && curl -s -o /dev/null -w 'HTTP %{http_code} (raiz)\n' http://127.0.0.1:8090 && curl -s -o /dev/null -w 'HTTP %{http_code} (sitio directo)\n' http://127.0.0.1:8090/crm-axionlab
# Esperado: HTTP 200 (o 302) en ambas
# Si NO: sudo docker compose exec frappe tail -n 40 /home/frappe/frappe-bench/gunicorn-web.log
```
> Módulo WSGI correcto: `frappe.app:application` (punto, NO `frappe_app`). El botón "Analizar con IA" corre por este web server.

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
[x] Etapa 2: set-config -g llm_api_key / llm_base_url / llm_model aplicadas
[x] Etapa 3: roles Ventas + Admin Comercial; client script activo; mcp-user checklist OK
[x] Etapa 3: botón "Analizar con IA" genera alert verde
[x] Etapa 4: cron instalado; backup.sh manual genera archivo en /microsd/frappe/backups/
```
