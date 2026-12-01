#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="ChromecastRemoteBridge"
APP_BUNDLE="/Applications/${APP_NAME}.app"
TMP_BUILD_DIR="/tmp/${APP_NAME}-Build"
AUTO_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | grep -m1 "Apple Development" | sed -E 's/.*"([^"]+)".*/\1/' || true)"
SIGN_IDENTITY="${SIGN_IDENTITY:-${AUTO_IDENTITY:--}}"

rm -rf "${TMP_BUILD_DIR}"
mkdir -p "${TMP_BUILD_DIR}/${APP_NAME}.app/Contents/MacOS"
mkdir -p "${TMP_BUILD_DIR}/${APP_NAME}.app/Contents/Resources"

echo "正在编译 ${APP_NAME} (arm64)..."
swiftc \
  -target arm64-apple-macosx14.0 \
  -O \
  -framework AppKit \
  -framework SwiftUI \
  -framework CoreBluetooth \
  -framework ApplicationServices \
  -framework ServiceManagement \
  -framework Speech \
  -framework AVFoundation \
  "${ROOT_DIR}/Sources/ChromecastRemoteBridge/main.swift" \
  -o "${TMP_BUILD_DIR}/${APP_NAME}.app/Contents/MacOS/${APP_NAME}"

cp "${ROOT_DIR}/Resources/Info.plist" "${TMP_BUILD_DIR}/${APP_NAME}.app/Contents/Info.plist"

echo "正在签名 (${SIGN_IDENTITY})..."
codesign --force --deep --sign "${SIGN_IDENTITY}" "${TMP_BUILD_DIR}/${APP_NAME}.app"
codesign --verify --verbose=2 "${TMP_BUILD_DIR}/${APP_NAME}.app"

echo "正在覆盖安装到 ${APP_BUNDLE}..."
pkill -x "${APP_NAME}" || true
sleep 0.5
rm -rf "${APP_BUNDLE}"
ditto "${TMP_BUILD_DIR}/${APP_NAME}.app" "${APP_BUNDLE}"

echo "正在启动 ${APP_BUNDLE}..."
open -a "${APP_BUNDLE}"
sleep 1
pgrep -fl "${APP_NAME}" || true
