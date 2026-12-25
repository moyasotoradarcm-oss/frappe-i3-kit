from frappe.model.document import Document


class CotizacionLinea(Document):
    def on_update(self):
        qty = float(self.get("cantidad") or 0)
        precio = float(self.get("precio") or 0)
        self.importe = round(qty * precio, 2)
