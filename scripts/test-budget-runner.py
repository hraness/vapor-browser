#!/usr/bin/env python3
"""Required XCTest execution budgets; SwiftPM compilation/planning is separate."""
from collections import Counter
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time

GROUPS = {'VaporBrowserCoreTests': 'swift_test_ms', 'VaporBrowserUITests': 'native_ui_test_ms'}
IDENTIFIER = re.compile(r'^[A-Za-z_]\w*\.[A-Za-z_]\w*/[A-Za-z_]\w*$')
EVENT = re.compile(r"Test Case '-\[([\w.]+) (\w+)\]' (started|passed|failed|skipped)")

def discover(text):
    groups = {name: [] for name in GROUPS}
    for case in filter(None, map(str.strip, text.splitlines())):
        if not IDENTIFIER.fullmatch(case):
            raise ValueError(f'Unsupported XCTest identifier: {case!r}; runner migration required')
        module = case.split('.', 1)[0]
        if module not in groups:
            raise ValueError(f'Unbudgeted test module: {module}')
        groups[module].append(case)
    for module, cases in groups.items():
        if not cases or len(cases) != len(set(cases)):
            raise ValueError(f'Missing or duplicate discovered cases in {module}')
    return groups

def bundle_for(active, module, package):
    active, package = active.resolve(), package.resolve()
    description = active / 'description.json'
    if description.is_file():
        candidates = []
        for product in json.loads(description.read_text())['builtTestProducts']:
            if Path(product['packagePath']).resolve() != package:
                raise ValueError('Foreign package in active build plan')
            binary = Path(product['binaryPath']).resolve()
            bundle = next((p for p in binary.parents if p.suffix == '.xctest'), None)
            if bundle is None or not bundle.is_relative_to(active) or not binary.is_file():
                raise ValueError('Missing test binary or product outside active build directory')
            candidates.append((product['productName'], bundle))
        matching = [bundle for name, bundle in candidates if name == module]
        if len(matching) == 1:
            return matching[0]
        if len(candidates) == 1:
            return candidates[0][1]  # SwiftPM's combined PackageTests bundle.
        raise ValueError('Ambiguous active test product')
    # Swift Build emits one named product per discovered module, in its active
    # --show-bin-path directory. Never search other .build caches for a fallback.
    bundle = active / (module + '.xctest')
    binary = bundle / 'Contents' / 'MacOS' / module
    if (not bundle.resolve().is_relative_to(active)
            or not binary.resolve().is_relative_to(active) or not binary.is_file()):
        raise ValueError(f'Missing active test product for {module}')
    return bundle

def execution_ok(expected, output, returncode):
    events = [(f'{cls}/{method}', state) for cls, method, state in EVENT.findall(output)]
    started = Counter(case for case, state in events if state == 'started')
    passed = Counter(case for case, state in events if state == 'passed')
    counts = re.findall(r'Executed (\d+) tests?, with (\d+) failures?', output)
    return (returncode == 0 and started == Counter(expected) and passed == Counter(expected)
            and not any(state in ('failed', 'skipped') for _, state in events)
            and bool(counts) and tuple(map(int, counts[-1])) == (len(expected), 0))

def qualifies(expected, output, code, elapsed, maximum):
    return execution_ok(expected, output, code) and elapsed <= maximum

def run(package, active, test_list):
    groups = discover(test_list.read_text())
    budgets = json.loads((package/'budgets.json').read_text())['budgets']
    xctest = subprocess.check_output(['xcrun', '--find', 'xctest'], text=True).strip()
    # XCTest prints its environment on launch errors: only forward runtime paths.
    env = {key: os.environ[key] for key in ('PATH', 'HOME', 'TMPDIR', 'DEVELOPER_DIR', 'SDKROOT',
        'DYLD_FRAMEWORK_PATH', 'DYLD_LIBRARY_PATH', 'DYLD_FALLBACK_LIBRARY_PATH', 'RA_WALK_DIR') if key in os.environ}
    rows, all_ok = [], True
    for module, cases in groups.items():
        metric, elapsed, ok = GROUPS[module], 0, False
        maximum = budgets[metric]['max']
        try:
            bundle = bundle_for(active, module, package)
            runtime = dict(env)
            for key in ('DYLD_FRAMEWORK_PATH', 'DYLD_LIBRARY_PATH'):
                runtime[key] = str(bundle.parent) + (':'+runtime[key] if runtime.get(key) else '')
            started = time.monotonic_ns()
            result = subprocess.run([xctest, '-XCTest', ','.join(cases), str(bundle)], env=runtime,
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, check=False)
            elapsed = (time.monotonic_ns() - started) // 1_000_000
            print(result.stdout, end='')
            ok = qualifies(cases, result.stdout, result.returncode, elapsed, maximum)
            print(json.dumps({'module': module, 'expectedCases': len(cases),
                'executionVerified': execution_ok(cases, result.stdout, result.returncode),
                'elapsedMs': elapsed, 'maximumMs': maximum, 'ok': ok}, sort_keys=True))
        except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
            print(f'{module}: execution failed: {error}')
        all_ok = all_ok and ok  # Always run both required groups, including after a failure.
        rows.append(f"| `{metric}` | {elapsed} ms | {maximum} ms | {'PASS' if ok else 'FAIL'} |")
    summary = '\n'.join(['### Required XCTest execution budgets', '',
        '| Metric | Actual | Maximum | Status |', '| :--- | ---: | ---: | :---: |', *rows, ''])
    print(summary)
    if os.environ.get('GITHUB_STEP_SUMMARY'):
        with open(os.environ['GITHUB_STEP_SUMMARY'], 'a') as output:
            output.write(summary + '\n')
    return 0 if all_ok else 1

if __name__ == '__main__':
    raise SystemExit(run(*(Path(value) for value in sys.argv[1:])))
