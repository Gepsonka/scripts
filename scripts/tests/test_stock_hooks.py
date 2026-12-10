"""Purchase Receipt doc_events, against the installed ERPNext.

- on_submit ``fabric_length_propagation_pr.propagate_fabric_length``: copies the receipt row's
  width to the batches the receipt created, and must not break submit.
- on_cancel ``pr_cancel_reset_barcode.reset_printed_qty_on_cancel``: zeroes
  ``Bin.custom_barcodes_printed_qty`` for the receipt's item/warehouse pairs, and only those.
"""

import frappe
from erpnext.stock.doctype.purchase_receipt.test_purchase_receipt import make_purchase_receipt
from erpnext.stock.utils import get_or_make_bin

from scripts.tests.utils import WAREHOUSE, ERPNextTestSuite, make_item


def printed_qty(item_code, warehouse=WAREHOUSE):
	return frappe.db.get_value(
		"Bin", {"item_code": item_code, "warehouse": warehouse}, "custom_barcodes_printed_qty"
	)


class TestPurchaseReceiptHooks(ERPNextTestSuite):
	def test_submit_runs_the_fabric_hook_without_errors(self):
		item = make_item("SCRIPTS-TEST-PR-SUBMIT")
		pr = make_purchase_receipt(item_code=item.name, qty=5, rate=100)
		self.assertEqual(pr.docstatus, 1)

	def test_cancel_resets_printed_barcodes_of_the_receipts_items_only(self):
		received = make_item("SCRIPTS-TEST-PR-RECEIVED")
		other = make_item("SCRIPTS-TEST-PR-OTHER")
		pr = make_purchase_receipt(item_code=received.name, qty=5, rate=100)

		get_or_make_bin(other.name, WAREHOUSE)
		for item_code in (received.name, other.name):
			frappe.db.set_value(
				"Bin", {"item_code": item_code, "warehouse": WAREHOUSE}, "custom_barcodes_printed_qty", 5
			)

		pr.reload()
		pr.cancel()

		self.assertEqual(printed_qty(received.name), 0)
		self.assertEqual(printed_qty(other.name), 5)

	def test_submit_copies_the_width_to_the_received_batch(self):
		# Batch.custom_width_cm ships as a fixture. Without it every copy failed into the Error Log.
		item = make_item(
			"SCRIPTS-TEST-PR-FABRIC",
			has_batch_no=1,
			create_new_batch=1,
			batch_number_series="SCRIPTS-TEST-FABRIC-.#####",
		)
		pr = make_purchase_receipt(item_code=item.name, qty=5, rate=100, do_not_save=True)
		pr.items[0].custom_width_cm = 150
		pr.insert()
		pr.submit()

		batches = frappe.get_all(
			"Batch",
			filters={"reference_doctype": "Purchase Receipt", "reference_name": pr.name},
			fields=["item", "custom_width_cm"],
		)
		self.assertEqual([(b.item, b.custom_width_cm) for b in batches], [(item.name, 150)])
