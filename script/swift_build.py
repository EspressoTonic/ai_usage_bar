#!/usr/bin/env python3
"""Keep builds and the portable test harness on the same SwiftPM backend/SDK."""
import os
from pathlib import Path
import platform
import subprocess
import sys


def selected_sdk():
    explicit = os.environ.get('AI_USAGE_BAR_SDK')
    if explicit:
        if not Path(explicit).is_dir():
            raise SystemExit('AI_USAGE_BAR_SDK must point to an installed macOS SDK.')
        return explicit
    default = subprocess.check_output(['xcrun', '--sdk', 'macosx', '--show-sdk-path'], text=True).strip()
    developer = subprocess.check_output(['xcode-select', '-p'], text=True).strip()
    if not developer.endswith('/CommandLineTools'):
        return default
    # Some CLT releases ship SwiftUI macros in SDK interfaces without their
    # compiler plugin. Check a tiny local source before choosing a bundled SDK.
    candidates = [Path(default)] + sorted(Path(developer, 'SDKs').glob('MacOSX*.sdk'), reverse=True)
    seen = set()
    probe = 'import SwiftUI\nstruct UsageBarSDKProbe { @State var active = false }\n'
    for candidate in candidates:
        resolved = candidate.resolve()
        if resolved in seen:
            continue
        seen.add(resolved)
        try:
            result = subprocess.run(['swiftc', '-typecheck', '-sdk', str(candidate), '-target',
                                     platform.machine() + '-apple-macos13.0', '-'],
                                    input=probe, text=True, capture_output=True, timeout=45)
        except subprocess.TimeoutExpired:
            continue
        if result.returncode == 0:
            if candidate != Path(default):
                print('Using compatible installed SDK: ' + candidate.name, file=sys.stderr)
            return str(candidate)
    raise SystemExit('No installed SDK can compile SwiftUI. Install a complete compatible Xcode/CLT toolchain, or set AI_USAGE_BAR_SDK.')


if __name__ == '__main__':
    sdk = selected_sdk()
    if sys.argv[1:] == ['--print-sdk']:
        print(sdk)
    else:
        # The portable runner links UsageCore object files from the native layout.
        raise SystemExit(subprocess.call(['swift', 'build', '--build-system', 'native', '--sdk', sdk, *sys.argv[1:]]))
