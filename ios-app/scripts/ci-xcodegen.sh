#!/bin/bash
# For GitHub Actions: XcodeGen of one known version, checked by its hash, on the PATH of the next steps. On your own Mac: brew install xcodegen.
set -euo pipefail
VERSION=2.49.0
SHA256=ae5598b33a19ad1e23e775d6648f97375c3529c970905f489358a21055b65e53
cd "$RUNNER_TEMP"
curl -sSfL --retry 3 -o xcodegen.zip "https://github.com/yonaskolb/XcodeGen/releases/download/$VERSION/xcodegen.zip"
echo "$SHA256  xcodegen.zip" | shasum -a 256 -c -
unzip -q xcodegen.zip
echo "$RUNNER_TEMP/xcodegen/bin" >> "$GITHUB_PATH"
