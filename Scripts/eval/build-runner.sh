#!/bin/bash
# Usage: build-runner.sh <out-binary>
set -euo pipefail
[ $# -eq 1 ] || { echo "usage: $0 <out-binary>" >&2; exit 2; }
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"
mkdir -p "$(dirname "$1")"
FILES=()
while IFS= read -r f; do FILES+=("$f"); done < <(find Cinch/Core Cinch/Models Cinch/Application -name '*.swift')
swiftc -O -swift-version 6 -parse-as-library -o "$1" "${FILES[@]}" Scripts/eval/cinch-run.swift
echo "built $1"
