import frappe
from frappe.model.document import Document


class Cotizacion(Document):
    def on_update(self):
        for line in (self.get("lineas") or []):
            qty = float(line.get("cantidad") or 0)
            precio = float(line.get("precio") or 0)
            line.importe = round(qty * precio, 2)
        self.recalcular_totales()

    def recalcular_totales(self):
        subtotal = sum(float(l.get("importe") or 0) for l in (self.get("lineas") or []))
        subtotal = round(subtotal, 2)
        self.subtotal = subtotal
        descuento_pct = float(self.get("descuento") or 0)
        total = subtotal * (1 - descuento_pct / 100.0)
        self.total = round(total, 2)
