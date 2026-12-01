#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ARTIFACT_DIR="${ARTIFACT_DIR:-$ROOT_DIR/artifacts}"
CI_EVENT_NAME="${CI_EVENT_NAME:-}"
CI_TAG="${CI_TAG:-}"
CI_SHA="${CI_SHA:-}"
GITHUB_REPOSITORY="${GITHUB_REPOSITORY:-}"
TEMP_DIR=""
RELEASE_JSON=""
RELEASE_MARKER=""
GENERATED_NOTES=""

cleanup() {
  if [[ -n "$TEMP_DIR" && -d "$TEMP_DIR" ]]; then
    rm -rf "$TEMP_DIR" || true
  fi
}

trap cleanup EXIT

die() {
  echo "ci-publish-release: $*" >&2
  exit 1
}

require_command() {
  command -v "$1" >/dev/null 2>&1 || die "required command is unavailable: $1"
}

validate_tag() {
  [[ "$1" =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] ||
    die "tag must be strict vX.Y.Z without leading zeroes: $1"
}

verify_inputs() {
  local head_sha
  local notes_path

  [[ "$CI_EVENT_NAME" == "push" ]] ||
    die "publication is only allowed for a tag push"
  [[ -n "$CI_TAG" ]] || die "CI_TAG is required"
  validate_tag "$CI_TAG"
  [[ "$CI_SHA" =~ ^[0-9a-fA-F]{40}$ ]] ||
    die "CI_SHA must be a full commit SHA"
  [[ "$GITHUB_REPOSITORY" =~ ^[^/]+/[^/]+$ ]] ||
    die "GITHUB_REPOSITORY must be owner/name"
  require_command git
  head_sha="$(git -C "$ROOT_DIR" rev-parse HEAD)" ||
    die "could not determine checked-out commit"
  [[ "$head_sha" == "$CI_SHA" ]] ||
    die "checked-out commit $head_sha does not match CI_SHA $CI_SHA"

  notes_path="$ROOT_DIR/docs/releases/$CI_TAG.md"
  git -C "$ROOT_DIR" cat-file -e "$CI_SHA:docs/releases/$CI_TAG.md" 2>/dev/null ||
    die "release notes are not present in the exact tagged commit: $notes_path"
  [[ -f "$notes_path" ]] || die "release notes are missing: $notes_path"
}

verify_artifacts() {
  local arch
  local artifact_subdir
  local archive
  local checksum
  local archive_name
  local checksum_name
  local checksum_contents
  local child
  local child_name
  local -a children
  local -a archives
  local -a checksums

  require_command sha256sum
  [[ -d "$ARTIFACT_DIR" ]] || die "artifact directory is missing: $ARTIFACT_DIR"

  while IFS= read -r -d '' child; do
    child_name="$(basename "$child")"
    [[ "$child_name" == "arm64" || "$child_name" == "x86_64" ]] ||
      die "unexpected artifact directory: $child_name"
  done < <(find "$ARTIFACT_DIR" -mindepth 1 -maxdepth 1 -print0)

  for arch in arm64 x86_64; do
    artifact_subdir="$ARTIFACT_DIR/$arch"
    [[ -d "$artifact_subdir" ]] ||
      die "missing artifact directory for $arch: $artifact_subdir"

    children=()
    while IFS= read -r -d '' child; do
      children+=("$child")
    done < <(find "$artifact_subdir" -mindepth 1 -maxdepth 1 -print0)
    [[ "${#children[@]}" == "2" ]] ||
      die "$arch artifact must contain exactly two files"

    archives=()
    checksums=()
    for child in "${children[@]}"; do
      [[ -f "$child" ]] || die "artifact entry is not a regular file: $child"
      case "$(basename "$child")" in
        *.zip) archives+=("$child") ;;
        *.sha256) checksums+=("$child") ;;
        *) die "unexpected artifact file: $child" ;;
      esac
    done
    [[ "${#archives[@]}" == "1" && "${#checksums[@]}" == "1" ]] ||
      die "$arch artifact must contain one zip and one sha256 file"

    archive="${archives[0]}"
    checksum="${checksums[0]}"
    archive_name="$(basename "$archive")"
    checksum_name="$(basename "$checksum")"
    [[ "$archive_name" == "ProcessScope-${CI_TAG}-macos-$arch.zip" ]] ||
      die "unexpected archive name for $arch: $archive_name"
    [[ "$checksum_name" == "ProcessScope-${CI_TAG}-macos-$arch.sha256" ]] ||
      die "unexpected checksum name for $arch: $checksum_name"

    checksum_contents="$(<"$checksum")"
    [[ "$checksum_contents" =~ ^[0-9a-f]{64}[[:space:]][[:space:]]${archive_name}$ ]] ||
      die "checksum file is not an exact SHA-256 record: $checksum"
    (cd "$artifact_subdir" && sha256sum --check --strict "$checksum_name") ||
      die "checksum verification failed for $archive"
  done
}

resolve_tag_commit() {
  local object_sha
  local object_type
  local response
  local attempt

  response="$(gh api \
    "repos/$GITHUB_REPOSITORY/git/ref/tags/$CI_TAG" \
    --jq '.object.sha + "\t" + .object.type')" ||
    die "could not resolve remote tag $CI_TAG"
  read -r object_sha object_type <<<"$response"

  for attempt in 1 2 3 4; do
    case "$object_type" in
      commit)
        [[ "$object_sha" =~ ^[0-9a-fA-F]{40}$ ]] ||
          die "remote tag resolved to an invalid commit SHA"
        printf '%s\n' "$object_sha"
        return
        ;;
      tag)
        response="$(gh api \
          "repos/$GITHUB_REPOSITORY/git/tags/$object_sha" \
          --jq '.object.sha + "\t" + .object.type')" ||
          die "could not resolve annotated tag object for $CI_TAG"
        read -r object_sha object_type <<<"$response"
        ;;
      *)
        die "remote tag $CI_TAG has unsupported object type: $object_type"
        ;;
    esac
  done

  die "remote tag $CI_TAG has too many annotated-tag indirections"
}

verify_tag_commit() {
  local remote_commit
  remote_commit="$(resolve_tag_commit)"
  [[ "$remote_commit" == "$CI_SHA" ]] ||
    die "remote tag $CI_TAG points to $remote_commit, expected $CI_SHA"
}

extract_http_body() {
  awk '
    BEGIN { in_body = 0 }
    {
      sub(/\r$/, "")
      if (in_body) {
        print
      } else if ($0 == "") {
        in_body = 1
      }
    }
  '
}

load_release_by_tag() {
  local endpoint
  local response
  local gh_status
  local http_status

  endpoint="repos/$GITHUB_REPOSITORY/releases/tags/$CI_TAG"
  set +e
  response="$(gh api --include "$endpoint" 2>&1)"
  gh_status=$?
  set -e
  http_status="$(printf '%s\n' "$response" | awk '$1 ~ /^HTTP\// { status = $2 } END { print status }')"

  case "$http_status" in
    404)
      return 1
      ;;
    2[0-9][0-9])
      [[ "$gh_status" == "0" ]] ||
        die "GitHub Release lookup failed for $CI_TAG (HTTP $http_status)"
      printf '%s\n' "$response" | extract_http_body >"$RELEASE_JSON"
      jq -e 'type == "object" and (.assets | type == "array")' "$RELEASE_JSON" >/dev/null ||
        die "GitHub Release lookup returned invalid JSON for $CI_TAG"
      return 0
      ;;
    *)
      die "could not safely determine whether GitHub Release $CI_TAG exists (HTTP ${http_status:-unknown})"
      ;;
  esac
}

verify_draft_identity() {
  local release_tag
  local target_commitish
  local draft
  local body

  release_tag="$(jq -r '.tag_name // empty' "$RELEASE_JSON")"
  target_commitish="$(jq -r '.target_commitish // empty' "$RELEASE_JSON")"
  draft="$(jq -r '(.draft // false) | tostring' "$RELEASE_JSON")"
  body="$(jq -r '.body // ""' "$RELEASE_JSON")"

  [[ "$release_tag" == "$CI_TAG" ]] ||
    die "GitHub Release tag mismatch: $release_tag (expected $CI_TAG)"
  [[ "$draft" == "true" ]] ||
    die "GitHub Release $CI_TAG is already published; refusing to edit it"
  [[ "$target_commitish" == "$CI_SHA" ]] ||
    die "GitHub Release $CI_TAG targets $target_commitish, expected $CI_SHA"
  [[ "$body" == *"$RELEASE_MARKER"* ]] ||
    die "GitHub Release $CI_TAG is not the draft created by this workflow"
}

verify_draft_assets() {
  local require_complete="$1"
  local arm64_archive="ProcessScope-${CI_TAG}-macos-arm64.zip"
  local arm64_checksum="ProcessScope-${CI_TAG}-macos-arm64.sha256"
  local x86_64_archive="ProcessScope-${CI_TAG}-macos-x86_64.zip"
  local x86_64_checksum="ProcessScope-${CI_TAG}-macos-x86_64.sha256"
  local asset_count
  local seen_count=0
  local asset_name
  local seen_assets='|'

  asset_count="$(jq -r '.assets | length' "$RELEASE_JSON")"
  while IFS= read -r asset_name; do
    case "$asset_name" in
      "$arm64_archive"|"$arm64_checksum"|"$x86_64_archive"|"$x86_64_checksum")
        ;;
      *)
        die "GitHub Release $CI_TAG has an unexpected asset: $asset_name"
        ;;
    esac
    [[ "$seen_assets" != *"|$asset_name|"* ]] ||
      die "GitHub Release $CI_TAG has a duplicate asset: $asset_name"
    seen_assets="${seen_assets}${asset_name}|"
    seen_count=$((seen_count + 1))
  done < <(jq -r '.assets[] | .name' "$RELEASE_JSON")
  [[ "$seen_count" == "$asset_count" ]] ||
    die "could not validate all assets on GitHub Release $CI_TAG"

  if [[ "$require_complete" == "1" ]]; then
    [[ "$asset_count" == "4" ]] ||
      die "GitHub Release $CI_TAG does not have exactly four expected assets"
    for asset_name in "$arm64_archive" "$arm64_checksum" "$x86_64_archive" "$x86_64_checksum"; do
      [[ "$seen_assets" == *"|$asset_name|"* ]] ||
        die "GitHub Release $CI_TAG is missing asset: $asset_name"
    done
  fi
}

revalidate_draft() {
  local require_complete="$1"
  load_release_by_tag || die "expected workflow draft release is missing for $CI_TAG"
  verify_draft_identity
  verify_draft_assets "$require_complete"
}

create_draft_release() {
  local release_url
  local create_help
  local -a create_guard_args

  create_guard_args=(--target "$CI_SHA")
  create_help="$(gh release create --repo "$GITHUB_REPOSITORY" --help 2>&1)" ||
    die "could not inspect gh release create options"
  if grep -q -- '--verify-tag' <<<"$create_help"; then
    create_guard_args+=(--verify-tag)
  fi
  release_url="$(gh release create "$CI_TAG" \
    --repo "$GITHUB_REPOSITORY" \
    --draft \
    "${create_guard_args[@]}" \
    --title "ProcessScope $CI_TAG" \
    --notes-file "$GENERATED_NOTES")" ||
    die "could not create draft GitHub Release for $CI_TAG"
  echo "created draft release: $release_url"
}

update_draft_notes() {
  gh release edit "$CI_TAG" \
    --repo "$GITHUB_REPOSITORY" \
    --title "ProcessScope $CI_TAG" \
    --notes-file "$GENERATED_NOTES" ||
    die "could not update draft GitHub Release notes for $CI_TAG"
}

publish_release() {
  local notes_path="$ROOT_DIR/docs/releases/$CI_TAG.md"
  local -a assets

  require_command gh
  require_command jq
  [[ -n "${GH_TOKEN:-}" || -n "${GITHUB_TOKEN:-}" ]] ||
    die "a GitHub token is required for publication"

  TEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/processscope-publish.XXXXXX")"
  RELEASE_JSON="$TEMP_DIR/release.json"
  GENERATED_NOTES="$TEMP_DIR/release-notes.md"
  RELEASE_MARKER="<!-- processscope-release:${CI_SHA} -->"
  {
    cat "$notes_path"
    printf '%s\n' \
      '' \
      '## Downloads and signing' \
      '' \
      'The attached apps support macOS 13 or later on Apple Silicon (arm64) and Intel (x86_64).' \
      'They are ad-hoc signed for integrity checks only; they are NOT Developer ID signed and are not notarized.' \
      'macOS may require manual approval in Privacy & Security before opening the app.' \
      '' \
      "$RELEASE_MARKER"
  } >"$GENERATED_NOTES"

  verify_tag_commit
  if load_release_by_tag; then
    revalidate_draft 0
    verify_tag_commit
    update_draft_notes
    revalidate_draft 0
  else
    create_draft_release
    revalidate_draft 0
  fi

  assets=(
    "$ARTIFACT_DIR/arm64/ProcessScope-${CI_TAG}-macos-arm64.zip"
    "$ARTIFACT_DIR/arm64/ProcessScope-${CI_TAG}-macos-arm64.sha256"
    "$ARTIFACT_DIR/x86_64/ProcessScope-${CI_TAG}-macos-x86_64.zip"
    "$ARTIFACT_DIR/x86_64/ProcessScope-${CI_TAG}-macos-x86_64.sha256"
  )
  gh release upload "$CI_TAG" \
    --repo "$GITHUB_REPOSITORY" \
    --clobber \
    "${assets[@]}" ||
    die "could not upload all release assets; the draft was left for a safe retry"

  revalidate_draft 1
  verify_tag_commit
  revalidate_draft 1
  gh release edit "$CI_TAG" --repo "$GITHUB_REPOSITORY" --draft=false ||
    die "could not publish GitHub Release $CI_TAG; the draft remains for inspection"
  echo "published GitHub Release: $CI_TAG"
}

verify_inputs
verify_artifacts
verify_tag_commit
publish_release
