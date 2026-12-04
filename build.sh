#!/bin/bash
# Build the barless helper. macOS only; needs the Xcode command line tools.
set -euo pipefail

cd "$(CDPATH='' cd -- "$(dirname "$0")" && pwd)"

if ! command -v clang >/dev/null 2>&1; then
  echo "clang not found. Install the Xcode command line tools:" >&2
  echo "  xcode-select --install" >&2
  exit 1
fi

clang -framework Foundation -framework AppKit -framework IOKit -O2 -Wall -o barless barless.m
echo "Built ./barless"
