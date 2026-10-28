#!/bin/sh
# Validate and install build-time custom CA certificates into Debian trust.

set -eu

INPUT_DIR="${1:-/tmp/build/ca-certificates}"
CA_INSTALL_DIR="${CA_INSTALL_DIR:-/usr/local/share/ca-certificates/nextcloud-platform}"
CA_BUNDLE_PATH="${CA_BUNDLE_PATH:-/etc/ssl/certs/ca-certificates.crt}"
UPDATE_CA_CERTIFICATES="${UPDATE_CA_CERTIFICATES:-update-ca-certificates}"
TMPDIR=$(mktemp -d)
BUNDLE_SPLIT_COUNT=0

trap 'rm -rf "$TMPDIR"' EXIT HUP INT TERM

fail() {
  echo "FATAL: $*" >&2
  exit 1
}

count_pem_certs() {
  awk '{ sub(/\r$/, "", $0) } $0 == "-----BEGIN CERTIFICATE-----"{n++} END{print n + 0}' "$1"
}

count_pem_cert_ends() {
  awk '{ sub(/\r$/, "", $0) } $0 == "-----END CERTIFICATE-----"{n++} END{print n + 0}' "$1"
}

count_pem_begins() {
  awk '{ sub(/\r$/, "", $0) } $0 ~ /^-----BEGIN / && $0 ~ /-----$/{n++} END{print n + 0}' "$1"
}

count_pem_ends() {
  awk '{ sub(/\r$/, "", $0) } $0 ~ /^-----END / && $0 ~ /-----$/{n++} END{print n + 0}' "$1"
}

pem_certificate_has_no_outer_content() {
  awk '
    BEGIN {
      state = "before"
      valid = 1
      seen_begin = 0
      seen_end = 0
    }
    {
      line = $0
      sub(/\r$/, "", line)

      if (state == "before") {
        if (line ~ /^[[:space:]]*$/) {
          next
        }
        if (line == "-----BEGIN CERTIFICATE-----") {
          state = "inside"
          seen_begin = 1
          next
        }
        valid = 0
        exit
      }

      if (state == "inside") {
        if (line == "-----END CERTIFICATE-----") {
          state = "after"
          seen_end = 1
        }
        next
      }

      if (state == "after") {
        if (line ~ /^[[:space:]]*$/) {
          next
        }
        valid = 0
        exit
      }
    }
    END {
      if (valid && seen_begin == 1 && seen_end == 1 && state == "after") {
        exit 0
      }
      exit 1
    }
  ' "$1"
}

cert_fingerprint() {
  openssl x509 -in "$1" -noout -fingerprint -sha256 \
    | sed 's/^sha256 Fingerprint=//' \
    | tr -d ':' \
    | tr '[:upper:]' '[:lower:]'
}

bundle_has_fingerprint() {
  bundle_path="$1"
  wanted_fingerprint="$2"
  BUNDLE_SPLIT_COUNT=$((BUNDLE_SPLIT_COUNT + 1))
  split_dir="$TMPDIR/bundle-$BUNDLE_SPLIT_COUNT"
  found=0

  [ -f "$bundle_path" ] || return 1
  mkdir -p "$split_dir"

  if ! awk -v dir="$split_dir" '
    /-----BEGIN CERTIFICATE-----/ {
      n++
      out = sprintf("%s/cert-%06d.pem", dir, n)
      in_cert = 1
    }
    in_cert {
      print > out
    }
    /-----END CERTIFICATE-----/ {
      close(out)
      in_cert = 0
    }
    END {
      if (in_cert) {
        exit 2
      }
    }
  ' "$bundle_path"; then
    rm -rf "$split_dir"
    return 1
  fi

  for bundle_cert in "$split_dir"/*.pem; do
    [ -e "$bundle_cert" ] || break
    bundle_fingerprint=$(cert_fingerprint "$bundle_cert") || {
      rm -rf "$split_dir"
      return 1
    }
    if [ "$bundle_fingerprint" = "$wanted_fingerprint" ]; then
      found=1
      break
    fi
  done

  rm -rf "$split_dir"
  [ "$found" -eq 1 ]
}

validate_certificate_file() {
  file="$1"
  begin_count=$(count_pem_certs "$file")
  end_count=$(count_pem_cert_ends "$file")
  pem_begin_count=$(count_pem_begins "$file")
  pem_end_count=$(count_pem_ends "$file")

  if [ "$begin_count" -ne 1 ] \
    || [ "$end_count" -ne 1 ] \
    || [ "$pem_begin_count" -ne 1 ] \
    || [ "$pem_end_count" -ne 1 ]; then
    fail "expected exactly one PEM certificate and no other PEM material in $file"
  fi

  if ! pem_certificate_has_no_outer_content "$file"; then
    fail "expected exactly one PEM certificate and no other content in $file"
  fi

  if ! openssl x509 -in "$file" -noout >/dev/null 2>&1; then
    fail "invalid PEM certificate: $file"
  fi
}

[ -d "$INPUT_DIR" ] || fail "CA certificate input directory not found: $INPUT_DIR"

mkdir -p "$CA_INSTALL_DIR"

input_list="$TMPDIR/input-files"
destination_list="$TMPDIR/destinations"
install_list="$TMPDIR/install-list"
cert_count=0

: > "$destination_list"
: > "$install_list"
find "$INPUT_DIR" -mindepth 1 -maxdepth 1 -print | sort > "$input_list"

while IFS= read -r file; do
  name=$(basename "$file")

  if [ "$name" = ".gitkeep" ]; then
    continue
  fi

  [ -f "$file" ] || fail "unsupported CA certificate input path: $file"

  case "$name" in
    *.crt|*.pem)
      stem=${name%.*}
      ;;
    *)
      fail "unsupported CA certificate extension: $file"
      ;;
  esac

  [ -n "$stem" ] || fail "invalid CA certificate filename: $file"

  destination="$CA_INSTALL_DIR/$stem.crt"
  if grep -Fxq "$destination" "$destination_list"; then
    fail "duplicate CA certificate destination: $destination"
  fi
  printf '%s\n' "$destination" >> "$destination_list"

  validate_certificate_file "$file"

  cert_count=$((cert_count + 1))
  normalized="$TMPDIR/cert-$cert_count.pem"
  if ! openssl x509 -in "$file" -out "$normalized" >/dev/null 2>&1; then
    fail "failed to normalize PEM certificate: $file"
  fi

  printf '%s|%s\n' "$normalized" "$destination" >> "$install_list"
done < "$input_list"

while IFS='|' read -r normalized destination; do
  [ -n "$normalized" ] || continue
  cp "$normalized" "$destination"
done < "$install_list"

export CA_INSTALL_DIR CA_BUNDLE_PATH
if ! $UPDATE_CA_CERTIFICATES; then
  fail "update-ca-certificates failed"
fi

while IFS='|' read -r normalized destination; do
  [ -n "$normalized" ] || continue
  installed_fingerprint=$(cert_fingerprint "$destination") \
    || fail "failed to fingerprint installed certificate: $destination"
  if ! bundle_has_fingerprint "$CA_BUNDLE_PATH" "$installed_fingerprint"; then
    fail "installed certificate missing from CA bundle: $destination"
  fi
done < "$install_list"

echo "Installed $cert_count custom CA certificate(s)."
