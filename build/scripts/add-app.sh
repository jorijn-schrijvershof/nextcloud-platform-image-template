#!/usr/bin/env bash
# Add a Nextcloud app to apps.json after verifying its App Store signature.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/appstore.sh
source "$SCRIPT_DIR/lib/appstore.sh"

usage() {
  echo "usage: $(basename "$0") <app-id> [version] [path/to/apps.json]" >&2
  exit 2
}

[ $# -ge 1 ] && [ $# -le 3 ] || usage

APP="$1"
VERSION="${2:-}"
MANIFEST="${3:-${SCRIPT_DIR}/../apps.json}"

test -f "$MANIFEST" || appstore_fail "manifest not found: $MANIFEST"

NC_VERSION="$(jq -r '.nextcloud_version' "$MANIFEST")"
[ -n "$NC_VERSION" ] && [ "$NC_VERSION" != "null" ] \
  || appstore_fail "nextcloud_version not set in manifest"

if jq -e --arg app "$APP" '.apps[$app] != null' "$MANIFEST" >/dev/null; then
  if appstore_manifest_entry_is_complete "$MANIFEST" "$APP"; then
    appstore_fail "$APP already exists in $MANIFEST"
  fi
fi

WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

CATALOG="$WORKDIR/catalog.json"
RELEASE="$WORKDIR/release.json"
ARCHIVE="$WORKDIR/app.tar.gz"
ENTRY="$WORKDIR/entry.json"

echo "Fetching app catalog for Nextcloud ${NC_VERSION}..."
appstore_fetch_catalog "$NC_VERSION" "$CATALOG"
if ! appstore_select_release "$CATALOG" "$APP" "$VERSION" "$RELEASE"; then
  appstore_fail "$APP has no matching signed App Store release"
fi

DOWNLOAD_URL="$(jq -r '.download' "$RELEASE")"
RESOLVED_VERSION="$(jq -r '.version' "$RELEASE")"
echo "$APP: adding version $RESOLVED_VERSION"
echo "  Downloading $DOWNLOAD_URL..."
appstore_download "$DOWNLOAD_URL" "$ARCHIVE"
appstore_build_manifest_entry "$APP" "$RELEASE" "$ARCHIVE" > "$ENTRY"

jq --arg app "$APP" --slurpfile entry "$ENTRY" \
  '.apps[$app] = $entry[0]' \
  "$MANIFEST" > "$MANIFEST.new"
mv "$MANIFEST.new" "$MANIFEST"

echo "$APP: added (sha256 and signature verified)"
