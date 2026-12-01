#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/ProcessScope.app"
RELEASE_DIR="$DIST_DIR/release"
PLIST_PATH="$ROOT_DIR/Resources/Info.plist"
ICON_PATH="$ROOT_DIR/Resources/AppIcon.icns"

CI_EVENT_NAME="${CI_EVENT_NAME:-}"
CI_TAG="${CI_TAG:-}"
CI_ARCH="${CI_ARCH:-}"
TEMP_DIR=""

cleanup() {
  if [[ -n "$TEMP_DIR" ]]; then
    rm -rf "$TEMP_DIR"
  fi
}

trap cleanup EXIT

die() {
  echo "ci-release: $*" >&2
  exit 1
}

require_command() {
  command -v "$1" >/dev/null 2>&1 || die "required command is unavailable: $1"
}

read_plist_value() {
  plutil -extract "$1" raw -o - "$PLIST_PATH"
}

validate_version() {
  local version="$1"
  [[ "$version" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] ||
    die "version must be strict X.Y.Z without leading zeroes: $version"
}

validate_tag() {
  local tag="$1"
  [[ "$tag" =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] ||
    die "tag must be strict vX.Y.Z without leading zeroes: $tag"
}

minimum_is_macos_13() {
  local minimum="$1"
  [[ "$minimum" == "13" || "$minimum" == "13.0" ]]
}

validate_input() {
  local bundle_id
  local short_version
  local bundle_version
  local minimum_os
  local icon_file
  local executable
  local release_tag
  local notes_path

  require_command plutil
  [[ -f "$PLIST_PATH" ]] || die "missing bundle metadata: $PLIST_PATH"
  plutil -lint "$PLIST_PATH" >/dev/null || die "invalid bundle metadata: $PLIST_PATH"

  bundle_id="$(read_plist_value CFBundleIdentifier)" ||
    die "CFBundleIdentifier is missing from $PLIST_PATH"
  short_version="$(read_plist_value CFBundleShortVersionString)" ||
    die "CFBundleShortVersionString is missing from $PLIST_PATH"
  bundle_version="$(read_plist_value CFBundleVersion)" ||
    die "CFBundleVersion is missing from $PLIST_PATH"
  minimum_os="$(read_plist_value LSMinimumSystemVersion)" ||
    die "LSMinimumSystemVersion is missing from $PLIST_PATH"
  icon_file="$(read_plist_value CFBundleIconFile)" ||
    die "CFBundleIconFile is missing from $PLIST_PATH"
  executable="$(read_plist_value CFBundleExecutable)" ||
    die "CFBundleExecutable is missing from $PLIST_PATH"

  [[ "$bundle_id" == "com.processscope.app" ]] ||
    die "unexpected bundle identifier: $bundle_id"
  validate_version "$short_version"
  [[ "$bundle_version" =~ ^[0-9]+$ ]] ||
    die "CFBundleVersion must be numeric: $bundle_version"
  minimum_is_macos_13 "$minimum_os" ||
    die "LSMinimumSystemVersion must be exactly macOS 13.0: $minimum_os"
  [[ "$icon_file" == "AppIcon.icns" ]] ||
    die "unexpected CFBundleIconFile: $icon_file"
  [[ "$executable" == "ProcessScope" ]] ||
    die "unexpected CFBundleExecutable: $executable"

  case "$CI_EVENT_NAME" in
    push)
      [[ -n "$CI_TAG" ]] || die "tag push is missing CI_TAG"
      validate_tag "$CI_TAG"
      release_tag="$CI_TAG"
      [[ "$release_tag" == "v$short_version" ]] ||
        die "tag $release_tag does not match plist version v$short_version"
      notes_path="$ROOT_DIR/docs/releases/$release_tag.md"
      [[ -f "$notes_path" ]] ||
        die "release notes are missing from the tagged commit: $notes_path"
      ;;
    workflow_dispatch)
      [[ -z "$CI_TAG" ]] ||
        die "workflow_dispatch must not set CI_TAG"
      release_tag="v$short_version"
      notes_path="$ROOT_DIR/docs/releases/$release_tag.md"
      if [[ -e "$notes_path" && ! -f "$notes_path" ]]; then
        die "manual release note path is not a regular file: $notes_path"
      fi
      ;;
    *)
      die "unsupported CI event: ${CI_EVENT_NAME:-<empty>}"
      ;;
  esac

  printf '%s\n' "$release_tag"
}

validate_architecture_name() {
  [[ "$1" == "arm64" || "$1" == "x86_64" ]] ||
    die "unsupported release architecture: $1"
}

validate_macho_deployment_target() {
  local executable="$1"
  local build_info
  local minimum_versions
  local minimum

  if command -v vtool >/dev/null 2>&1; then
    build_info="$(vtool -show-build "$executable" 2>&1)" ||
      die "could not inspect Mach-O deployment target: $executable"
    minimum_versions="$(awk '$1 == "minos" { print $2 }' <<<"$build_info")"
  else
    require_command otool
    build_info="$(otool -l "$executable" 2>&1)" ||
      die "could not inspect Mach-O load commands: $executable"
    minimum_versions="$(awk '
      $1 == "cmd" { load_command = $2 }
      load_command == "LC_BUILD_VERSION" && $1 == "minos" { print $2 }
      load_command == "LC_VERSION_MIN_MACOSX" && $1 == "version" { print $2 }
    ' <<<"$build_info")"
  fi

  [[ -n "$minimum_versions" ]] ||
    die "Mach-O deployment target is missing: $executable"
  while IFS= read -r minimum; do
    [[ "$minimum" == "13" || "$minimum" == "13.0" ]] ||
      die "Mach-O deployment target must be exactly macOS 13.0: $minimum"
  done <<<"$minimum_versions"
}

validate_app() {
  local candidate="$1"
  local expected_arch="$2"
  local candidate_plist="$candidate/Contents/Info.plist"
  local executable_name
  local executable_path
  local bundle_id
  local short_version
  local bundle_version
  local minimum_os
  local icon_file
  local actual_arch
  local signature_details

  [[ -d "$candidate" ]] || die "app bundle is missing: $candidate"
  [[ -f "$candidate_plist" ]] || die "app Info.plist is missing: $candidate_plist"
  plutil -lint "$candidate_plist" >/dev/null ||
    die "invalid app Info.plist: $candidate_plist"
  [[ -f "$PLIST_PATH" ]] || die "source Info.plist is missing: $PLIST_PATH"
  cmp -s "$PLIST_PATH" "$candidate_plist" ||
    die "app Info.plist does not exactly match Resources/Info.plist"

  executable_name="$(plutil -extract CFBundleExecutable raw -o - "$candidate_plist")"
  executable_path="$candidate/Contents/MacOS/$executable_name"
  bundle_id="$(plutil -extract CFBundleIdentifier raw -o - "$candidate_plist")"
  short_version="$(plutil -extract CFBundleShortVersionString raw -o - "$candidate_plist")"
  bundle_version="$(plutil -extract CFBundleVersion raw -o - "$candidate_plist")"
  minimum_os="$(plutil -extract LSMinimumSystemVersion raw -o - "$candidate_plist")"
  icon_file="$(plutil -extract CFBundleIconFile raw -o - "$candidate_plist")"

  [[ "$executable_name" == "ProcessScope" ]] ||
    die "unexpected app executable: $executable_name"
  [[ -x "$executable_path" ]] || die "app executable is missing: $executable_path"
  [[ "$bundle_id" == "com.processscope.app" ]] ||
    die "unexpected app bundle identifier: $bundle_id"
  validate_version "$short_version"
  [[ "$bundle_version" =~ ^[0-9]+$ ]] ||
    die "app CFBundleVersion must be numeric: $bundle_version"
  minimum_is_macos_13 "$minimum_os" ||
    die "app requires exactly macOS 13.0: $minimum_os"
  [[ "$icon_file" == "AppIcon.icns" ]] ||
    die "app must use AppIcon.icns: $icon_file"
  [[ -s "$candidate/Contents/Resources/AppIcon.icns" ]] ||
    die "app icon is missing or empty: $candidate/Contents/Resources/AppIcon.icns"
  [[ -s "$ICON_PATH" ]] || die "source app icon is missing or empty: $ICON_PATH"
  cmp -s "$ICON_PATH" "$candidate/Contents/Resources/AppIcon.icns" ||
    die "app icon does not match Resources/AppIcon.icns"

  require_command lipo
  actual_arch="$(lipo -archs "$executable_path")" ||
    die "could not inspect app architecture: $executable_path"
  [[ "$actual_arch" == "$expected_arch" ]] ||
    die "unexpected app architecture: $actual_arch (expected $expected_arch)"
  validate_macho_deployment_target "$executable_path"

  require_command codesign
  codesign --verify --deep --strict --verbose=1 "$candidate" >/dev/null ||
    die "app signature verification failed: $candidate"
  signature_details="$(codesign --display --verbose=4 "$candidate" 2>&1)" ||
    die "app signature inspection failed: $candidate"
  grep -q '^Signature=adhoc$' <<<"$signature_details" ||
    die "app must carry an ad-hoc signature: $candidate"
}

package_release() {
  local release_tag
  local archive
  local checksum
  local digest
  local extraction_dir

  release_tag="$(validate_input)"
  [[ -n "$CI_ARCH" ]] || die "CI_ARCH is required for packaging"
  validate_architecture_name "$CI_ARCH"

  [[ -d "$APP_DIR" ]] || die "canonical app bundle is missing: $APP_DIR"
  require_command ditto
  require_command shasum
  validate_app "$APP_DIR" "$CI_ARCH"

  mkdir -p "$DIST_DIR"
  rm -rf "$RELEASE_DIR"
  mkdir "$RELEASE_DIR"

  archive="$RELEASE_DIR/ProcessScope-${release_tag}-macos-${CI_ARCH}.zip"
  checksum="$RELEASE_DIR/ProcessScope-${release_tag}-macos-${CI_ARCH}.sha256"
  ditto -c -k --sequesterRsrc --keepParent "$APP_DIR" "$archive"
  [[ -s "$archive" ]] || die "archive was not created: $archive"

  digest="$(shasum -a 256 "$archive" | awk '{print $1}')"
  [[ "$digest" =~ ^[0-9a-f]{64}$ ]] || die "could not compute SHA-256 for $archive"
  printf '%s  %s\n' "$digest" "$(basename "$archive")" >"$checksum"

  extraction_dir="$(mktemp -d "${TMPDIR:-/tmp}/processscope-release.XXXXXX")"
  TEMP_DIR="$extraction_dir"
  ditto -x -k "$archive" "$extraction_dir"
  validate_app "$extraction_dir/ProcessScope.app" "$CI_ARCH"
  rm -rf "$TEMP_DIR"
  TEMP_DIR=""

  [[ "$(find "$RELEASE_DIR" -mindepth 1 -maxdepth 1 -type f | wc -l | tr -d ' ')" == "2" ]] ||
    die "release output must contain exactly one archive and one checksum"
  echo "created: $archive"
  echo "created: $checksum"
}

case "${1:-}" in
  validate-input)
    validate_input >/dev/null
    ;;
  package)
    package_release
    ;;
  *)
    echo "usage: $0 {validate-input|package}" >&2
    exit 2
    ;;
esac
