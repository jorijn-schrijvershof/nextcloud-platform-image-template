#!/usr/bin/env bash
# Fixture tests for the signed Nextcloud app manifest workflow.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
TMPDIR="$(mktemp -d)"
trap 'rm -rf "$TMPDIR"' EXIT

pass() {
  echo "ok - $*"
}

fail() {
  echo "not ok - $*" >&2
  exit 1
}

assert_jq() {
  local file="$1" filter="$2" expected="$3" actual
  actual="$(jq -r "$filter" "$file")"
  if [ "$actual" != "$expected" ]; then
    fail "expected $filter to be '$expected', got '$actual'"
  fi
}

php_bin() {
  for candidate in php php85 php84 php83 php82; do
    if command -v "$candidate" >/dev/null 2>&1; then
      printf '%s\n' "$candidate"
      return
    fi
  done
  fail "php CLI not found"
}

make_test_catalog() {
  local app="demoapp"
  local root_key="$TMPDIR/root.key"
  local root_crt="$TMPDIR/root.crt"
  local app_key="$TMPDIR/app.key"
  local app_csr="$TMPDIR/app.csr"
  local app_crt="$TMPDIR/app.crt"
  local archive_app="archiveapp"
  local archive_key="$TMPDIR/archive.key"
  local archive_csr="$TMPDIR/archive.csr"
  local archive_crt="$TMPDIR/archive.crt"

  openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "$root_key" \
    -out "$root_crt" \
    -days 2 \
    -subj "/CN=Test Nextcloud Root" >/dev/null 2>&1

  openssl req -newkey rsa:2048 -nodes \
    -keyout "$app_key" \
    -out "$app_csr" \
    -subj "/CN=${app}" >/dev/null 2>&1

  openssl x509 -req \
    -in "$app_csr" \
    -CA "$root_crt" \
    -CAkey "$root_key" \
    -CAcreateserial \
    -days 2 \
    -sha256 \
    -out "$app_crt" >/dev/null 2>&1

  openssl req -newkey rsa:2048 -nodes \
    -keyout "$archive_key" \
    -out "$archive_csr" \
    -subj "/CN=${archive_app}" >/dev/null 2>&1

  openssl x509 -req \
    -in "$archive_csr" \
    -CA "$root_crt" \
    -CAkey "$root_key" \
    -CAcreateserial \
    -days 2 \
    -sha256 \
    -out "$archive_crt" >/dev/null 2>&1

  for version in 1.0.0 1.2.3; do
    local payload="$TMPDIR/payload-$version"
    local archive="$TMPDIR/${app}-${version}.tar.gz"
    local sig="$TMPDIR/${app}-${version}.sig"
    local sig_b64="$TMPDIR/${app}-${version}.sig.b64"
    local hashes_json="$TMPDIR/${app}-${version}.hashes.json"
    local signing_payload="$TMPDIR/${app}-${version}.payload.json"
    local info_hash

    mkdir -p "$payload/$app/appinfo"
    printf '<info><id>%s</id><version>%s</version></info>\n' "$app" "$version" > "$payload/$app/appinfo/info.xml"
    info_hash="$(sha512sum "$payload/$app/appinfo/info.xml" | cut -d' ' -f1)"
    "$(php_bin)" -r '
      $hashes = ["appinfo/info.xml" => $argv[1]];
      ksort($hashes);
      echo json_encode($hashes);
    ' "$info_hash" > "$signing_payload"
    jq -n --arg hash "$info_hash" '{ "appinfo/info.xml": $hash }' > "$hashes_json"
    openssl dgst -sha1 \
      -sign "$app_key" \
      -sigopt rsa_padding_mode:pss \
      -sigopt rsa_pss_saltlen:0 \
      -sigopt rsa_mgf1_md:sha512 \
      -out "$sig" \
      "$signing_payload"
    base64 < "$sig" | tr -d '\n' > "$sig_b64"
    jq -n \
      --slurpfile hashes "$hashes_json" \
      --arg signature "$(cat "$sig_b64")" \
      --arg certificate "$(cat "$app_crt")" \
      '{ hashes: $hashes[0], signature: $signature, certificate: $certificate }' \
      > "$payload/$app/appinfo/signature.json"
    tar -C "$payload" -czf "$archive" "$app"
  done

  local archive_payload="$TMPDIR/archive-payload"
  local archive_tar="$TMPDIR/${archive_app}-1.0.0.tar.gz"
  local archive_sig="$TMPDIR/${archive_app}-1.0.0.sig"
  local archive_sig_b64="$TMPDIR/${archive_app}-1.0.0.sig.b64"
  mkdir -p "$archive_payload/$archive_app/appinfo"
  printf '<info><id>%s</id><version>1.0.0</version></info>\n' "$archive_app" > "$archive_payload/$archive_app/appinfo/info.xml"
  tar -C "$archive_payload" -czf "$archive_tar" "$archive_app"
  openssl dgst -sha512 -sign "$archive_key" -out "$archive_sig" "$archive_tar"
  base64 < "$archive_sig" | tr -d '\n' > "$archive_sig_b64"

  local url_100 url_123 archive_url
  url_100="file://$TMPDIR/${app}-1.0.0.tar.gz"
  url_123="file://$TMPDIR/${app}-1.2.3.tar.gz"
  archive_url="file://$archive_tar"

  jq -n \
    --arg app "$app" \
    --arg archiveApp "$archive_app" \
    --arg url100 "$url_100" \
    --arg url123 "$url_123" \
    --arg archiveUrl "$archive_url" \
    --arg archiveCert "$(cat "$archive_crt")" \
    --arg archiveSig "$(cat "$archive_sig_b64")" \
    '[{
      id: $app,
      releases: [
        {
          version: "1.0.0",
          download: $url100,
          isNightly: false,
          translations: { en: { changelog: "old release" } }
        },
        {
          version: "1.2.3",
          download: $url123,
          isNightly: false,
          translations: { en: { changelog: "new release" } }
        }
      ]
    }, {
      id: $archiveApp,
      certificate: $archiveCert,
      releases: [
        {
          version: "1.0.0",
          download: $archiveUrl,
          signature: $archiveSig,
          signatureDigest: "sha512",
          isNightly: false,
          translations: { en: { changelog: "archive signature release" } }
        }
      ]
    }]' > "$TMPDIR/catalog.json"

  printf '%s\n' "$root_crt" > "$TMPDIR/root-path"
}

run_with_fixtures() {
  NEXTCLOUD_APPSTORE_CATALOG_FILE="$TMPDIR/catalog.json" \
  NEXTCLOUD_APPSTORE_ROOT_CERT="$(cat "$TMPDIR/root-path")" \
  NEXTCLOUD_APPSTORE_ALLOW_FILE_URLS=1 \
    "$@"
}

test_add_app_populates_signed_manifest() {
  local manifest="$TMPDIR/add-apps.json"
  printf '{ "nextcloud_version": "32", "apps": {} }\n' > "$manifest"

  run_with_fixtures "$REPO_ROOT/build/scripts/add-app.sh" demoapp 1.0.0 "$manifest" >/dev/null

  assert_jq "$manifest" '.apps.demoapp.version' "1.0.0"
  assert_jq "$manifest" '.apps.demoapp.signature.type' "nextcloud-app-code"
  assert_jq "$manifest" '.apps.demoapp.signature.hashAlgorithm' "sha512"
  assert_jq "$manifest" '.apps.demoapp.signature.signatureHashAlgorithm' "sha1"
  assert_jq "$manifest" '.apps.demoapp.signature.subjectCommonName' "demoapp"
  [ "$(jq -r '.apps.demoapp.signature.certificateFingerprintSha256 | length' "$manifest")" -eq 64 ] \
    || fail "manifest does not contain app certificate fingerprint"

  pass "add-app writes version, sha256, and signing metadata"
}

test_update_apps_refuses_incomplete_new_app_stub() {
  local manifest="$TMPDIR/incomplete-apps.json"
  printf '{ "nextcloud_version": "32", "apps": { "demoapp": { "version": "", "url": "", "sha256": "" } } }\n' > "$manifest"

  if run_with_fixtures "$REPO_ROOT/build/scripts/update-apps.sh" "$manifest" >"$TMPDIR/update.out" 2>"$TMPDIR/update.err"; then
    fail "update-apps accepted an incomplete app stub"
  fi

  grep -q 'run build/scripts/add-app.sh' "$TMPDIR/update.err" \
    || fail "update-apps did not point operators at add-app.sh"

  pass "update-apps rejects incomplete app stubs"
}

test_update_apps_updates_existing_signed_app() {
  local manifest="$TMPDIR/update-apps.json"
  printf '{ "nextcloud_version": "32", "apps": {} }\n' > "$manifest"

  run_with_fixtures "$REPO_ROOT/build/scripts/add-app.sh" demoapp 1.0.0 "$manifest" >/dev/null
  run_with_fixtures "$REPO_ROOT/build/scripts/update-apps.sh" "$manifest" >/dev/null

  assert_jq "$manifest" '.apps.demoapp.version' "1.2.3"
  assert_jq "$manifest" '.apps.demoapp.signature.type' "nextcloud-app-code"
  assert_jq "$manifest" '.apps.demoapp.signature.subjectCommonName' "demoapp"

  pass "update-apps updates existing signed apps only after signature verification"
}

test_update_apps_uses_github_notes_when_appstore_changelog_is_empty() {
  local work="$TMPDIR/github-fallback"
  local manifest="$work/apps.json"
  local catalog="$work/catalog.json"
  local github_releases="$work/github-releases.json"
  mkdir -p "$work"
  printf '{ "nextcloud_version": "32", "apps": {} }\n' > "$manifest"

  run_with_fixtures "$REPO_ROOT/build/scripts/add-app.sh" demoapp 1.0.0 "$manifest" >/dev/null
  jq '
    (.[] | select(.id == "demoapp").releases[]
      | select(.version == "1.2.3").translations.en.changelog) = ""
  ' "$TMPDIR/catalog.json" > "$catalog"
  jq -n '{ demoapp: { "1.2.3": { body: "github fallback notes" } } }' > "$github_releases"

  NEXTCLOUD_APPSTORE_CATALOG_FILE="$catalog" \
  NEXTCLOUD_APPSTORE_ROOT_CERT="$(cat "$TMPDIR/root-path")" \
  NEXTCLOUD_APPSTORE_ALLOW_FILE_URLS=1 \
  NEXTCLOUD_APPSTORE_GITHUB_RELEASES_FILE="$github_releases" \
    "$REPO_ROOT/build/scripts/update-apps.sh" "$manifest" >/dev/null

  grep -q 'github fallback notes' "$work/changelog.md" \
    || fail "update-apps did not use GitHub release notes when App Store changelog was empty"
  grep -q 'Changelog source: GitHub release notes' "$work/changelog.md" \
    || fail "update-apps did not label GitHub release notes fallback"

  pass "update-apps falls back to GitHub notes for empty App Store changelogs"
}

test_update_apps_writes_explicit_fallback_when_changelog_is_missing() {
  local work="$TMPDIR/no-changelog"
  local manifest="$work/apps.json"
  local catalog="$work/catalog.json"
  mkdir -p "$work"
  printf '{ "nextcloud_version": "32", "apps": {} }\n' > "$manifest"

  run_with_fixtures "$REPO_ROOT/build/scripts/add-app.sh" demoapp 1.0.0 "$manifest" >/dev/null
  jq '
    (.[] | select(.id == "demoapp").releases[]
      | select(.version == "1.2.3").translations.en.changelog) = ""
  ' "$TMPDIR/catalog.json" > "$catalog"

  NEXTCLOUD_APPSTORE_CATALOG_FILE="$catalog" \
  NEXTCLOUD_APPSTORE_ROOT_CERT="$(cat "$TMPDIR/root-path")" \
  NEXTCLOUD_APPSTORE_ALLOW_FILE_URLS=1 \
    "$REPO_ROOT/build/scripts/update-apps.sh" "$manifest" >/dev/null

  grep -q 'No App Store changelog or GitHub release notes found.' "$work/changelog.md" \
    || fail "update-apps did not write an explicit missing-changelog fallback"

  pass "update-apps writes an explicit fallback when changelog sources are missing"
}

test_github_release_url_is_derived_from_release_download_url() {
  local actual
  # shellcheck source=lib/appstore.sh
  source "$REPO_ROOT/build/scripts/lib/appstore.sh"

  actual="$(appstore_github_release_url_from_download_url \
    "https://github.com/nextcloud-releases/groupfolders/releases/download/v20.1.14/groupfolders-v20.1.14.tar.gz")"

  [ "$actual" = "https://github.com/nextcloud-releases/groupfolders/releases/tag/v20.1.14" ] \
    || fail "GitHub release URL was not derived from release download URL"

  pass "appstore helper derives GitHub release URLs from release download URLs"
}

test_install_apps_rejects_sha_matching_but_unsigned_bytes() {
  local manifest="$TMPDIR/install-apps.json"
  local tampered="$TMPDIR/demoapp-tampered.tar.gz"
  local tampered_payload="$TMPDIR/tampered-payload"
  local dest="$TMPDIR/custom_apps"
  printf '{ "nextcloud_version": "32", "apps": {} }\n' > "$manifest"

  run_with_fixtures "$REPO_ROOT/build/scripts/add-app.sh" demoapp 1.0.0 "$manifest" >/dev/null

  mkdir -p "$tampered_payload/demoapp/appinfo"
  printf '<info><id>demoapp</id><version>tampered</version></info>\n' > "$tampered_payload/demoapp/appinfo/info.xml"
  tar -C "$tampered_payload" -czf "$tampered" demoapp

  local tampered_sha
  tampered_sha="$(sha256sum "$tampered" | cut -d' ' -f1)"
  jq --arg url "file://$tampered" --arg sha "$tampered_sha" \
    '.apps.demoapp.url = $url | .apps.demoapp.sha256 = $sha' \
    "$manifest" > "$manifest.new"
  mv "$manifest.new" "$manifest"

  mkdir -p "$dest"
  if NEXTCLOUD_APPSTORE_ROOT_CERT="$(cat "$TMPDIR/root-path")" \
     NEXTCLOUD_APPSTORE_ALLOW_FILE_URLS=1 \
     NEXTCLOUD_APP_DEST="$dest" \
       "$REPO_ROOT/build/scripts/install-apps.sh" "$manifest" >"$TMPDIR/install.out" 2>"$TMPDIR/install.err"; then
    fail "install-apps accepted bytes with a matching sha256 but invalid signature"
  fi

  grep -Eq 'signature verification failed|appinfo/signature.json|embedded signature' "$TMPDIR/install.err" \
    || fail "install-apps did not fail on signature verification"

  pass "install-apps rejects sha-matching bytes with invalid signature"
}

test_install_apps_installs_signed_archive() {
  local manifest="$TMPDIR/install-valid-apps.json"
  local dest="$TMPDIR/valid_custom_apps"
  printf '{ "nextcloud_version": "32", "apps": {} }\n' > "$manifest"

  run_with_fixtures "$REPO_ROOT/build/scripts/add-app.sh" demoapp 1.0.0 "$manifest" >/dev/null

  mkdir -p "$dest"
  NEXTCLOUD_APPSTORE_ROOT_CERT="$(cat "$TMPDIR/root-path")" \
  NEXTCLOUD_APPSTORE_ALLOW_FILE_URLS=1 \
  NEXTCLOUD_APP_DEST="$dest" \
  NEXTCLOUD_APP_CHOWN="" \
    "$REPO_ROOT/build/scripts/install-apps.sh" "$manifest" >/dev/null

  [ -f "$dest/demoapp/appinfo/info.xml" ] \
    || fail "install-apps did not extract the signed app"

  pass "install-apps installs signed archives after sha256 and signature verification"
}

test_add_and_install_archive_signed_app() {
  local manifest="$TMPDIR/archive-signed-apps.json"
  local dest="$TMPDIR/archive_custom_apps"
  printf '{ "nextcloud_version": "32", "apps": {} }\n' > "$manifest"

  run_with_fixtures "$REPO_ROOT/build/scripts/add-app.sh" archiveapp 1.0.0 "$manifest" >/dev/null

  assert_jq "$manifest" '.apps.archiveapp.signature.type' "nextcloud-appstore-archive"
  assert_jq "$manifest" '.apps.archiveapp.signature.digest' "sha512"
  assert_jq "$manifest" '.apps.archiveapp.signature.subjectCommonName' "archiveapp"

  mkdir -p "$dest"
  NEXTCLOUD_APPSTORE_ROOT_CERT="$(cat "$TMPDIR/root-path")" \
  NEXTCLOUD_APPSTORE_ALLOW_FILE_URLS=1 \
  NEXTCLOUD_APP_DEST="$dest" \
  NEXTCLOUD_APP_CHOWN="" \
    "$REPO_ROOT/build/scripts/install-apps.sh" "$manifest" >/dev/null

  [ -f "$dest/archiveapp/appinfo/info.xml" ] \
    || fail "install-apps did not extract the archive-signed app"

  pass "add-app and install-apps support App Store archive-signed apps"
}

make_test_catalog
test_add_app_populates_signed_manifest
test_update_apps_refuses_incomplete_new_app_stub
test_update_apps_updates_existing_signed_app
test_update_apps_uses_github_notes_when_appstore_changelog_is_empty
test_update_apps_writes_explicit_fallback_when_changelog_is_missing
test_github_release_url_is_derived_from_release_download_url
test_install_apps_rejects_sha_matching_but_unsigned_bytes
test_install_apps_installs_signed_archive
test_add_and_install_archive_signed_app
