#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
mkdir -p .build
xcrun swiftc -target arm64-apple-macos14.0 -module-cache-path "$PWD/.build/cache" \
    -swift-version 5 -warnings-as-errors -parse-as-library Sources/{Seed,Experiment,Storage}.swift \
    Tests/StorageTests.swift -o .build/storage-tests
.build/storage-tests
