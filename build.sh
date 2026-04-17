#!/bin/bash
set -e

APP_NAME="XcodeContextMCP"
BIN_NAME="xcode-context-mcp"
BUNDLE_DIR=".build/${APP_NAME}.app"

# Build release binary
swift build -c release

# Create .app bundle structure
rm -rf "${BUNDLE_DIR}"
mkdir -p "${BUNDLE_DIR}/Contents/MacOS"

# Copy binary and Info.plist
cp ".build/arm64-apple-macosx/release/${BIN_NAME}" "${BUNDLE_DIR}/Contents/MacOS/${BIN_NAME}"
cp Sources/Info.plist "${BUNDLE_DIR}/Contents/Info.plist"

# Ad-hoc codesign (required for a stable Accessibility permission grant)
codesign --force --sign - "${BUNDLE_DIR}"

echo "Built ${BUNDLE_DIR}"
echo "Binary: ${BUNDLE_DIR}/Contents/MacOS/${BIN_NAME}"
