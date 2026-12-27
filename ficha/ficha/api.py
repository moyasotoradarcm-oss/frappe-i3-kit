"""Analisis IA de una Ficha Cliente.

Hace una llamada a un proveedor LLM con la ficha + sus archivos adjuntos y
guarda el resultado en `analisis_ia` (texto) + historial versionado en
"Historial Analisis".

Proveedor multi-idioma (interfaz OpenAI-compatible): Gemini, DeepSeek,
Qwen/Alibaba, Groq, OpenRouter u OpenAI. La clave y el endpoint se leen de
`frappe.conf` (configurados con `bench set-config -g`), nunca estan en el
codigo. Tres claves de config:
  llm_api_key   -> tu clave del proveedor (ej. clave de Google AI Studio)
  llm_base_url  -> endpoint OpenAI-compatible (vacio = OpenAI por defecto)
  llm_model     -> nombre del modelo (ej. gemini-3.5-flash-lite)
"""

import frappe
from frappe import _


SYSTEM_PROMPT = (
    "Eres el asistente de analisis comercial de GeoSolve (geosolve.com). "
    "Analiza la ficha de cliente que te paso y devuelv UN solo documento en "
    "Markdown, en espanol, con estos rubros: (1) resumen ejecutivo; "
    "(2) analisis de capacidad y contexto del cliente; "
    "(3) productos/servicios mas relevantes para el (sensores de gas, "
    "monitoreo, deteccion de metano, servicios de geolocalizacion o "
    "Google Maps Platform segun aplique); (4) riesgos de la venta o "
    "seguimiento; (5) proxima accion recomendada. Cita la fuente del "
    "dato entre corchetes como [nombre_archivo.pdf]. No inventes datos: "
    "si no hay evidencia, dice 'sin dato disponible'."
)


def _llm_config():
    """Lee las 3 claves de config. Devuelve (api_key, base_url, model)."""
    api_key = frappe.conf.get("llm_api_key")
    if not api_key:
        frappe.throw(
            _(
                "Falta configurar llm_api_key. Corre en el i3: "
                "bench set-config -g llm_api_key <clave>"
            )
        )
    base_url = frappe.conf.get("llm_base_url") or None
    model = frappe.conf.get("llm_model") or "gemini-3.5-flash-lite"
    return api_key, base_url, model


def _llm_complete(system_prompt: str, user_prompt: str, model: str):
    """Hace la llamada LLM por la interfaz OpenAI-compatible y devuelve (texto, usage)."""
    import openai

    client = openai.OpenAI(
        api_key=frappe.conf.get("llm_api_key"),
        base_url=(frappe.conf.get("llm_base_url") or None),
    )
    resp = client.chat.completions.create(
        model=model,
        max_tokens=4096,
        messages=[
            {"role": "system", "content": system_prompt},
            {"role": "user", "content": user_prompt},
        ],
    )
    text = (resp.choices[0].message.content or "").strip()
    usage = getattr(resp, "usage", None)
    return text, usage


def _extract_text_from_file(file_doc):
    """Extrae texto de un adjunto. PDF -> pypdf; texto -> directo; imagen -> marcador."""
    filename = (file_doc.file_name or "").lower()
    filepath = frappe.get_site_path("files", file_doc.file_name)

    if filename.endswith(".pdf"):
        try:
            from pypdf import PdfReader

            reader = PdfReader(filepath)
            pages = []
            for page in reader.pages[:50]:
                text = page.extract_text() or ""
                if text.strip():
                    pages.append(text)
            return "\n".join(pages)
        except Exception as e:
            return f"[No se pudo leer {file_doc.file_name}: {e}]"

    if filename.startswith((".txt", ".csv", ".md")):
        with open(filepath, "r", encoding="utf-8", errors="replace") as f:
            return f.read(200_000)

    return f"[Adjunto {file_doc.file_name}: formato no soportado para lectura directa (imagen/audio).]"


def _gather_attachments(ficha_id):
    files = frappe.get_all(
        "File",
        filters={
            "attached_to_doctype": "Ficha Cliente",
            "attached_to_name": ficha_id,
            "is_private": 0,
        },
        fields=["name", "file_name"],
        limit=20,
    )
    parts = []
    for f in files:
        doc = frappe.get_doc("File", f.name)
        parts.append(
            f"--- FICHA: {f.file_name} ---\n{_extract_text_from_file(doc)}"
        )
    return "\n\n".join(parts), [f.file_name for f in files]


def build_prompt(ficha, active_params, attachments_text):
    lines = [
        f"CLIENTE: {ficha.get('nombre_cliente') or 'desconocido'}",
        f"RUT: {ficha.get('rut') or '-'}",
        f"SECTOR: {ficha.get('sector') or '-'}",
        f"TIPO: {ficha.get('tipo') or '-'}",
        f"CONTACTO: {ficha.get('contacto') or '-'} / {ficha.get('email') or '-'} / {ficha.get('telefono') or '-'}",
        f"FUENTE: {ficha.get('fuente') or '-'}",
        f"ESTADO ACTUAL: {ficha.get('estado') or '-'}",
        f"Vendedor responsable: {ficha.get('vendedor_responsable') or '-'}",
        f"Ultimo contacto: {ficha.get('ultimo_contacto') or '-'}",
        "",
        "NOTAS INTERNAS:",
        str(ficha.get("notas_internas") or "ninguna"),
        "",
        "CONDICIONES COMERCIALES:",
        str(ficha.get("condiciones_comerciales") or "ninguna"),
        "",
        "RIESGOS CONOCIDOS:",
        str(ficha.get("riesgos_conocidos") or "ninguno"),
        "",
        "REFERENCIAS INTERNAS:",
        str(ficha.get("referencias_internas") or "ninguna"),
        "",
        "PARAMETROS ACTIVOS DE ANALISIS (debes cubrir todos):",
    ]
    if active_params:
        lines += [f"- {p}" for p in active_params]
    else:
        lines.append("- (ninguno: usa tu criterio)")
    lines += ["", "DOCUMENTOS ADJUNTOS (cita la fuente):"]
    lines.append(attachments_text or "(sin adjuntos)")
    return "\n".join(lines)


@frappe.whitelist()
def analizar(ficha_id: str) -> str:
    ficha = frappe.get_doc("Ficha Cliente", ficha_id)
    ficha.check_permission("read")

    active_params = [
        p.get("param")
        for p in (ficha.get("parametros") or [])
        if p.get("activo")
    ]

    attachments_text, file_names = _gather_attachments(ficha_id)
    if not active_params and not file_names and not ficha.get("notas_internas"):
        frappe.throw(
            _("Agrega al menos un parametro de analisis, un adjunto o notas internas antes de analizar.")
        )

    api_key, base_url, model = _llm_config()
    prompt = build_prompt(ficha, active_params, attachments_text)

    analysis, usage = _llm_complete(SYSTEM_PROMPT, prompt, model)
    if not analysis:
        frappe.throw(_("El proveedor de IA no devolvio analisis. Revisa llm_api_key / llm_model."))

    version = int(ficha.get("version_analisis") or 0) + 1

    # Archiva la version anterior (la ya guardada en `analisis_ia`)
    prior = ficha.get("analisis_ia")
    if prior:
        frappe.get_doc(
            {
                "doctype": "Historial Analisis",
                "ficha": ficha.name,
                "version": version - 1,
                "analisis": prior,
                "modelo": model,
                "fecha": frappe.utils.now_datetime(),
            }
        ).insert(ignore_permissions=True)

    ficha.analisis_ia = analysis
    ficha.fecha_analisis = frappe.utils.now_datetime()
    ficha.version_analisis = version
    ficha.save(ignore_permissions=True)
    frappe.db.commit()

    return (
        f"Analisis v{version} guardado "
        f"(modelo {model}, output {getattr(usage, 'completion_tokens', '?')} tokens)."
    )
