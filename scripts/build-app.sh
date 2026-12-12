#!/usr/bin/env bash
# Builds dist/Airband.app: release binary, the
# Liquid Glass icon (Assets.car + AppIcon.icns),
# and an inside-out code signature (no --deep).
#
# Airband runs in the App Sandbox with no network entitlement. This fork has no
# auto-updater (Sparkle removed): nothing in the bundle can reach the network.
#
# Environment:
#   DEVELOPER_DIR   Xcode to build with (default: /Applications/Xcode.app/Contents/Developer)
#   VERSION         CFBundleShortVersionString (default: derived from git tags/HEAD)
#   BUILD_NUMBER    CFBundleVersion (default: git rev-list --count HEAD)
#   SIGN_IDENTITY   codesign identity; "-" for ad-hoc. Default: the Developer ID
#                   identity below if it's in the keychain, otherwise ad-hoc.
set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="Airband"
DIST="dist"
APP="${DIST}/${APP_NAME}.app"
ENTITLEMENTS="Resources/Airband.entitlements"
DEFAULT_IDENTITY="Developer ID Application: Kaeden Murphy (28AUT7GBK3)"

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
export SDKROOT
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
MIN_MACOS="$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" Resources/Info.plist)"
SWIFT="$(xcrun --find swift)"
# SwiftPM's link step stamps an older SDK version into LC_BUILD_VERSION than the
# SDK it compiled against; AppKit keys Liquid Glass behavior off that stamp.
SWIFT_BUILD=("$SWIFT" build -c release --arch arm64
    -Xswiftc -sdk -Xswiftc "$SDKROOT"
    -Xlinker -platform_version -Xlinker macos -Xlinker "$MIN_MACOS" -Xlinker "$SDK_VERSION")

if [[ -z "${SIGN_IDENTITY:-}" ]]; then
    if security find-identity -v -p codesigning | grep -qF "$DEFAULT_IDENTITY"; then
        SIGN_IDENTITY="$DEFAULT_IDENTITY"
    else
        SIGN_IDENTITY="-"
    fi
fi

echo "==> Building ${APP_NAME} (SDK ${SDK_VERSION}: ${SDKROOT})"
"${SWIFT_BUILD[@]}"
BIN_DIR="$("${SWIFT_BUILD[@]}" --show-bin-path)"

echo "==> Checking LC_BUILD_VERSION (Liquid Glass needs sdk >= 26)"
build_version="$(otool -l "${BIN_DIR}/${APP_NAME}" | grep -A4 LC_BUILD_VERSION)"
echo "$build_version"
linked_sdk="$(awk '/ sdk /{print $2}' <<<"$build_version")"
if [[ "$linked_sdk" != "$SDK_VERSION" ]] || (( ${linked_sdk%%.*} < 26 )); then
    echo "error: binary is stamped sdk ${linked_sdk}, expected ${SDK_VERSION} (>= 26)" >&2
    exit 1
fi

echo "==> Assembling ${APP}"
rm -rf "$APP"
mkdir -p "${APP}/Contents/MacOS" "${APP}/Contents/Resources"
cp "${BIN_DIR}/${APP_NAME}" "${APP}/Contents/MacOS/${APP_NAME}"
cp Resources/Info.plist "${APP}/Contents/Info.plist"
printf "APPL????" > "${APP}/Contents/PkgInfo"

PLIST="${APP}/Contents/Info.plist"
# Always derive version & build number from git unless explicitly overridden so
# local/dev builds can never silently stamp a stale Info.plist version.
if [[ -z "${VERSION:-}" ]] && git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    exact_tag="$(git describe --tags --exact-match --match 'v*' 2>/dev/null || true)"
    dirty_suffix=""
    [[ -n "$(git status --porcelain 2>/dev/null || true)" ]] && dirty_suffix="-dirty"
    if [[ -n "$exact_tag" && -z "$dirty_suffix" ]]; then
        VERSION="${exact_tag#v}"
    elif desc="$(git describe --tags --long --match 'v*' --abbrev=7 2>/dev/null || true)" && [[ -n "$desc" ]]; then
        # e.g. v1.1.0-2-g9b1e4f6 -> 1.1.0-dev.2+9b1e4f6
        base_tag="${desc%-*-g*}"
        rest="${desc#"${base_tag}-"}"
        commits_ahead="${rest%-g*}"
        short_sha="${rest##*-g}"
        VERSION="${base_tag#v}-dev.${commits_ahead}+${short_sha}${dirty_suffix}"
    else
        short_sha="$(git rev-parse --short=7 HEAD 2>/dev/null || echo unknown)"
        VERSION="0.0.0-dev+${short_sha}${dirty_suffix}"
    fi
fi
if [[ -z "${BUILD_NUMBER:-}" ]] && git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    BUILD_NUMBER="$(git rev-list --count HEAD)"
fi
[[ -n "${VERSION:-}" ]] && /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" "$PLIST"
[[ -n "${BUILD_NUMBER:-}" ]] && /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD_NUMBER}" "$PLIST"
echo "==> Stamped version $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST") ($(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST"))"

echo "==> Copying native language resources"
for localization in Sources/Airband/Resources/*.lproj; do
    ditto "$localization" "${APP}/Contents/Resources/$(basename "$localization")"
done

echo "==> Compiling Resources/AppIcon.icon (Liquid Glass Assets.car + AppIcon.icns fallback)"
# scripts/make-icon.swift regenerates Resources/AppIcon.icon; it's checked in, so builds don't rerun it.
ICON_TMP="$(mktemp -d)"
xcrun actool Resources/AppIcon.icon \
    --compile "${APP}/Contents/Resources" \
    --platform macosx \
    --target-device mac \
    --minimum-deployment-target "$MIN_MACOS" \
    --app-icon AppIcon \
    --output-partial-info-plist "${ICON_TMP}/partial.plist" \
    --errors --warnings --output-format human-readable-text
rm -rf "$ICON_TMP"
for f in Assets.car AppIcon.icns; do
    if [[ ! -s "${APP}/Contents/Resources/${f}" ]]; then
        echo "error: actool didn't produce ${f}" >&2
        exit 1
    fi
done
if ! xcrun assetutil --info "${APP}/Contents/Resources/Assets.car" | grep -q '"AssetType" : "IconImageStack"'; then
    echo "error: Assets.car has no AppIcon icon stack" >&2
    exit 1
fi
if [[ "$(/usr/libexec/PlistBuddy -c "Print :CFBundleIconName" "$PLIST")" != "AppIcon" ]]; then
    echo "error: Info.plist CFBundleIconName must be AppIcon" >&2
    exit 1
fi

echo "==> Signing inside-out with: ${SIGN_IDENTITY}"
if [[ "$SIGN_IDENTITY" == "-" ]]; then
    sign=(codesign --force --sign - --timestamp=none)
else
    sign=(codesign --force --sign "$SIGN_IDENTITY" --options runtime --timestamp)
fi

"${sign[@]}" --entitlements "$ENTITLEMENTS" "$APP"

codesign --verify --deep --strict --verbose=2 "$APP"

echo "==> Checking sandbox entitlements"
ENT_TMP="$(mktemp)"
trap 'rm -f "$ENT_TMP"' EXIT
entitlement() { # <path> <key>: prints the value, or nothing if absent
    codesign -d --entitlements - --xml "$1" >"$ENT_TMP" 2>/dev/null || true
    [[ -s "$ENT_TMP" ]] || return 0
    /usr/libexec/PlistBuddy -c "Print :$2" "$ENT_TMP" 2>/dev/null || true
}
if [[ -e "${APP}/Contents/Frameworks/Sparkle.framework" ]] || otool -L "${APP}/Contents/MacOS/${APP_NAME}" | grep -qi sparkle; then
    echo "error: ${APP} must not contain or link Sparkle" >&2
    exit 1
fi
echo "==> Built ${APP}"
