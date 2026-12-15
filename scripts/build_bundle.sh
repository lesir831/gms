#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

BUNDLE_ID="net.lesir.gms"
APP_NAME="gms.app"
BUILD_DIR="${BUILD_DIR:-$REPO_ROOT/build}"
APP_BUNDLE="$BUILD_DIR/$APP_NAME"
ENTITLEMENTS_SRC="$REPO_ROOT/Resources/GMS.entitlements"
INFO_PLIST_SRC="$REPO_ROOT/Resources/Info.plist"
LAUNCH_AGENT_SRC="$REPO_ROOT/Resources/net.lesir.gms.plist"
SKILL_SRC="$REPO_ROOT/SkillBundle/remote-mac-gui"

TMP_ENTITLEMENTS=""
cleanup() {
  if [[ -n "$TMP_ENTITLEMENTS" && -f "$TMP_ENTITLEMENTS" ]]; then
    rm -f "$TMP_ENTITLEMENTS"
  fi
}
trap cleanup EXIT

detect_identity() {
  local prefix="$1"
  local identities
  identities="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  printf '%s\n' "$identities" | awk -v pat="\"$prefix" '
    index($0, pat) > 0 {
      for (i = 1; i <= NF; i++) {
        if ($i ~ /^[0-9A-Fa-f]{40}$/) {
          print $i
          exit
        }
      }
    }
  '
}

describe_identity() {
  local sha="$1"
  local identities
  identities="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  printf '%s\n' "$identities" | awk -v h="$sha" '
    index($0, h) > 0 {
      sub(/^[[:space:]]*[0-9]+\)[[:space:]]+/, "")
      print
      exit
    }
  '
}

echo "==> Building release binaries via SwiftPM..."
cd "$REPO_ROOT"
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

DAEMON_BIN="$BIN_DIR/GMSDaemon"
CLI_BIN="$BIN_DIR/gms-cli"

if [[ ! -x "$DAEMON_BIN" ]]; then
  echo "ERROR: Missing daemon binary at $DAEMON_BIN" >&2
  exit 1
fi
if [[ ! -x "$CLI_BIN" ]]; then
  echo "ERROR: Missing CLI binary at $CLI_BIN" >&2
  exit 1
fi

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p \
  "$APP_BUNDLE/Contents/MacOS" \
  "$APP_BUNDLE/Contents/Resources/SkillBundle/remote-mac-gui/scripts"

cp "$INFO_PLIST_SRC" "$APP_BUNDLE/Contents/Info.plist"
printf 'APPL????' > "$APP_BUNDLE/Contents/PkgInfo"

# Icon Composer assets require Xcode 26+. Keep the Swift 6 / Xcode 16 build usable.
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
if [[ "${SDK_VERSION%%.*}" -ge 26 ]] && xcrun --find actool >/dev/null 2>&1; then
  echo "==> Compiling Liquid Glass app icon..."
  xcrun actool "$REPO_ROOT/Resources/AppIcon.icon" \
    --compile "$APP_BUNDLE/Contents/Resources" \
    --platform macosx \
    --minimum-deployment-target "$(plutil -extract LSMinimumSystemVersion raw -o - "$INFO_PLIST_SRC")" \
    --app-icon AppIcon \
    --output-partial-info-plist "$BUILD_DIR/AppIcon.plist" \
    --output-format human-readable-text
  test -s "$APP_BUNDLE/Contents/Resources/Assets.car"
else
  echo "==> Using classic app icon (Icon Composer compiler unavailable)."
  plutil -remove CFBundleIconName "$APP_BUNDLE/Contents/Info.plist"
fi
# actool also writes a reduced .icns. Install the full 16–1024 px set last.
cp "$REPO_ROOT/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

cp "$DAEMON_BIN" "$APP_BUNDLE/Contents/MacOS/GMSDaemon"
cp "$CLI_BIN" "$APP_BUNDLE/Contents/MacOS/gms-cli"
chmod 755 "$APP_BUNDLE/Contents/MacOS/GMSDaemon" "$APP_BUNDLE/Contents/MacOS/gms-cli"

cp "$REPO_ROOT/scripts/install_local.sh" "$APP_BUNDLE/Contents/Resources/install_local.sh"
cp "$LAUNCH_AGENT_SRC" "$APP_BUNDLE/Contents/Resources/net.lesir.gms.plist"
cp "$SKILL_SRC/SKILL.md" "$APP_BUNDLE/Contents/Resources/SkillBundle/remote-mac-gui/SKILL.md"
cp "$SKILL_SRC/scripts/with-mac-gui.sh" "$APP_BUNDLE/Contents/Resources/SkillBundle/remote-mac-gui/scripts/with-mac-gui.sh"
chmod 755 "$APP_BUNDLE/Contents/Resources/SkillBundle/remote-mac-gui/scripts/with-mac-gui.sh"

EFFECTIVE_ENTITLEMENTS="$ENTITLEMENTS_SRC"
if [[ -n "${PROVISIONING_PROFILE:-}" ]]; then
  if [[ ! -f "$PROVISIONING_PROFILE" ]]; then
    echo "ERROR: PROVISIONING_PROFILE not found: $PROVISIONING_PROFILE" >&2
    exit 1
  fi
  cp "$PROVISIONING_PROFILE" "$APP_BUNDLE/Contents/embedded.provisionprofile"
  echo "==> Embedded provisioning profile: $PROVISIONING_PROFILE"

  if [[ -n "${KEYCHAIN_ACCESS_GROUP:-}" ]]; then
    TMP_ENTITLEMENTS="$(mktemp "${TMPDIR:-/tmp}/GMS.entitlements.XXXXXX")"
    cp "$ENTITLEMENTS_SRC" "$TMP_ENTITLEMENTS"
    /usr/libexec/PlistBuddy -c "Add :keychain-access-groups array" "$TMP_ENTITLEMENTS"
    /usr/libexec/PlistBuddy -c "Add :keychain-access-groups:0 string $KEYCHAIN_ACCESS_GROUP" "$TMP_ENTITLEMENTS"
    EFFECTIVE_ENTITLEMENTS="$TMP_ENTITLEMENTS"
    echo "==> Merged keychain-access-groups entitlement: $KEYCHAIN_ACCESS_GROUP"
  fi
elif [[ -n "${KEYCHAIN_ACCESS_GROUP:-}" ]]; then
  echo "ERROR: KEYCHAIN_ACCESS_GROUP requires PROVISIONING_PROFILE to avoid macOS AMFI SIGKILL." >&2
  exit 1
fi

SIGN_ID="${SIGN_IDENTITY:-}"
if [[ -z "$SIGN_ID" ]]; then
  SIGN_ID="$(detect_identity "Developer ID Application:")"
  if [[ -z "$SIGN_ID" ]]; then
    SIGN_ID="$(detect_identity "Apple Development:")"
  fi
fi

if [[ -z "$SIGN_ID" || "$SIGN_ID" == "-" ]]; then
  SIGN_ID="-"
  echo "WARNING: No Developer ID Application or Apple Development signing identity found." >&2
  echo "WARNING: Falling back to ad-hoc code signing (--identifier $BUNDLE_ID)." >&2
  echo "WARNING: After rebuilding, macOS TCC permissions (Accessibility & Screen Recording) may need to be re-granted." >&2
else
  DESC="$(describe_identity "$SIGN_ID")"
  echo "==> Signing with identity: ${DESC:-$SIGN_ID}"
fi

echo "==> Signing embedded CLI binary (gms-cli)..."
if [[ "$SIGN_ID" == "-" ]]; then
  codesign --force --sign - --identifier "${BUNDLE_ID}.cli" "$APP_BUNDLE/Contents/MacOS/gms-cli"
else
  codesign --force --options runtime --timestamp --sign "$SIGN_ID" --identifier "${BUNDLE_ID}.cli" "$APP_BUNDLE/Contents/MacOS/gms-cli"
fi

echo "==> Signing app bundle ($APP_NAME)..."
if [[ "$SIGN_ID" == "-" ]]; then
  codesign --force --sign - --identifier "$BUNDLE_ID" --entitlements "$EFFECTIVE_ENTITLEMENTS" "$APP_BUNDLE"
else
  codesign --force --options runtime --timestamp --sign "$SIGN_ID" --entitlements "$EFFECTIVE_ENTITLEMENTS" "$APP_BUNDLE"
fi

echo "==> Verifying bundle signature..."
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

echo "==> Built and verified: $APP_BUNDLE"
