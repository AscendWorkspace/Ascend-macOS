#!/usr/bin/env python3
"""Offline integration tests for build provenance and project-local toolchains."""
import json
import os
from pathlib import Path
import plistlib
import shlex
import shutil
import subprocess
import sys
import tempfile
import unittest


SCRIPTS = Path(__file__).resolve().parent
IDENTITY = {
    'product_version': '0.8.0-beta.2', 'bundle_version': '0.8.0',
    'build': '33', 'protocol_version': 2, 'engine_version': '0.11.0',
}


class BuildMetadataTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name).resolve()
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        self.app = self.root / 'ASCEND.app'
        self.manifest = self.app / 'Contents/Resources/BuildManifest.json'
        self.manifest.parent.mkdir(parents=True)
        self.env = os.environ.copy()
        for key in ('ASCEND_TOOLCHAIN_DIR', 'CARGO_HOME', 'RUSTUP_HOME', 'GITHUB_SHA', 'ASCEND_ENGINE_DIR', 'ASCEND_RELEASE_MODE'):
            self.env.pop(key, None)
        # No system Rust may mask the local-toolchain regression.
        self.env['PATH'] = str(self.bin)
        os.symlink(shutil.which('git'), self.bin / 'git')
        for tool in ('xcrun', 'xcodebuild', 'cmake'):
            self.executable(self.bin / tool, "printf '%s\\n' 'isolated test tool'")
        (self.root / 'scripts').mkdir()
        for name in ('build-manifest.py', 'verify-artifact.py'):
            shutil.copyfile(SCRIPTS / name, self.root / 'scripts' / name)
        (self.root / 'assets').mkdir()
        (self.root / 'assets/Version.json').write_text(json.dumps({k: v for k, v in IDENTITY.items() if k != 'engine_version'}))
        self.engine_temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.engine_temp.cleanup)
        self.engine_root = Path(self.engine_temp.name).resolve() / 'ascend-engine'
        self.env['ASCEND_ENGINE_DIR'] = str(self.engine_root)
        self.engine_root.mkdir()
        (self.engine_root / 'Cargo.lock').write_text('# isolated lock fixture\n')
        self.git(self.engine_root, 'init', '-q')
        self.git(self.engine_root, 'add', '.')
        self.git(self.engine_root, '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', 'commit', '-qm', 'engine fixture')
        (self.root / '.gitignore').write_text(
            '/bin/\n/.toolchain/\n/custom-toolchain/\n/target/\n/ASCEND.app/\n')
        self.git(self.root, 'init', '-q')
        self.git(self.root, 'add', '.')
        self.git(self.root, '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid',
                 'commit', '-qm', 'fixture')
        whisper = self.root / 'target/whisper-v1.9.6'
        whisper.mkdir(parents=True)
        self.git(whisper, 'init', '-q')
        self.git(whisper, '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid',
                 'commit', '--allow-empty', '-qm', 'fixture')
        engine = "printf '%s\\n' " + shlex.quote(json.dumps({k: IDENTITY[k] for k in ('engine_version', 'protocol_version')}))
        self.executable(self.root / 'target/release/ascend-engine', engine)
        self.executable(self.app / 'Contents/MacOS/ascend-engine', engine)
        info = {
            'CFBundleVersion': IDENTITY['build'],
            'CFBundleShortVersionString': IDENTITY['bundle_version'],
            'ASCENDProductVersion': IDENTITY['product_version'],
        }
        (self.app / 'Contents/Info.plist').write_bytes(plistlib.dumps(info))
        helper = self.app / 'Contents/Helpers/ASCEND Notifications.app/Contents/Info.plist'
        helper.parent.mkdir(parents=True)
        helper.write_bytes(plistlib.dumps(info))

    @staticmethod
    def executable(path, body):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text('#!/bin/sh\nset -eu\n' + body + '\n')
        path.chmod(0o755)

    @staticmethod
    def git(directory, *args):
        return subprocess.check_output(['git', '-C', str(directory), *args], text=True).strip()

    def local_rust(self, path):
        expected_cargo = shlex.quote(str(path / 'cargo'))
        expected_rustup = shlex.quote(str(path / 'rustup'))
        self.executable(path / 'cargo/bin/rustc',
            f'test "$CARGO_HOME" = {expected_cargo}\n'
            f'test "$RUSTUP_HOME" = {expected_rustup}\n'
            "printf '%s\\n' 'rustc isolated-local'")

    def build(self):
        result = subprocess.run([sys.executable, self.root / 'scripts/build-manifest.py', self.app],
                                env=self.env, cwd=self.root, capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(self.manifest.read_text())

    def test_setup_toolchain_without_system_rust(self):
        self.local_rust(self.root / '.toolchain')
        manifest = self.build()
        self.assertEqual(manifest['rust'], 'rustc isolated-local')
        self.assertFalse(manifest['source_dirty'])
        self.assertFalse(manifest['engine_source_dirty'])
        self.assertEqual(manifest['engine_source_commit'], self.git(self.engine_root, 'rev-parse', 'HEAD'))
        self.assertEqual(manifest['product_version'], IDENTITY['product_version'])

    def test_custom_local_toolchain_directory(self):
        toolchain = self.root / 'custom-toolchain'
        self.local_rust(toolchain)
        self.env['ASCEND_TOOLCHAIN_DIR'] = str(toolchain)
        self.assertEqual(self.build()['rust'], 'rustc isolated-local')

    def test_system_toolchain_still_has_priority(self):
        self.executable(self.bin / 'cargo', "exit 0")
        self.executable(self.bin / 'rustc', "printf '%s\\n' 'rustc isolated-system'")
        self.assertEqual(self.build()['rust'], 'rustc isolated-system')

    def test_untracked_source_marks_manifest_dirty(self):
        self.executable(self.bin / 'cargo', "exit 0")
        self.executable(self.bin / 'rustc', "printf '%s\\n' 'rustc isolated-system'")
        source = self.root / 'native/Sources/Untracked.swift'
        source.parent.mkdir(parents=True)
        source.write_text('// Included by the native build glob.\n')
        self.assertTrue(self.build()['source_dirty'])

    def test_untracked_engine_source_marks_manifest_dirty(self):
        self.executable(self.bin / 'cargo', 'exit 0')
        self.executable(self.bin / 'rustc', "printf '%s\\n' 'rustc isolated-system'")
        (self.engine_root / 'untracked.rs').write_text('// engine source')
        manifest = self.build()
        self.assertTrue(manifest['engine_source_dirty'])
        self.assertFalse(manifest['source_dirty'])

    def test_release_requires_pinned_clean_engine(self):
        self.executable(self.bin / 'cargo', 'exit 0')
        self.executable(self.bin / 'rustc', "printf '%s\\n' 'rustc isolated-system'")
        self.env['ASCEND_RELEASE_MODE'] = 'beta'
        def attempt():
            return subprocess.run([sys.executable, self.root / 'scripts/build-manifest.py', self.app],
                                  env=self.env, cwd=self.root, capture_output=True, text=True, timeout=10)
        self.assertNotEqual(attempt().returncode, 0)
        pin = self.root / 'assets/EngineRevision'
        pin.write_text(self.git(self.engine_root, 'rev-parse', 'HEAD') + '\n')
        self.git(self.root, 'add', 'assets/EngineRevision')
        self.git(self.root, '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', 'commit', '-qm', 'pin')
        self.assertEqual(attempt().returncode, 0)
        (self.engine_root / 'untracked.rs').write_text('// dirty')
        self.assertNotEqual(attempt().returncode, 0)

    def test_commit_verification_rejects_dirty_artifact(self):
        self.executable(self.bin / 'cargo', "exit 0")
        self.executable(self.bin / 'rustc', "printf '%s\\n' 'rustc isolated-system'")
        manifest = self.build()
        self.env['GITHUB_SHA'] = manifest['source_commit']
        for dirty, expected in ((False, 0), (True, 1)):
            manifest['source_dirty'] = dirty
            self.manifest.write_text(json.dumps(manifest))
            result = subprocess.run([sys.executable, self.root / 'scripts/verify-artifact.py', self.app],
                                    env=self.env, cwd=self.root, capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, expected, result.stdout + result.stderr)
            if dirty:
                self.assertIn('uncommitted sources', result.stderr)


if __name__ == '__main__':
    unittest.main()
