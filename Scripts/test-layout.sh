#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build
swiftc -swift-version 5 -D LAYOUT_TEST -target arm64-apple-macos14.0 Sources/*.swift Tests/HistoryLayout.swift -o .build/test-layout
.build/test-layout
