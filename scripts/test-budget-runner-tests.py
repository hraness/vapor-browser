import importlib.util
from pathlib import Path
import tempfile
import unittest
import json

spec = importlib.util.spec_from_file_location('runner', Path(__file__).with_name('test-budget-runner.py'))
runner = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runner)
CORE, UI = 'VaporBrowserCoreTests.Suite/testCore', 'VaporBrowserUITests.Suite/testUI'

def log(case, state='passed', count=1):
    cls, method = case.split('/')
    return f"Test Case '-[{cls} {method}]' started.\nTest Case '-[{cls} {method}]' {state}.\nExecuted {count} test, with 0 failures\n"

class BudgetRunnerTests(unittest.TestCase):
    def test_requires_complete_known_unique_discovery(self):
        self.assertEqual(runner.discover(CORE+'\n'+UI)['VaporBrowserCoreTests'], [CORE])
        for text in [CORE, UI, CORE+'\n'+CORE+'\n'+UI, CORE+'\n'+UI+'\nOther.Tests/testX', CORE+'\n'+UI+'()']:
            with self.assertRaises(ValueError): runner.discover(text)

    def test_exact_started_and_passed_identities_are_required(self):
        self.assertTrue(runner.execution_ok([CORE], log(CORE), 0))
        for output, status in [(log(UI), 0), (log(CORE, 'skipped'), 0), (log(CORE), 1),
                (log(CORE, count=0), 0), (log(CORE)+log(CORE), 0), ('Executed 1 test, with 0 failures', 0)]:
            self.assertFalse(runner.execution_ok([CORE], output, status))

    def test_budget_and_execution_failures_cannot_pass(self):
        self.assertTrue(runner.qualifies([CORE], log(CORE), 0, 6000, 6000))
        self.assertFalse(runner.qualifies([CORE], log(CORE), 0, 6001, 6000))
        self.assertFalse(runner.qualifies([CORE], log(CORE, 'failed'), 1, 1, 6000))

    def test_active_products_support_both_swift_engines(self):
        with tempfile.TemporaryDirectory() as directory:
            package = Path(directory)
            active = package/'active'
            binary = active/'VaporBrowserCoreTests.xctest/Contents/MacOS/VaporBrowserCoreTests'
            binary.parent.mkdir(parents=True)
            binary.touch()
            self.assertEqual(runner.bundle_for(active, 'VaporBrowserCoreTests', package), binary.parents[2].resolve())
            shared = active/'PackageTests.xctest/Contents/MacOS/PackageTests'
            shared.parent.mkdir(parents=True)
            shared.touch()
            plan = active/'description.json'
            metadata = {'builtTestProducts': [{'packagePath': str(package), 'binaryPath': str(shared), 'productName': 'PackageTests'}]}
            plan.write_text(json.dumps(metadata))
            self.assertEqual(runner.bundle_for(active, 'VaporBrowserUITests', package), shared.parents[2].resolve())
            metadata['builtTestProducts'][0]['packagePath'] = str(package/'foreign')
            plan.write_text(json.dumps(metadata))
            with self.assertRaises(ValueError): runner.bundle_for(active, 'VaporBrowserCoreTests', package)

    def test_stale_and_escaping_products_fail_closed(self):
        with tempfile.TemporaryDirectory() as directory:
            package = Path(directory)
            active = package/'active'
            active.mkdir()
            with self.assertRaises(ValueError): runner.bundle_for(active, 'VaporBrowserUITests', package)
            outside = package/'stale/Tests.xctest/Contents/MacOS/Tests'
            outside.parent.mkdir(parents=True)
            outside.touch()
            (active/'description.json').write_text(json.dumps({'builtTestProducts': [
                {'packagePath': str(package), 'binaryPath': str(outside), 'productName': 'Tests'}]}))
            with self.assertRaises(ValueError): runner.bundle_for(active, 'VaporBrowserCoreTests', package)

    def test_swift_build_binary_symlink_cannot_escape_active_products(self):
        with tempfile.TemporaryDirectory() as directory:
            package = Path(directory)
            active = package/'active'
            binary = active/'VaporBrowserUITests.xctest/Contents/MacOS/VaporBrowserUITests'
            binary.parent.mkdir(parents=True)
            outside = package/'unrelated-binary'
            outside.touch()
            binary.symlink_to(outside)
            with self.assertRaises(ValueError): runner.bundle_for(active, 'VaporBrowserUITests', package)

if __name__ == '__main__': unittest.main()
