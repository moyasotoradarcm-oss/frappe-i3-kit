# Usuario MCP de rol mínimo

Nota de despliegue — leer en la i3 antes de exponer `/api/v2/mcp` por Tailscale.
Corresponde al paso del blueprint: "Verificar que los permisos de rol del usuario
MCP estén bien antes de exponer por Tailscale."

## Principio

El agente MCP (frappe/frappe-claude-plugin, login del browser como usuario desk)
opera SIEMPRE con los roles de UN usuario Frappe dedicado. Jamás System Manager,
jamás el admin del site.

## Creación (en la i3, vía Desk)

1. **Nuevo rol** `MCP Agente` (Autorizaciones > Roles):
   - `Ficha Cliente`: read, write
   - `Cotizacion`: read, write, create, print
   - `Cotizacion Linea`: no requiere rol propio (tabla hija, hereda)
   - `Contact` / `Lead` / `Campaign` (frappe/crm): read
   - NO "System Manager", NO "All", NO permiso de eliminar doctypes.
2. **Usuario** `mcp@geosolve.local`:
   - First: `MCP`, Last: `Agente`
   - Role: `MCP Agente` (y nada más; opcionalmente `Guest` si el plugin lo pide)
   - Contraseña larga aleatoria (`openssl rand -base64 24`), almacenada en un
     vault — no en este repo.
   - `bench set-config -g` no aplica aquí; la clave va en el cliente MCP.

## Verificación antes de exponer (checklist, en orden)

- [ ] Login con `mcp@geosolve.local` en `https://crm.geosolve.local` → solo ve
      sus doctypes; `System Settings` y `User` no aparecen en su desk.
- [ ] Como ese usuario: intentar borrar una `Cotizacion` → debe FALLAR.
- [ ] Intentar leer `Admin Comercial`/notas permlevel 1 de otros → debe FALLAR.
- [ ] `docker exec` al contenedor: `bench get-permissions` (o UI de permisos)
      confirma que `MCP Agente` no tiene "System Manager" ni "All".
- [ ] Endpoint MCP: probar con `frappe-claude-plugin` logueado con `mcp@...`
      ANTES de habilitar Tailscale; registrar qué tools expone.
- [ ] Tailscale: reenvío solo hacia 127.0.0.1:8090 del contenedor;
      el puerto NO va en la LAN pública (ver docker-compose.yml).

## Rotación

- Contraseña del usuario MCP: rotar trimestralmente o ante cualquier fuga.
  El cliente MCP debe leerla de un secreto (env/vault), no de config plano.
- Si el agente se queda a medias en una `Cotizacion` (estado "Enviada" sin
  confirmación humana), el rol humano `Ventas` revisa el log de actividad de
  `mcp@geosolve.local` en Desk (Activity Log).
