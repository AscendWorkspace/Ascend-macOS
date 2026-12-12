#!/usr/bin/env python3
import hashlib
import json
import os
from pathlib import Path
import subprocess
import shutil
import sys
root = Path(__file__).resolve().parents[1]
engine_root = Path(os.environ.get('ASCEND_ENGINE_DIR') or root.parent / 'ascend-engine')
if not engine_root.is_absolute():
    engine_root = root / engine_root
engine_root = engine_root.resolve()
if engine_root == root or root in engine_root.parents:
    raise SystemExit('Engine must be an independent checkout outside the client')
def run(*args, env=None, cwd=root):
    return subprocess.check_output(args, cwd=cwd, text=True, env=env).strip()
def rust_version():
    # Match cargo.sh's project-local fallback. Its environment belongs to that
    # child process and is not inherited back by build-app.sh.
    if shutil.which('cargo'):
        return run('rustc', '--version', cwd=engine_root)
    toolchain = Path(os.environ.get('ASCEND_TOOLCHAIN_DIR', root / '.toolchain'))
    environment = os.environ.copy()
    environment['CARGO_HOME'] = str(toolchain / 'cargo')
    environment['RUSTUP_HOME'] = str(toolchain / 'rustup')
    return run(str(toolchain / 'cargo/bin/rustc'), '--version', env=environment, cwd=engine_root)
identity = json.loads(run(str(root/'target/release/ascend-engine'), '--version'))
product = json.loads((root / 'assets/Version.json').read_text())
if identity.get('protocol_version') != product['protocol_version'] or not identity.get('engine_version'):
    raise SystemExit('Incompatible engine protocol or missing engine version')
if Path(run('git', 'rev-parse', '--show-toplevel', cwd=engine_root)).resolve() != engine_root:
    raise SystemExit('Engine must be its own Git repository')
source_commit = run('git', 'rev-parse', 'HEAD')
source_dirty = bool(run('git', 'status', '--porcelain'))
engine_commit = run('git', 'rev-parse', 'HEAD', cwd=engine_root)
engine_dirty = bool(run('git', 'status', '--porcelain', cwd=engine_root))
pin = root / 'assets/EngineRevision'
if os.environ.get('ASCEND_RELEASE_MODE') in ('stable', 'beta'):
    if not pin.is_file() or pin.read_text().strip() != engine_commit:
        raise SystemExit('Release requires the exact engine commit in assets/EngineRevision')
    if source_dirty or engine_dirty:
        raise SystemExit('Release requires clean client and engine checkouts')
identity.update(product)
identity.update(source_commit=source_commit,
                source_dirty=source_dirty,
                engine_source_commit=engine_commit,
                engine_source_dirty=engine_dirty,
                rust=rust_version(), swift=run('xcrun', 'swiftc', '--version'),
                xcode=run('xcodebuild', '-version'), sdk=run('xcrun', '--sdk', 'macosx', '--show-sdk-build-version'),
                cmake=run('cmake', '--version').splitlines()[0],
                ccache=run('ccache', '--version').splitlines()[0] if shutil.which('ccache') else None,
                clang=run('xcrun', 'clang', '--version'),
                whisper_commit=run('git', '-C', 'target/whisper-v1.9.6', 'rev-parse', 'HEAD'),
                cargo_lock_sha256=hashlib.sha256((engine_root/'Cargo.lock').read_bytes()).hexdigest())
path = Path(sys.argv[1])/'Contents/Resources/BuildManifest.json'
for name, key in [('PrivacyInfo.xcprivacy', 'privacy_sha256'), ('ThirdPartyLicenses/sbom.cdx.json', 'sbom_sha256')]:
    asset = path.parent / name
    if asset.is_file():
        identity[key] = hashlib.sha256(asset.read_bytes()).hexdigest()
path.write_text(json.dumps(identity, indent=2)+'\n')
