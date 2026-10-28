#!/usr/bin/env bash
# Checks the Nextcloud App Store for newer compatible versions of signed apps
# in apps.json. Downloads new tarballs, verifies App Store signatures, computes
# sha256, and updates the manifest in place. Writes changelog sections to
# build/changelog.md for review notes.
#
# Usage:
#   ./update-apps.sh [path/to/apps.json]
#
# Dependencies: bash, curl, jq, sha256sum, openssl
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/appstore.sh
source "$SCRIPT_DIR/lib/appstore.sh"

MANIFEST="${1:-${SCRIPT_DIR}/../apps.json}"

if [ ! -f "$MANIFEST" ]; then
  echo "FATAL: manifest not found: $MANIFEST" >&2
  exit 1
fi

NC_VERSION=$(jq -r '.nextcloud_version' "$MANIFEST")
if [ -z "$NC_VERSION" ] || [ "$NC_VERSION" = "null" ]; then
  echo "FATAL: nextcloud_version not set in manifest" >&2
  exit 1
fi

echo "Fetching app catalog for Nextcloud ${NC_VERSION}..."
CATALOG=$(mktemp)
appstore_fetch_catalog "$NC_VERSION" "$CATALOG"

APPS=$(jq -r '.apps | keys[]' "$MANIFEST")
UPDATED=0
FAILED=0
CHANGELOG_FILE=$(mktemp)

# Work on a copy — only overwrite the original if all updates succeed
MANIFEST_TMP=$(mktemp)
cp "$MANIFEST" "$MANIFEST_TMP"
trap 'rm -f "$MANIFEST_TMP"' EXIT

for APP in $APPS; do
  CURRENT_VERSION=$(jq -r --arg app "$APP" '.apps[$app].version' "$MANIFEST")
  if ! appstore_manifest_entry_is_complete "$MANIFEST" "$APP"; then
    echo "FATAL: $APP is incomplete in $MANIFEST; run build/scripts/add-app.sh $APP first" >&2
    FAILED=$((FAILED + 1))
    continue
  fi

  RELEASE_JSON=$(mktemp)
  if ! appstore_select_release "$CATALOG" "$APP" "" "$RELEASE_JSON"; then
    echo "WARNING: $APP has no stable releases for NC $NC_VERSION — skipping"
    rm -f "$RELEASE_JSON"
    continue
  fi

  LATEST_VERSION=$(jq -r '.version' "$RELEASE_JSON")
  DOWNLOAD_URL=$(jq -r '.download' "$RELEASE_JSON")
  CHANGELOG=$(jq -r '.changelog // empty' "$RELEASE_JSON")
  CHANGELOG_SOURCE="App Store"

  # Skip if already at the latest version
  if [ "$CURRENT_VERSION" = "$LATEST_VERSION" ]; then
    echo "$APP: up to date ($CURRENT_VERSION)"
    rm -f "$RELEASE_JSON"
    continue
  fi

  echo "$APP: $CURRENT_VERSION → $LATEST_VERSION"
  echo "  Downloading $DOWNLOAD_URL..."

  if [ -z "$CHANGELOG" ]; then
    GITHUB_CHANGELOG=$(mktemp)
    if appstore_fetch_github_release_notes "$APP" "$LATEST_VERSION" "$DOWNLOAD_URL" "$GITHUB_CHANGELOG"; then
      CHANGELOG="$(cat "$GITHUB_CHANGELOG")"
      CHANGELOG_SOURCE="GitHub release notes"
    else
      RELEASE_URL="$(appstore_github_release_url_from_download_url "$DOWNLOAD_URL" 2>/dev/null || true)"
      CHANGELOG_SOURCE="none found"
      CHANGELOG="No App Store changelog or GitHub release notes found."
      if [ -n "$RELEASE_URL" ]; then
        CHANGELOG="${CHANGELOG}

Release: ${RELEASE_URL}"
      fi
    fi
    rm -f "$GITHUB_CHANGELOG"
  fi

  TMPFILE=$(mktemp)
  if ! appstore_download "$DOWNLOAD_URL" "$TMPFILE"; then
    echo "FATAL: download failed for $APP: $DOWNLOAD_URL" >&2
    rm -f "$TMPFILE" "$RELEASE_JSON"
    FAILED=$((FAILED + 1))
    continue
  fi

  ENTRY_JSON=$(mktemp)
  if ! appstore_build_manifest_entry "$APP" "$RELEASE_JSON" "$TMPFILE" > "$ENTRY_JSON"; then
    echo "FATAL: signature verification failed for $APP" >&2
    rm -f "$TMPFILE" "$RELEASE_JSON" "$ENTRY_JSON"
    FAILED=$((FAILED + 1))
    continue
  fi
  rm -f "$TMPFILE"

  # Update the manifest copy
  jq --arg app "$APP" \
     --slurpfile entry "$ENTRY_JSON" \
     '.apps[$app] = $entry[0]' \
     "$MANIFEST_TMP" > "${MANIFEST_TMP}.new"
  mv "${MANIFEST_TMP}.new" "$MANIFEST_TMP"
  rm -f "$RELEASE_JSON" "$ENTRY_JSON"

  UPDATED=$((UPDATED + 1))

  # Write a section for every update so the review notes are never empty.
  {
    echo "### $APP $LATEST_VERSION"
    echo ""
    echo "_Changelog source: $CHANGELOG_SOURCE._"
    echo ""
    printf '%s\n' "$CHANGELOG"
    echo ""
  } >> "$CHANGELOG_FILE"
done

if [ "$FAILED" -gt 0 ]; then
  echo "FATAL: $FAILED app(s) failed to update or validate — manifest NOT updated" >&2
  exit 1
fi

if [ "$UPDATED" -gt 0 ]; then
  cp "$MANIFEST_TMP" "$MANIFEST"
  echo ""
  echo "Updated $UPDATED app(s) in $MANIFEST"

  if [ -s "$CHANGELOG_FILE" ]; then
    CHANGELOG_OUT="${MANIFEST%/*}/changelog.md"
    cp "$CHANGELOG_FILE" "$CHANGELOG_OUT"
    echo "Changelog written to $CHANGELOG_OUT"
  fi
else
  echo ""
  echo "All apps are up to date."
fi
rm -f "$CHANGELOG_FILE" "$CATALOG"
