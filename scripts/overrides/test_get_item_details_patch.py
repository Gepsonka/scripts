# See license.txt
"""Tests for the variant->template ``get_item_price`` patch.

Plain ``unittest`` with ERPNext's function mocked out, so they need no site
or database: ``bench run-tests --module
scripts.overrides.test_get_item_details_patch`` or ``python -m unittest``
inside a bench env both work. The signature contract test runs only where
ERPNext is importable.
"""

import inspect
import unittest
from unittest import mock

from scripts.overrides import get_item_details_patch as patch_mod


def _erpnext_get_item_details():
	try:
		import erpnext.stock.get_item_details as gid
	except Exception:
		return None
	return gid


class TestGetItemPriceWrapper(unittest.TestCase):
	def setUp(self):
		self.original = mock.Mock(name="erpnext_get_item_price")
		self.frappe = mock.Mock(name="frappe")
		self.frappe.db.get_value.return_value = None
		patchers = [
			mock.patch.object(patch_mod, "_original", self.original),
			mock.patch.object(patch_mod, "frappe", self.frappe),
		]
		for p in patchers:
			p.start()
			self.addCleanup(p.stop)

	def test_accepts_and_forwards_limit(self):
		# ERPNext v16.61 get_price_list_rate_for: get_item_price(pctx, item_code, limit=None)
		self.original.return_value = [{"price_list_rate": 10}]

		result = patch_mod.get_item_price({"price_list": "PL"}, "ITEM", limit=None)

		self.assertEqual(result, [{"price_list_rate": 10}])
		self.original.assert_called_once_with({"price_list": "PL"}, "ITEM", limit=None)

	def test_forwards_positional_and_unknown_keyword_arguments(self):
		self.original.return_value = [{"price_list_rate": 1}]

		patch_mod.get_item_price({}, "ITEM", True, False, some_future_flag=3)

		self.original.assert_called_once_with({}, "ITEM", True, False, some_future_flag=3)

	def test_falls_back_to_template_with_same_arguments(self):
		self.frappe.db.get_value.return_value = "TEMPLATE"
		self.original.side_effect = [[], [{"price_list_rate": 99}]]

		result = patch_mod.get_item_price({"price_list": "PL"}, "VARIANT", ignore_party=True, limit=None)

		self.assertEqual(result, [{"price_list_rate": 99}])
		self.frappe.db.get_value.assert_called_once_with("Item", "VARIANT", "variant_of")
		self.assertEqual(
			self.original.call_args_list,
			[
				mock.call({"price_list": "PL"}, "VARIANT", ignore_party=True, limit=None),
				mock.call({"price_list": "PL"}, "TEMPLATE", ignore_party=True, limit=None),
			],
		)

	def test_no_fallback_when_item_has_a_price(self):
		self.original.return_value = [{"price_list_rate": 5}]

		patch_mod.get_item_price({}, "VARIANT")

		self.frappe.db.get_value.assert_not_called()
		self.original.assert_called_once()

	def test_returns_empty_result_for_non_variant_without_price(self):
		self.original.return_value = []

		self.assertEqual(patch_mod.get_item_price({}, "ITEM", limit=1), [])
		self.original.assert_called_once_with({}, "ITEM", limit=1)


@unittest.skipIf(_erpnext_get_item_details() is None, "erpnext is not importable")
class TestGetItemPriceAgainstErpnext(unittest.TestCase):
	def test_wrapper_accepts_every_upstream_parameter(self):
		"""Each parameter of ERPNext's own function is passed through by name."""
		patch_mod._install_original()
		upstream = inspect.signature(patch_mod._original)
		extra = [p for p in list(upstream.parameters.values())[2:] if p.kind is p.POSITIONAL_OR_KEYWORD]
		self.assertIn("limit", [p.name for p in extra])

		kwargs = {p.name: object() for p in extra}
		with mock.patch.object(patch_mod, "_original") as original:
			original.return_value = [{"price_list_rate": 1}]
			patch_mod.get_item_price({}, "ITEM", **kwargs)
		original.assert_called_once_with({}, "ITEM", **kwargs)

	def test_install_replaces_module_function_idempotently(self):
		gid = _erpnext_get_item_details()
		saved = gid.get_item_price
		self.addCleanup(setattr, gid, "get_item_price", saved)

		patch_mod.install()
		patch_mod.install()

		self.assertIs(gid.get_item_price, patch_mod.get_item_price)
		self.assertIsNot(patch_mod._original, patch_mod.get_item_price)
