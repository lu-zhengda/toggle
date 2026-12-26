#!/bin/bash
# Build Toggle and package it into a menu-bar-only .app bundle.
set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="Toggle"
BUNDLE_ID="com.zhengdalu.toggle"
APP_DIR="build/${APP_NAME}.app"
APP_BINARY="${APP_DIR}/Contents/MacOS/${APP_NAME}"
APP_ICON="${APP_DIR}/Contents/Resources/AppIcon.icns"
INFO_PLIST="${APP_DIR}/Contents/Info.plist"
URL_SCHEME="toggle"
ENTITLEMENTS_FILE="Toggle.entitlements"
DEFAULT_SIGNING_IDENTITY="Developer ID Application: Zhengda Lu (XY7H3QGJ2T)"
SIGNING_IDENTITY="${TOGGLE_CODESIGN_IDENTITY:-${DEFAULT_SIGNING_IDENTITY}}"
BUILD_ARGS=(-c release --arch arm64 --arch x86_64)

fail() {
    echo "error: $*" >&2
    exit 1
}

# Release automation sets TOGGLE_VERSION to the planned X.Y.Z. Both bundle
# versions stay equal. Unset, local and CI bundles use the fallback.
VERSION="${TOGGLE_VERSION:-1.5.1}"
if [[ ! "${VERSION}" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; then
    fail "TOGGLE_VERSION must be MAJOR.MINOR.PATCH without leading zeros (got: ${VERSION})"
fi

# Renewed certificates can share a common name. Pass codesign a fingerprint,
# taking the first exact match in keychain order unless a fingerprint is pinned.
resolve_signing_identity() {
    local identities index fingerprint name
    identities=$(security find-identity -v -p codesigning) || return 1
    while read -r index fingerprint name; do
        [[ "$fingerprint" =~ ^[[:xdigit:]]{40}$ ]] || continue
        if [[ "$name" == "\"$1\"" || "$fingerprint" == "$1" ]]; then
            printf '%s\n' "$fingerprint"
            return 0
        fi
    done <<< "$identities"
    return 1
}

if [ "${SIGNING_IDENTITY}" != "-" ]; then
    if fingerprint=$(resolve_signing_identity "$SIGNING_IDENTITY"); then
        SIGNING_IDENTITY=$fingerprint
    elif [ -n "${TOGGLE_CODESIGN_IDENTITY+x}" ]; then
        fail "requested signing identity is unavailable: ${SIGNING_IDENTITY}"
    else
        echo "warning: Developer ID identity unavailable; using ad-hoc signing" >&2
        SIGNING_IDENTITY="-"
    fi
fi

[ -f "${ENTITLEMENTS_FILE}" ] || fail "missing entitlements: ${ENTITLEMENTS_FILE}"

echo "==> Building universal release binary (arm64 + x86_64)..."
swift build "${BUILD_ARGS[@]}"

BIN_PATH="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)/${APP_NAME}"
[ -x "${BIN_PATH}" ] || fail "release binary missing or not executable: ${BIN_PATH}"

echo "==> Assembling ${APP_DIR}..."
rm -rf "${APP_DIR}"
mkdir -p "${APP_DIR}/Contents/MacOS"
mkdir -p "${APP_DIR}/Contents/Resources"
cp "${BIN_PATH}" "${APP_DIR}/Contents/MacOS/${APP_NAME}"

echo "==> Generating app icon..."
rm -f build/icon.png
swift generate-icon.swift build/icon.png
[ -s build/icon.png ] || fail "icon generator did not produce build/icon.png"

ICONSET="build/AppIcon.iconset"
rm -rf "${ICONSET}"
mkdir -p "${ICONSET}"
for s in 16 32 64 128 256 512 1024; do
    sips -z "${s}" "${s}" build/icon.png --out "${ICONSET}/icon_${s}x${s}.png" >/dev/null
done
# Retina @2x variants the iconset format expects.
cp "${ICONSET}/icon_32x32.png"   "${ICONSET}/icon_16x16@2x.png"
cp "${ICONSET}/icon_64x64.png"   "${ICONSET}/icon_32x32@2x.png"
cp "${ICONSET}/icon_256x256.png" "${ICONSET}/icon_128x128@2x.png"
cp "${ICONSET}/icon_512x512.png" "${ICONSET}/icon_256x256@2x.png"
cp "${ICONSET}/icon_1024x1024.png" "${ICONSET}/icon_512x512@2x.png"
rm -f "${ICONSET}/icon_64x64.png" "${ICONSET}/icon_1024x1024.png"
iconutil -c icns "${ICONSET}" -o "${APP_ICON}"
[ -s "${APP_ICON}" ] || fail "iconutil did not produce ${APP_ICON}"
echo "    icon embedded"

cat > "${INFO_PLIST}" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key><string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
    <key>CFBundleExecutable</key><string>${APP_NAME}</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>${VERSION}</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key><string>${BUNDLE_ID}</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>CFBundleURLSchemes</key>
            <array><string>${URL_SCHEME}</string></array>
        </dict>
    </array>
    <key>NSAppleEventsUsageDescription</key>
    <string>Toggle uses automation to control system appearance, audio, and Finder.</string>
    <key>NSBluetoothAlwaysUsageDescription</key>
    <string>Toggle uses Bluetooth to toggle the controller and connect AirPods.</string>
</dict>
</plist>
PLIST

if [ "${SIGNING_IDENTITY}" = "-" ]; then
    echo "==> Ad-hoc code signing..."
    codesign \
        --force \
        --options runtime \
        --entitlements "${ENTITLEMENTS_FILE}" \
        --sign - \
        "${APP_DIR}"
else
    echo "==> Developer ID code signing..."
    codesign \
        --force \
        --options runtime \
        --timestamp \
        --entitlements "${ENTITLEMENTS_FILE}" \
        --sign "${SIGNING_IDENTITY}" \
        "${APP_DIR}"
fi

echo "==> Verifying app bundle..."
plutil -lint "${INFO_PLIST}"
[ -s "${APP_ICON}" ] || fail "app icon is missing: ${APP_ICON}"
[ -x "${APP_BINARY}" ] || fail "app executable is missing: ${APP_BINARY}"

BUNDLE_EXECUTABLE="$(plutil -extract CFBundleExecutable raw "${INFO_PLIST}")"
[ "${BUNDLE_EXECUTABLE}" = "${APP_NAME}" ] \
    || fail "CFBundleExecutable is ${BUNDLE_EXECUTABLE}, expected ${APP_NAME}"
BUNDLE_VERSION="$(plutil -extract CFBundleVersion raw "${INFO_PLIST}")"
SHORT_VERSION="$(plutil -extract CFBundleShortVersionString raw "${INFO_PLIST}")"
[ "${BUNDLE_VERSION}" = "${SHORT_VERSION}" ] \
    || fail "bundle versions differ: ${BUNDLE_VERSION} vs ${SHORT_VERSION}"
BUNDLE_SCHEME="$(plutil -extract CFBundleURLTypes.0.CFBundleURLSchemes.0 raw "${INFO_PLIST}")"
[ "${BUNDLE_SCHEME}" = "${URL_SCHEME}" ] \
    || fail "URL scheme is ${BUNDLE_SCHEME}, expected ${URL_SCHEME}"

ACTUAL_ARCHS="$(lipo -archs "${APP_BINARY}")"
for arch in arm64 x86_64; do
    case " ${ACTUAL_ARCHS} " in
        *" ${arch} "*) ;;
        *) fail "missing ${arch} architecture (found: ${ACTUAL_ARCHS})" ;;
    esac
done
codesign --verify --deep --strict --verbose=2 "${APP_DIR}"
echo "    plist valid; icon present; architectures: ${ACTUAL_ARCHS}; version ${SHORT_VERSION}"
echo "    signature valid: ${SIGNING_IDENTITY}"

echo "==> Done: ${APP_DIR}"
