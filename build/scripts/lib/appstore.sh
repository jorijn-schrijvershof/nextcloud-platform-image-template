#!/usr/bin/env bash

APPSTORE_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APPSTORE_ROOT_CERT_DEFAULT="${APPSTORE_LIB_DIR}/../../codesigning/root.crt"
APPSTORE_USER_AGENT="${NEXTCLOUD_APPSTORE_USER_AGENT:-nextcloud-platform-image-updater/1.0}"

appstore_fail() {
  echo "FATAL: $*" >&2
  exit 1
}

appstore_root_cert() {
  printf '%s\n' "${NEXTCLOUD_APPSTORE_ROOT_CERT:-$APPSTORE_ROOT_CERT_DEFAULT}"
}

appstore_fetch_catalog() {
  local nc_version="$1" out="$2"
  if [ -n "${NEXTCLOUD_APPSTORE_CATALOG_FILE:-}" ]; then
    cp "$NEXTCLOUD_APPSTORE_CATALOG_FILE" "$out"
    return
  fi

  curl -fsSL -A "$APPSTORE_USER_AGENT" "https://apps.nextcloud.com/api/v1/platform/${nc_version}.0.0/apps.json" -o "$out"
}

appstore_select_release() {
  local catalog="$1" app="$2" version="${3:-}" out="$4"

  if [ -n "$version" ]; then
    jq --arg app "$app" --arg version "$version" '
      (.[] | select(.id == $app)) as $appdata
      | ($appdata.releases[] | select(.version == $version)) as $release
      | {
          appId: $appdata.id,
          version: $release.version,
          download: $release.download,
          certificate: ($appdata.certificate // null),
          signature: ($release.signature // null),
          signatureDigest: ($release.signatureDigest // null),
          changelog: ($release.translations.en.changelog // "")
        }
    ' "$catalog" > "$out"
  else
    jq --arg app "$app" '
      (.[] | select(.id == $app)) as $appdata
      | (
          [
            $appdata.releases[]
            | select(.isNightly == false)
            | select(.version | test("-") | not)
          ]
          | sort_by(.version | split(".") | map(tonumber))
          | last
        ) as $release
      | {
          appId: $appdata.id,
          version: $release.version,
          download: $release.download,
          certificate: ($appdata.certificate // null),
          signature: ($release.signature // null),
          signatureDigest: ($release.signatureDigest // null),
          changelog: ($release.translations.en.changelog // "")
        }
    ' "$catalog" > "$out"
  fi

  jq -e '.appId and .version and .download' "$out" >/dev/null
}

appstore_github_release_parts_from_download_url() {
  local url="$1" rest owner repo tag

  case "$url" in
    https://github.com/*/releases/download/*/*) ;;
    *) return 1 ;;
  esac

  rest="${url#https://github.com/}"
  owner="${rest%%/*}"
  rest="${rest#*/}"
  repo="${rest%%/*}"
  rest="${rest#*/}"
  rest="${rest#releases/download/}"
  tag="${rest%%/*}"

  case "$owner" in ""|*[!A-Za-z0-9._-]*) return 1 ;; esac
  case "$repo" in ""|*[!A-Za-z0-9._-]*) return 1 ;; esac
  case "$tag" in ""|*[!A-Za-z0-9._~%-]*) return 1 ;; esac

  printf '%s\t%s\t%s\n' "$owner" "$repo" "$tag"
}

appstore_github_release_url_from_download_url() {
  local parts owner repo tag
  parts="$(appstore_github_release_parts_from_download_url "$1")" || return 1
  local IFS
  IFS="$(printf '\t')"
  read -r owner repo tag <<< "$parts"
  printf 'https://github.com/%s/%s/releases/tag/%s\n' "$owner" "$repo" "$tag"
}

appstore_fetch_github_release_notes() {
  local app="$1" version="$2" download_url="$3" out="$4"
  local parts owner repo tag tmp api_url

  if [ -n "${NEXTCLOUD_APPSTORE_GITHUB_RELEASES_FILE:-}" ]; then
    jq -er --arg app "$app" --arg version "$version" '
      .[$app][$version] as $release
      | if ($release | type) == "object" then ($release.body // "")
        elif ($release | type) == "string" then $release
        else ""
        end
      | select((gsub("[[:space:]]"; "")) | length > 0)
    ' "$NEXTCLOUD_APPSTORE_GITHUB_RELEASES_FILE" > "$out"
    return $?
  fi

  parts="$(appstore_github_release_parts_from_download_url "$download_url")" || return 1
  local IFS
  IFS="$(printf '\t')"
  read -r owner repo tag <<< "$parts"

  tmp="$(mktemp)"
  api_url="https://api.github.com/repos/${owner}/${repo}/releases/tags/${tag}"
  if ! curl -fsSL -A "$APPSTORE_USER_AGENT" "$api_url" -o "$tmp"; then
    rm -f "$tmp"
    return 1
  fi

  if jq -er '
      (.body // "")
      | select((gsub("[[:space:]]"; "")) | length > 0)
    ' "$tmp" > "$out"; then
    rm -f "$tmp"
    return 0
  fi

  rm -f "$tmp"
  return 1
}

appstore_check_download_url() {
  local url="$1"
  case "$url" in
    https://*) return 0 ;;
    file://*)
      [ "${NEXTCLOUD_APPSTORE_ALLOW_FILE_URLS:-}" = "1" ] && return 0
      ;;
  esac
  appstore_fail "unsupported app download URL: $url"
}

appstore_download() {
  local url="$1" out="$2"
  appstore_check_download_url "$url"
  curl -fsSL -A "$APPSTORE_USER_AGENT" "$url" -o "$out"
}

appstore_php_bin() {
  if [ -n "${NEXTCLOUD_APPSTORE_PHP_BIN:-}" ]; then
    printf '%s\n' "$NEXTCLOUD_APPSTORE_PHP_BIN"
    return
  fi

  for candidate in php php85 php84 php83 php82; do
    if command -v "$candidate" >/dev/null 2>&1; then
      printf '%s\n' "$candidate"
      return
    fi
  done

  appstore_fail "php CLI not found"
}

appstore_archive_signature_metadata() {
  local app="$1" archive="$2" certificate="$3" digest="$4" signature="$5"
  local root_cert tmp cert_file sig_file pubkey_file cn fingerprint openssl_digest

  root_cert="$(appstore_root_cert)"
  test -f "$root_cert" || appstore_fail "Nextcloud code-signing root not found: $root_cert"

  case "$digest" in
    sha256|sha384|sha512) openssl_digest="-$digest" ;;
    *) appstore_fail "$app uses unsupported archive signature digest: $digest" ;;
  esac

  tmp="$(mktemp -d)"
  cert_file="$tmp/app.crt"
  sig_file="$tmp/signature.bin"
  pubkey_file="$tmp/pubkey.pem"

  printf '%s\n' "$certificate" > "$cert_file"
  printf '%s\n' "$signature" | base64 -d > "$sig_file"

  if ! openssl verify -no_check_time -CAfile "$root_cert" "$cert_file" >/dev/null 2>&1 &&
     ! openssl verify -CAfile "$root_cert" "$cert_file" >/dev/null 2>&1; then
    rm -rf "$tmp"
    appstore_fail "$app certificate verification failed"
  fi

  cn="$(openssl x509 -in "$cert_file" -noout -subject -nameopt RFC2253 | sed -n 's/^subject=CN=\([^,]*\).*$/\1/p')"
  if [ "$cn" != "$app" ]; then
    rm -rf "$tmp"
    appstore_fail "$app certificate CN mismatch: expected $app, got ${cn:-empty}"
  fi

  openssl x509 -in "$cert_file" -pubkey -noout > "$pubkey_file"
  if ! openssl dgst "$openssl_digest" -verify "$pubkey_file" -signature "$sig_file" "$archive" >/dev/null 2>&1; then
    rm -rf "$tmp"
    appstore_fail "$app archive signature verification failed"
  fi

  fingerprint="$(openssl x509 -in "$cert_file" -noout -fingerprint -sha256 | cut -d= -f2 | tr -d ':' | tr 'A-F' 'a-f')"
  rm -rf "$tmp"

  jq -n \
    --arg type "nextcloud-appstore-archive" \
    --arg digest "$digest" \
    --arg value "$signature" \
    --arg cert "$certificate" \
    --arg fingerprint "$fingerprint" \
    --arg cn "$cn" \
    '{
      type: $type,
      digest: $digest,
      value: $value,
      certificate: $cert,
      certificateFingerprintSha256: $fingerprint,
      subjectCommonName: $cn
    }'
}

appstore_archive_has_embedded_signature() {
  local app="$1" archive="$2"
  tar -tzf "$archive" | grep -qx "$app/appinfo/signature.json"
}

appstore_assert_safe_archive_members() {
  local app="$1" archive="$2"
  local bad_member

  bad_member="$(tar -tzf "$archive" | awk -v app="$app" '
    $0 == "" { next }
    $0 ~ /^\// { print; exit 1 }
    $0 ~ /(^|\/)\.\.(\/|$)/ { print; exit 1 }
    index($0, app "/") != 1 { print; exit 1 }
  ')"
  if [ -n "$bad_member" ]; then
    appstore_fail "$app archive contains unsafe member: $bad_member"
  fi
}

appstore_php_json_hashes() {
  local app_dir="$1"
  "$(appstore_php_bin)" -r '
    $base = $argv[1];
    $hashes = [];
    $iterator = new RecursiveIteratorIterator(
      new RecursiveDirectoryIterator($base, FilesystemIterator::SKIP_DOTS)
    );
    foreach ($iterator as $file) {
      if (!$file->isFile()) {
        continue;
      }
      $path = $file->getPathname();
      $relative = substr($path, strlen($base) + 1);
      $relative = str_replace(DIRECTORY_SEPARATOR, "/", $relative);
      if ($relative === "appinfo/signature.json") {
        continue;
      }
      $hashes[$relative] = hash_file("sha512", $path);
    }
    ksort($hashes);
    echo json_encode($hashes);
  ' "$app_dir"
}

appstore_php_signature_payload() {
  local signature_json="$1"
  "$(appstore_php_bin)" -r '
    $signature = json_decode(file_get_contents($argv[1]), true);
    if (!is_array($signature) || !isset($signature["hashes"]) || !is_array($signature["hashes"])) {
      exit(2);
    }
    ksort($signature["hashes"]);
    echo json_encode($signature["hashes"]);
  ' "$signature_json"
}

appstore_embedded_signature_metadata() {
  local app="$1" archive="$2"
  local root_cert tmp app_dir sig_json cert_file sig_file pubkey_file payload_file hashes_file
  local certificate signature cn fingerprint bad_file

  root_cert="$(appstore_root_cert)"
  test -f "$root_cert" || appstore_fail "Nextcloud code-signing root not found: $root_cert"

  appstore_assert_safe_archive_members "$app" "$archive"

  tmp="$(mktemp -d)"
  if ! tar -xzf "$archive" -C "$tmp"; then
    rm -rf "$tmp"
    appstore_fail "$app archive extraction failed"
  fi

  app_dir="$tmp/$app"
  sig_json="$app_dir/appinfo/signature.json"
  cert_file="$tmp/app.crt"
  sig_file="$tmp/signature.bin"
  pubkey_file="$tmp/pubkey.pem"
  payload_file="$tmp/signature-payload.json"
  hashes_file="$tmp/current-hashes.json"

  test -d "$app_dir" || {
    rm -rf "$tmp"
    appstore_fail "$app archive does not contain top-level $app directory"
  }
  test -f "$sig_json" || {
    rm -rf "$tmp"
    appstore_fail "$app archive does not contain appinfo/signature.json"
  }

  bad_file="$(find "$app_dir" ! -type f ! -type d -print -quit)"
  if [ -n "$bad_file" ]; then
    rm -rf "$tmp"
    appstore_fail "$app archive contains unsupported file type: ${bad_file#$tmp/}"
  fi

  certificate="$(jq -r '.certificate // empty' "$sig_json")"
  signature="$(jq -r '.signature // empty' "$sig_json")"
  if [ -z "$certificate" ] || [ -z "$signature" ]; then
    rm -rf "$tmp"
    appstore_fail "$app app signature is missing certificate or signature"
  fi

  printf '%s\n' "$certificate" > "$cert_file"
  printf '%s\n' "$signature" | base64 -d > "$sig_file"

  if ! openssl verify -no_check_time -CAfile "$root_cert" "$cert_file" >/dev/null 2>&1 &&
     ! openssl verify -CAfile "$root_cert" "$cert_file" >/dev/null 2>&1; then
    rm -rf "$tmp"
    appstore_fail "$app certificate verification failed"
  fi

  cn="$(openssl x509 -in "$cert_file" -noout -subject -nameopt RFC2253 | sed -n 's/^subject=CN=\([^,]*\).*$/\1/p')"
  if [ "$cn" != "$app" ]; then
    rm -rf "$tmp"
    appstore_fail "$app certificate CN mismatch: expected $app, got ${cn:-empty}"
  fi

  openssl x509 -in "$cert_file" -pubkey -noout > "$pubkey_file"
  appstore_php_json_hashes "$app_dir" > "$hashes_file"
  if ! jq -e --slurpfile current "$hashes_file" '.hashes == $current[0]' "$sig_json" >/dev/null; then
    rm -rf "$tmp"
    appstore_fail "$app embedded signature hashes do not match archive contents"
  fi

  appstore_php_signature_payload "$sig_json" > "$payload_file"
  if ! openssl dgst -sha1 \
      -verify "$pubkey_file" \
      -signature "$sig_file" \
      -sigopt rsa_padding_mode:pss \
      -sigopt rsa_pss_saltlen:0 \
      -sigopt rsa_mgf1_md:sha512 \
      "$payload_file" >/dev/null 2>&1; then
    rm -rf "$tmp"
    appstore_fail "$app signature verification failed"
  fi

  fingerprint="$(openssl x509 -in "$cert_file" -noout -fingerprint -sha256 | cut -d= -f2 | tr -d ':' | tr 'A-F' 'a-f')"
  rm -rf "$tmp"

  jq -n \
    --arg type "nextcloud-app-code" \
    --arg hashAlgorithm "sha512" \
    --arg signatureHashAlgorithm "sha1" \
    --arg fingerprint "$fingerprint" \
    --arg cn "$cn" \
    '{
      type: $type,
      hashAlgorithm: $hashAlgorithm,
      signatureHashAlgorithm: $signatureHashAlgorithm,
      certificateFingerprintSha256: $fingerprint,
      subjectCommonName: $cn
    }'
}

appstore_build_manifest_entry() {
  local app="$1" release_json="$2" archive="$3"
  local version url sha cert digest signature signature_meta

  version="$(jq -r '.version' "$release_json")"
  url="$(jq -r '.download' "$release_json")"
  sha="$(sha256sum "$archive" | cut -d' ' -f1)"
  if appstore_archive_has_embedded_signature "$app" "$archive"; then
    signature_meta="$(appstore_embedded_signature_metadata "$app" "$archive")"
  else
    cert="$(jq -r '.certificate // empty' "$release_json")"
    digest="$(jq -r '.signatureDigest // empty' "$release_json")"
    signature="$(jq -r '.signature // empty' "$release_json")"
    if [ -z "$cert" ] || [ -z "$digest" ] || [ -z "$signature" ]; then
      appstore_fail "$app archive has no embedded signature and App Store archive signature metadata is unavailable"
    fi
    signature_meta="$(appstore_archive_signature_metadata "$app" "$archive" "$cert" "$digest" "$signature")"
  fi

  jq -n \
    --arg version "$version" \
    --arg url "$url" \
    --arg sha "$sha" \
    --argjson signature "$signature_meta" \
    '{ version: $version, url: $url, sha256: $sha, signature: $signature }'
}

appstore_manifest_entry_is_complete() {
  local manifest="$1" app="$2"
  jq -e --arg app "$app" '
    .apps[$app].version != null and .apps[$app].version != "" and
    .apps[$app].url != null and .apps[$app].url != "" and
    .apps[$app].sha256 != null and .apps[$app].sha256 != "" and
    (
      (
        .apps[$app].signature.type == "nextcloud-app-code" and
        .apps[$app].signature.hashAlgorithm == "sha512" and
        .apps[$app].signature.signatureHashAlgorithm == "sha1"
      ) or (
        .apps[$app].signature.type == "nextcloud-appstore-archive" and
        .apps[$app].signature.digest != null and .apps[$app].signature.digest != "" and
        .apps[$app].signature.value != null and .apps[$app].signature.value != "" and
        .apps[$app].signature.certificate != null and .apps[$app].signature.certificate != ""
      )
    ) and
    .apps[$app].signature.subjectCommonName != null and .apps[$app].signature.subjectCommonName != "" and
    .apps[$app].signature.certificateFingerprintSha256 != null and .apps[$app].signature.certificateFingerprintSha256 != ""
  ' "$manifest" >/dev/null
}
