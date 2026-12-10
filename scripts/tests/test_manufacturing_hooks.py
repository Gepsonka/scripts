"""Work Order and BOM doc_events, against the installed ERPNext.

- Work Order validate ``wo_overrides.work_order_validate``: required items from the BOM.
- Work Order before_validate / before_save (``main_scripts``): must not break a plain save.
- Work Order on_submit ``work_order_block_when_including_template``: no template items.
- BOM before_naming ``bom_autoname.bom_autoname``: ``BOM-{item}-{finishing}-{hash}`` for items
  under "Products", ERPNext's own naming for everything else.
"""

import unittest

import frappe
from erpnext.manufacturing.doctype.production_plan.test_production_plan import make_bom
from erpnext.manufacturing.doctype.work_order.test_work_order import make_wo_order_test_record

from scripts.scripts.work_order_scripts.work_order_block_when_including_template import (
	work_order_block_when_including_template,
)
from scripts.tests.utils import (
	COMPANY,
	ERPNextTestSuite,
	company_currency,
	make_item,
	make_template_and_variant,
)


def make_test_bom(fg_code, rm_code, rm_qty=2, **item_properties):
	fg = make_item(fg_code, **item_properties)
	rm = make_item(rm_code)
	bom = make_bom(item=fg.name, raw_materials=[rm.name], rm_qty=rm_qty, rate=10, currency=company_currency())
	return fg, rm, bom


class TestWorkOrderHooks(ERPNextTestSuite):
	def setUp(self):
		self.fg, self.rm, self.bom = make_test_bom("SCRIPTS-TEST-WO-FG", "SCRIPTS-TEST-WO-RM", rm_qty=2)

	def make_work_order(self, qty, **args):
		return make_wo_order_test_record(
			production_item=self.fg.name,
			bom_no=self.bom.name,
			qty=qty,
			stock_uom=self.fg.stock_uom,
			**args,
		)

	def test_validate_sets_required_items_from_the_bom(self):
		wo = self.make_work_order(3, do_not_submit=True)
		self.assertEqual([(r.item_code, r.required_qty) for r in wo.required_items], [(self.rm.name, 6)])

		wo.qty = 4
		wo.save()
		self.assertEqual([(r.item_code, r.required_qty) for r in wo.required_items], [(self.rm.name, 8)])

	def test_work_order_with_plain_items_can_be_submitted(self):
		wo = self.make_work_order(1)
		self.assertEqual(wo.docstatus, 1)

	def test_template_in_required_items_blocks_submit(self):
		template, variant = make_template_and_variant()

		with self.assertRaises(frappe.ValidationError):
			work_order_block_when_including_template(
				frappe._dict(required_items=[frappe._dict(item_code=self.rm.name), frappe._dict(item_code=template.name)])
			)

		# variants and plain items are fine
		work_order_block_when_including_template(
			frappe._dict(required_items=[frappe._dict(item_code=self.rm.name), frappe._dict(item_code=variant.name)])
		)


class TestBomNaming(ERPNextTestSuite):
	def test_bom_outside_products_keeps_erpnext_naming(self):
		fg, _rm, bom = make_test_bom("SCRIPTS-TEST-BOM-FG", "SCRIPTS-TEST-BOM-RM")
		self.assertEqual(bom.name, f"BOM-{fg.name}-001")

	@unittest.expectedFailure
	def test_bom_of_a_products_item_is_named_after_its_finishing(self):
		"""KNOWN BUG, remove expectedFailure once fixed.

		bom_autoname runs as a before_naming doc_event, but Frappe's set_new_name resets
		doc.name to None right after before_naming, so BOM.autoname always wins and the
		custom name never applies. Production has no BOM for a Products item yet.
		"""
		if not frappe.db.exists("Item Group", "Products"):
			frappe.get_doc(
				{"doctype": "Item Group", "item_group_name": "Products", "parent_item_group": "All Item Groups"}
			).insert()
		finishing = frappe.get_doc(
			{"doctype": "Kidolgozas", "kidolgozas_name": "SCRIPTS-TEST-KID", "company": COMPANY}
		).insert()
		fg = make_item("SCRIPTS-TEST-PROD-FG", item_group="Products")
		rm = make_item("SCRIPTS-TEST-PROD-RM")

		bom = make_bom(
			item=fg.name, raw_materials=[rm.name], rate=10, currency=company_currency(), do_not_save=True
		)
		bom.kidolgozasok = finishing.name
		bom.insert()

		self.assertRegex(bom.name, rf"^BOM-{fg.name}-{finishing.name}-\w{{4}}$")
