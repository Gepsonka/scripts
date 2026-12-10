"""Shared fixtures for the tests of the app's ERPNext customizations.

These are integration tests: they run against the real Frappe/ERPNext the production image
is built from (CI installs the pinned versions), so an upstream change that breaks one of
our overrides or hooks fails CI on the upgrade PR instead of in production.

Importing ``erpnext.tests.utils`` bootstraps ERPNext's standard test records once per site
(``_Test Company``, ``_Test Warehouse - _TC``, ``_Test Supplier``, ``_Test Customer``,
``_Test Price List``, ...). ``ERPNextTestSuite`` rolls the database back after every test.

Item codes used here contain only CODE-39 characters (A-Z, 0-9, ``-``): ``CustomItem`` adds
the item code as a CODE-39 barcode, which ERPNext validates whenever the item is saved again.
"""

import frappe
from erpnext.tests.utils import ERPNextTestSuite

COMPANY = "_Test Company"
WAREHOUSE = "_Test Warehouse - _TC"
CUSTOMER = "_Test Customer"
PRICE_LIST = "_Test Price List"
# Not under "Products", so BOMs of these items keep ERPNext's own naming.
ITEM_GROUP = "_Test Item Group"
SIZE_ATTRIBUTE = "SCRIPTS-TEST-SIZE"


def make_item(item_code=None, **properties):
	"""Insert an Item. Without ``item_code``, ``CustomItem.autoname`` picks the next 6-digit code."""
	values = {
		"doctype": "Item",
		"item_group": ITEM_GROUP,
		"stock_uom": "Nos",
		"is_stock_item": 1,
		**properties,
	}
	if item_code:
		values.update(item_code=item_code, item_name=item_code.strip())
	item = frappe.get_doc(values)
	if item.is_stock_item and not item.get("item_defaults"):
		item.append("item_defaults", {"company": COMPANY, "default_warehouse": WAREHOUSE})
	return item.insert()


def make_template_and_variant(template_code="SCRIPTS-TEST-TPL", size="S"):
	"""A template item with one size attribute, and its variant for ``size``."""
	from erpnext.controllers.item_variant import create_variant

	if not frappe.db.exists("Item Attribute", SIZE_ATTRIBUTE):
		frappe.get_doc(
			{
				"doctype": "Item Attribute",
				"attribute_name": SIZE_ATTRIBUTE,
				"item_attribute_values": [
					{"attribute_value": "S", "abbr": "S"},
					{"attribute_value": "M", "abbr": "M"},
				],
			}
		).insert()

	template = make_item(template_code, has_variants=1, attributes=[{"attribute": SIZE_ATTRIBUTE}])
	variant = create_variant(template.name, {SIZE_ATTRIBUTE: size})
	variant.insert()
	return template, variant


def make_item_price(item_code, rate, price_list=PRICE_LIST):
	return frappe.get_doc(
		{
			"doctype": "Item Price",
			"item_code": item_code,
			"price_list": price_list,
			"price_list_rate": rate,
		}
	).insert()


def company_currency():
	return frappe.get_cached_value("Company", COMPANY, "default_currency")


__all__ = [
	"COMPANY",
	"CUSTOMER",
	"ITEM_GROUP",
	"PRICE_LIST",
	"WAREHOUSE",
	"ERPNextTestSuite",
	"company_currency",
	"make_item",
	"make_item_price",
	"make_template_and_variant",
]
