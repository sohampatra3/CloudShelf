#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build
swiftc -swift-version 5 -target arm64-apple-macos14.0 Sources/{Files,Stats,Cloud,BraveLogin,DriveDesktop}.swift Tests/Integration.swift -o .build/tests
.build/tests
swiftc -swift-version 5 -target arm64-apple-macos14.0 Sources/{Files,Stats,Cloud,BraveLogin,DriveDesktop}.swift Tests/GoogleLoginChecks.swift -o .build/google-login-checks
.build/google-login-checks
