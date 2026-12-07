#!/usr/bin/env bash
# Builds StromTesla.xcframework (this Go package for iOS and the simulator) into ../../Frameworks.
# Needs Go and Xcode; run by the CI, screenshot and TestFlight workflows before xcodegen.
set -euo pipefail
cd "$(dirname "$0")"
export PATH="$PATH:$(go env GOPATH)/bin"
go mod tidy
go get golang.org/x/mobile/bind@latest
go install golang.org/x/mobile/cmd/gomobile@latest golang.org/x/mobile/cmd/gobind@latest
gomobile init
mkdir -p ../../Frameworks
rm -rf ../../Frameworks/StromTesla.xcframework
gomobile bind -target=ios,iossimulator -iosversion=17.0 -o ../../Frameworks/StromTesla.xcframework .
ls ../../Frameworks/StromTesla.xcframework
