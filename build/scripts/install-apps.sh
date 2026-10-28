#!/usr/bin/env bash
# Downloads and installs signed Nextcloud apps declared in apps.json.
# Runs inside docker build — expects curl, jq, sha256sum, tar, openssl.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/appstore.sh
source "$SCRIPT_DIR/lib/appstore.sh"

MANIFEST="${1:-${SCRIPT_DIR}/../apps.json}"
DEST="${NEXTCLOUD_APP_DEST:-/usr/src/nextcloud/custom_apps}"
APP_CHOWN="${NEXTCLOUD_APP_CHOWN-www-data:www-data}"

if [ ! -f "$MANIFEST" ]; then
  echo "FATAL: manifest not found: $MANIFEST" >&2
  exit 1
fi

APPS=$(jq -r '.apps | keys[]' "$MANIFEST")
TOTAL=$(echo "$APPS" | wc -l | tr -d ' ')
COUNT=0

for APP in $APPS; do
  COUNT=$((COUNT + 1))
  URL=$(jq -r --arg app "$APP" '.apps[$app].url' "$MANIFEST")
  EXPECTED_SHA=$(jq -r --arg app "$APP" '.apps[$app].sha256' "$MANIFEST")

  if ! appstore_manifest_entry_is_complete "$MANIFEST" "$APP"; then
    echo "FATAL: $APP has incomplete url, sha256, or signature metadata in manifest" >&2
    exit 1
  fi

  echo "[$COUNT/$TOTAL] $APP: downloading..."
  TMPFILE=$(mktemp)
  trap "rm -f '$TMPFILE'" EXIT

  if ! appstore_download "$URL" "$TMPFILE"; then
    echo "FATAL: download failed for $APP: $URL" >&2
    exit 1
  fi

  ACTUAL_SHA=$(sha256sum "$TMPFILE" | cut -d' ' -f1)
  if [ "$ACTUAL_SHA" != "$EXPECTED_SHA" ]; then
    echo "FATAL: sha256 mismatch for $APP" >&2
    echo "  expected: $EXPECTED_SHA" >&2
    echo "  actual:   $ACTUAL_SHA" >&2
    exit 1
  fi

  SIGNATURE_TYPE=$(jq -r --arg app "$APP" '.apps[$app].signature.type' "$MANIFEST")
  case "$SIGNATURE_TYPE" in
    nextcloud-app-code)
      if ! appstore_embedded_signature_metadata "$APP" "$TMPFILE" >/dev/null; then
        echo "FATAL: signature verification failed for $APP" >&2
        exit 1
      fi
      ;;
    nextcloud-appstore-archive)
      CERTIFICATE=$(jq -r --arg app "$APP" '.apps[$app].signature.certificate' "$MANIFEST")
      SIGNATURE_DIGEST=$(jq -r --arg app "$APP" '.apps[$app].signature.digest' "$MANIFEST")
      SIGNATURE_VALUE=$(jq -r --arg app "$APP" '.apps[$app].signature.value' "$MANIFEST")
      if ! appstore_archive_signature_metadata "$APP" "$TMPFILE" "$CERTIFICATE" "$SIGNATURE_DIGEST" "$SIGNATURE_VALUE" >/dev/null; then
        echo "FATAL: signature verification failed for $APP" >&2
        exit 1
      fi
      ;;
    *)
      echo "FATAL: unsupported signature type for $APP: $SIGNATURE_TYPE" >&2
      exit 1
      ;;
  esac

  tar -xzf "$TMPFILE" -C "$DEST"
  rm -f "$TMPFILE"
  if [ -n "$APP_CHOWN" ]; then
    chown -R "$APP_CHOWN" "$DEST/$APP"
  fi
  echo "[$COUNT/$TOTAL] $APP: installed (sha256 and signature verified)"
done

echo "All $TOTAL apps installed successfully."
