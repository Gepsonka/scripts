"""Item and Item Price customizations, against the installed ERPNext.

- ``CustomItem`` (override_doctype_class): 6-digit item codes, typed codes kept, the item code
  registered as a CODE-39 barcode, duplicate codes refused.
- ``CustomItemPrice`` (override_doctype_class): template items may have prices.
- ``get_item_details_patch`` (before_request): a variant without a price gets its template's,
  through the same call a Sales Invoice makes when an item is picked.
"""

import unittest

import frappe

from scripts.overrides.item import CustomItem
from scripts.overrides.item_price import CustomItemPrice
from scripts.tests.utils import (
	COMPANY,
	CUSTOMER,
	PRICE_LIST,
	WAREHOUSE,
	ERPNextTestSuite,
	make_item,
	make_item_price,
	make_template_and_variant,
)
from scripts.utils.item_naming import get_next_item_code


class TestCustomItem(ERPNextTestSuite):
	def test_item_class_is_overridden(self):
		self.assertIsInstance(make_item("SCRIPTS-TEST-CLASS"), CustomItem)

	def test_item_without_code_gets_the_next_six_digit_code(self):
		expected = get_next_item_code()
		self.assertRegex(expected, r"^\d{6}$")

		first = make_item()
		second = make_item()

		self.assertEqual((first.name, first.item_code), (expected, expected))
		self.assertEqual(second.name, str(int(expected) + 1).zfill(6))

	def test_typed_code_is_kept_and_trimmed(self):
		item = make_item("  SCRIPTS-TEST-TYPED  ")
		self.assertEqual((item.name, item.item_code), ("SCRIPTS-TEST-TYPED", "SCRIPTS-TEST-TYPED"))

	def test_variant_gets_a_six_digit_code_instead_of_the_template_abbreviation(self):
		template, variant = make_template_and_variant()
		self.assertRegex(variant.name, r"^\d{6}$")
		self.assertEqual(variant.item_code, variant.name)
		self.assertEqual(variant.variant_of, template.name)

	def test_duplicate_typed_code_is_refused(self):
		make_item("SCRIPTS-TEST-DUP")
		with self.assertRaises((frappe.DuplicateEntryError, frappe.ValidationError)):
			make_item("SCRIPTS-TEST-DUP")

	def test_item_code_is_registered_once_as_a_code39_barcode(self):
		item = make_item("SCRIPTS-TEST-BC")
		self.assertEqual(
			[(b.barcode, b.barcode_type, b.uom) for b in item.barcodes],
			[("SCRIPTS-TEST-BC", "CODE-39", item.stock_uom)],
		)

		# Saving again runs ERPNext's barcode validation on the stored row and must not add another.
		item.reload()
		item.description = "saved again"
		item.save()
		self.assertEqual(
			[(b.barcode, b.barcode_type) for b in item.barcodes], [("SCRIPTS-TEST-BC", "CODE-39")]
		)

	def test_numeric_item_can_be_saved_again(self):
		item = make_item()
		item.reload()
		item.description = "saved again"
		item.save()
		self.assertEqual([b.barcode for b in item.barcodes], [item.name])

	@unittest.expectedFailure
	def test_typed_code_outside_code39_can_be_saved_again(self):
		"""KNOWN BUG, remove expectedFailure once fixed.

		A typed code with lowercase letters or ``_`` is stored as a CODE-39 barcode, which CODE-39
		cannot encode. The first save passes (the row is added after ERPNext's validation), every
		later save fails with "Barcode ... is not a valid CODE-39 code". Production has no such
		item yet (all codes are numeric or upper case).
		"""
		item = make_item("Scripts-test-lower")
		item.reload()
		item.description = "saved again"
		item.save()


class TestCustomItemPrice(ERPNextTestSuite):
	def test_item_price_class_is_overridden(self):
		item = make_item("SCRIPTS-TEST-IP")
		self.assertIsInstance(make_item_price(item.name, 10), CustomItemPrice)

	def test_override_still_replaces_an_erpnext_method(self):
		# If ERPNext renames the method, the override silently stops doing anything.
		from erpnext.stock.doctype.item_price.item_price import ItemPrice

		self.assertTrue(callable(getattr(ItemPrice, "validate_item_template", None)))

	def test_template_item_can_have_a_price(self):
		# Stock ERPNext refuses this ("Item Price cannot be created for the template item").
		template, _variant = make_template_and_variant()
		price = make_item_price(template.name, 123)
		self.assertEqual(frappe.db.get_value("Item Price", price.name, "item_code"), template.name)


class TestVariantPriceFromTemplate(ERPNextTestSuite):
	"""The path that broke on the v16.61 upgrade: picking an item on a Sales Invoice."""

	def setUp(self):
		# What the before_request hook does in every web worker.
		from scripts.overrides.get_item_details_patch import install

		install()

	def pick_item_on_sales_invoice(self, item_code):
		currency = frappe.get_cached_value("Price List", PRICE_LIST, "currency")
		invoice = frappe.get_doc(
			{
				"doctype": "Sales Invoice",
				"company": COMPANY,
				"customer": CUSTOMER,
				"currency": currency,
				"conversion_rate": 1,
				"selling_price_list": PRICE_LIST,
				"price_list_currency": currency,
				"plc_conversion_rate": 1,
				"items": [{"item_code": item_code, "qty": 1, "warehouse": WAREHOUSE}],
			}
		)
		invoice.process_item_selection(item_idx=1, reset_item_details=True, parentfield="items")
		return invoice.items[0]

	def test_patch_is_installed(self):
		import erpnext.stock.get_item_details as gid

		from scripts.overrides import get_item_details_patch

		self.assertIs(gid.get_item_price, get_item_details_patch.get_item_price)

	def test_variant_without_price_gets_the_template_price(self):
		template, variant = make_template_and_variant()
		make_item_price(template.name, 123)

		row = self.pick_item_on_sales_invoice(variant.name)
		self.assertEqual(row.price_list_rate, 123)

	def test_variant_price_wins_over_the_template_price(self):
		template, variant = make_template_and_variant()
		make_item_price(template.name, 123)
		make_item_price(variant.name, 99)

		row = self.pick_item_on_sales_invoice(variant.name)
		self.assertEqual(row.price_list_rate, 99)
