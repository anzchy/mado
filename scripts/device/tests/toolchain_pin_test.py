"""#1119 C: the device build checks the pinned toolchain before it compiles anything."""
import contextlib
import io
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import device as d

XCODE = 'Xcode 26.6\nBuild version 17F113'
HASH = 'a' * 64


class ToolchainPin(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='mado-pin-')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve() / 'repo'
        self.root.mkdir()
        self.run = self.root.parent / 'run'
        self.run.mkdir()
        self.calls = []

    def build(self, pin_error=None, xcodegen_path='/pinned/bin/xcodegen', pin_output=HASH):
        app = self.root / '.build' / ('device-' + self.run.name) / 'Build/Products/Debug/Mado.app'
        plist = app / 'Contents/Info.plist'

        def fake_run(argv, **kwargs):
            argv = [str(a) for a in argv]
            self.calls.append(('run', argv, kwargs.get('cwd')))
            if argv[0].endswith('xcodebuild'):
                plist.parent.mkdir(parents=True)
                plist.write_bytes(plistlib.dumps(dict(MadoGitSHA='abcdefg')))
            return subprocess.CompletedProcess(argv, 0)

        def fake_checked(argv, **kwargs):
            argv = [str(a) for a in argv]
            self.calls.append(('checked', argv, kwargs.get('cwd')))
            if argv[0].endswith('xcodebuild'):
                return XCODE
            if argv[0] == 'git':
                return 'abcdefg' if '--short' in argv else 'abcdefg-full'
            if argv[0] == 'node' and argv[1].endswith('scripts/ci/app-inputs-hash.mjs'):
                if pin_error:
                    raise RuntimeError(pin_error)
                return pin_output
            if argv[0] == xcodegen_path and argv[1:] == ['--version']:
                return 'Version: 2.44.1'
            raise AssertionError(argv)

        with patch.object(d, 'ROOT', self.root), patch.object(d, 'running', return_value=[]), \
                patch.object(d, 'assert_clean_inputs', return_value={'App/main.swift': 'hash'}), \
                patch.object(d, 'checked', side_effect=fake_checked), \
                patch.object(d.subprocess, 'run', side_effect=fake_run), \
                patch.object(d.shutil, 'which', return_value=xcodegen_path), \
                patch.object(d, 'machine', return_value={'scale': 2}), \
                patch.object(sys, 'argv', ['device.py', 'build', str(self.run)]), \
                patch.dict(d.os.environ, {}, clear=False), \
                contextlib.redirect_stdout(io.StringIO()) as output:
            result = d.main()
        return result, output.getvalue()

    def test_pin_mismatch_refuses_before_any_compile(self):
        result, output = self.build(pin_error='host XcodeGen 2.46.0 differs from the pin Xcode 26.6 (17F113); XcodeGen 2.44.1')
        self.assertEqual(result, 1, output)
        self.assertIn('toolchain pin check failed', output)
        self.assertIn('host XcodeGen 2.46.0 differs', output)
        self.assertEqual([c for c in self.calls if c[0] == 'run'], [], 'no xcodegen or xcodebuild ran')
        for name in ('build.json', 'bundle.path', 'build.log'):
            self.assertFalse((self.run / name).exists(), name)

    def test_pin_check_runs_from_the_worktree_before_xcodegen_and_is_recorded(self):
        result, output = self.build()
        self.assertEqual(result, 0, output)
        pin = [i for i, c in enumerate(self.calls) if c[1][0] == 'node']
        self.assertEqual(len(pin), 1, self.calls)
        _, argv, cwd = self.calls[pin[0]]
        self.assertEqual(argv, ['node', str(self.root / 'scripts/ci/app-inputs-hash.mjs'), '--verify-host'])
        self.assertEqual(Path(cwd), self.root)
        runs = [i for i, c in enumerate(self.calls) if c[0] == 'run']
        self.assertTrue(runs and pin[0] < runs[0], 'the pin check comes before the first compile step')
        # The xcodegen that ran is the one whose version was checked and recorded.
        self.assertEqual(self.calls[runs[0]][1], ['/pinned/bin/xcodegen', 'generate'])
        record = json.loads((self.run / 'build.json').read_text())
        self.assertEqual(record['toolchain'], dict(xcodegen='2.44.1', xcodegenPath='/pinned/bin/xcodegen', appInputsHash=HASH))

    def test_missing_xcodegen_refuses_before_any_compile(self):
        result, output = self.build(xcodegen_path=None)
        self.assertEqual(result, 1, output)
        self.assertIn('toolchain pin check failed', output)
        self.assertEqual([c for c in self.calls if c[0] == 'run'], [])
        self.assertFalse((self.run / 'build.json').exists())

    def test_malformed_inputs_hash_refuses(self):
        for bad in ('', 'not-a-hash', 'A' * 64, HASH + '\n' + HASH):
            with self.subTest(bad=bad):
                self.calls.clear()
                result, output = self.build(pin_output=bad)
                self.assertEqual(result, 1, output)
                self.assertIn('toolchain pin check failed', output)
                self.assertEqual([c for c in self.calls if c[0] == 'run'], [])
                self.assertFalse((self.run / 'build.json').exists())

if __name__ == '__main__':
    # The device-toolchain-py receipt lane runs this file directly; the summary line is the count the receipt parses.
    outcome = unittest.main(exit=False).result
    print(f"Tests run: {outcome.testsRun}, Failures: {len(outcome.failures)}, Errors: {len(outcome.errors)}, "
          f"Skipped: {len(outcome.skipped)}")
    sys.exit(0 if outcome.wasSuccessful() else 1)
