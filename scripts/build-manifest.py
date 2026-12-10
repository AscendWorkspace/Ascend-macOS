#!/usr/bin/env python3
import hashlib
import json
import os
from pathlib import Path
import subprocess
import shutil
import sys
root = Path(__file__).resolve().parents[1]
def run(*args, env=None):
    return subprocess.check_output(args, cwd=root, text=True, env=env).strip()
def rust_version():
    # Match cargo.sh's project-local fallback. Its environment belongs to that
    # child process and is not inherited back by build-app.sh.
    if shutil.which('cargo'):
        return run('rustc', '--version')
    toolchain = Path(os.environ.get('ASCEND_TOOLCHAIN_DIR', root / '.toolchain'))
    environment = os.environ.copy()
    environment['CARGO_HOME'] = str(toolchain / 'cargo')
    environment['RUSTUP_HOME'] = str(toolchain / 'rustup')
    return run(str(toolchain / 'cargo/bin/rustc'), '--version', env=environment)
identity = json.loads(run(str(root/'target/release/ascend-engine'), '--version'))
identity.update(source_commit=run('git', 'rev-parse', 'HEAD'),
                source_dirty=bool(run('git', 'status', '--porcelain')),
                rust=rust_version(), swift=run('xcrun', 'swiftc', '--version'),
                xcode=run('xcodebuild', '-version'), sdk=run('xcrun', '--sdk', 'macosx', '--show-sdk-build-version'),
                cmake=run('cmake', '--version').splitlines()[0],
                ccache=run('ccache', '--version').splitlines()[0] if shutil.which('ccache') else None,
                clang=run('xcrun', 'clang', '--version'),
                whisper_commit=run('git', '-C', 'target/whisper-v1.9.6', 'rev-parse', 'HEAD'),
                cargo_lock_sha256=hashlib.sha256((root/'Cargo.lock').read_bytes()).hexdigest())
path = Path(sys.argv[1])/'Contents/Resources/BuildManifest.json'
path.write_text(json.dumps(identity, indent=2)+'\n')
