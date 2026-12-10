"""Purchase Receipt doc_events, against the installed ERPNext.

- on_submit ``fabric_length_propagation_pr.propagate_fabric_length``: must not break submit.
- on_cancel ``pr_cancel_reset_barcode.reset_printed_qty_on_cancel``: zeroes
  ``Bin.custom_barcodes_printed_qty`` for the receipt's item/warehouse pairs, and only those.
"""

import unittest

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

	@unittest.expectedFailure
	def test_batch_has_the_width_field_fabric_propagation_writes(self):
		"""KNOWN GAP, remove expectedFailure once fixed.

		propagate_fabric_length copies Purchase Receipt Item.custom_width_cm to
		Batch.custom_width_cm, but the app ships no such Batch field (production has none either),
		so every copy fails and is only written to the Error Log.
		"""
		self.assertTrue(frappe.get_meta("Batch").has_field("custom_width_cm"))
