// Instalar en Frappe: Datos > Client Script > Doctype "Ficha Cliente".
frappe.ui.form.on("Ficha Cliente", {
    refresh(frm) {
        if (!frm.doc.name || frm.is_new()) return;
        frm.add_button(__("Analizar con IA"), () => {
            frappe.call({
                method: "ficha.api.analizar",
                args: { ficha_id: frm.doc.name },
                freeze: true,
                freeze_msg: __("Analizando con IA..."),
                callback: (r) => {
                    const res = r.message;
                    if (typeof res === "string" && res.startsWith("Analisis v")) {
                        frappe.show_alert({
                            title: __("Analisis generado"),
                            message: res,
                            indicator: "green",
                        });
                        frm.reloadDoc();
                    } else {
                        frappe.show_alert({
                            message: __(res || "Error al ejecutar el analisis"),
                            indicator: "red",
                        });
                    }
                },
            });
        }, 1);
    },
});
