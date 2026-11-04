#!/bin/bash
# Testet die Status-Logik ohne App. Braucht nur swiftc.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mktemp -d)/model-tests"
swiftc -swift-version 5 "$ROOT/Sources/Model.swift" "$ROOT/tests/main.swift" -o "$OUT"
"$OUT"
