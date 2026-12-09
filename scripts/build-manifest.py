#!/usr/bin/env python3
import hashlib
import json
from pathlib import Path
import subprocess
import shutil
import sys
root = Path(__file__).resolve().parents[1]
def run(*args):
    return subprocess.check_output(args, cwd=root, text=True).strip()
identity = json.loads(run(str(root/'target/release/ascend-engine'), '--version'))
identity.update(source_commit=run('git', 'rev-parse', 'HEAD'),
                source_dirty=bool(run('git', 'status', '--porcelain', '--untracked-files=no')),
                rust=run('rustc', '--version'), swift=run('xcrun', 'swiftc', '--version'),
                xcode=run('xcodebuild', '-version'), sdk=run('xcrun', '--sdk', 'macosx', '--show-sdk-build-version'),
                cmake=run('cmake', '--version').splitlines()[0],
                ccache=run('ccache', '--version').splitlines()[0] if shutil.which('ccache') else None,
                clang=run('xcrun', 'clang', '--version'),
                whisper_commit=run('git', '-C', 'target/whisper-v1.9.6', 'rev-parse', 'HEAD'),
                cargo_lock_sha256=hashlib.sha256((root/'Cargo.lock').read_bytes()).hexdigest())
path = Path(sys.argv[1])/'Contents/Resources/BuildManifest.json'
path.write_text(json.dumps(identity, indent=2)+'\n')
