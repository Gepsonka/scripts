# Throwaway: checks that a failing test turns CI red. Do not merge.
import unittest


class TestCICanary(unittest.TestCase):
	def test_ci_fails_on_failing_test(self):
		self.assertEqual(1, 2, "deliberate failure to verify CI goes red")
