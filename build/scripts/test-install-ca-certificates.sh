#!/bin/sh
# Tests for build/scripts/install-ca-certificates.sh.

set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH= cd -- "$SCRIPT_DIR/../.." && pwd)
INSTALLER="$REPO_ROOT/build/scripts/install-ca-certificates.sh"
TMPDIR=$(mktemp -d)

trap 'rm -rf "$TMPDIR"' EXIT

pass() {
  echo "ok - $*"
}

fail() {
  echo "not ok - $*" >&2
  exit 1
}

count_pem_certs() {
  awk '/-----BEGIN CERTIFICATE-----/{n++} END{print n + 0}' "$1"
}

cert_fingerprint() {
  openssl x509 -in "$1" -noout -fingerprint -sha256 \
    | sed 's/^sha256 Fingerprint=//' \
    | tr -d ':' \
    | tr '[:upper:]' '[:lower:]'
}

make_cert() {
  name="$1"
  out="$2"
  openssl req -x509 -newkey rsa:2048 -nodes \
    -subj "/CN=${name}" \
    -days 1 \
    -keyout "$TMPDIR/${name}.key" \
    -out "$out" >/dev/null 2>&1
}

make_update_script() {
  script="$1"
  mode="$2"

  if [ "$mode" = "empty" ]; then
    printf '%s\n' \
      '#!/bin/sh' \
      'set -eu' \
      ': > "$CA_BUNDLE_PATH"' \
      > "$script"
  else
    printf '%s\n' \
      '#!/bin/sh' \
      'set -eu' \
      ': > "$CA_BUNDLE_PATH"' \
      'for cert in "$CA_INSTALL_DIR"/*.crt; do' \
      '  [ -e "$cert" ] || continue' \
      '  cat "$cert" >> "$CA_BUNDLE_PATH"' \
      '  printf '"'"'\n'"'"' >> "$CA_BUNDLE_PATH"' \
      'done' \
      > "$script"
  fi

  chmod +x "$script"
}

case_dir() {
  name="$1"
  dir="$TMPDIR/$name"
  mkdir -p "$dir/input" "$dir/install"
  printf '%s\n' "$dir"
}

run_installer() {
  input_dir="$1"
  install_dir="$2"
  bundle_path="$3"
  update_script="$4"

  CA_INSTALL_DIR="$install_dir" \
  CA_BUNDLE_PATH="$bundle_path" \
  UPDATE_CA_CERTIFICATES="$update_script" \
    "$INSTALLER" "$input_dir"
}

expect_fail() {
  name="$1"
  input_dir="$2"
  install_dir="$3"
  bundle_path="$4"
  update_script="$5"
  expected_stderr="${6:-}"

  if run_installer "$input_dir" "$install_dir" "$bundle_path" "$update_script" \
    >"$TMPDIR/$name.out" 2>"$TMPDIR/$name.err"; then
    fail "$name unexpectedly succeeded"
  fi

  if [ -n "$expected_stderr" ] && ! grep -Fq "$expected_stderr" "$TMPDIR/$name.err"; then
    echo "stderr for $name:" >&2
    cat "$TMPDIR/$name.err" >&2
    fail "$name stderr did not contain: $expected_stderr"
  fi
}

bundle_has_fingerprint() {
  bundle_path="$1"
  wanted="$2"
  split_dir="$TMPDIR/bundle-split-$$"
  found=0

  rm -rf "$split_dir"
  mkdir -p "$split_dir"
  awk -v dir="$split_dir" '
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
  ' "$bundle_path"

  for cert in "$split_dir"/*.pem; do
    [ -e "$cert" ] || break
    if [ "$(cert_fingerprint "$cert")" = "$wanted" ]; then
      found=1
      break
    fi
  done

  rm -rf "$split_dir"
  [ "$found" -eq 1 ]
}

assert_bundle_contains_cert() {
  bundle_path="$1"
  cert_path="$2"
  fingerprint=$(cert_fingerprint "$cert_path")

  if ! bundle_has_fingerprint "$bundle_path" "$fingerprint"; then
    fail "bundle does not contain fingerprint for $cert_path"
  fi
}

test_empty_input_succeeds() {
  dir=$(case_dir "empty-input")
  update_script="$dir/update-ca-certificates"
  bundle_path="$dir/ca-certificates.crt"
  : > "$dir/input/.gitkeep"
  make_update_script "$update_script" "normal"

  run_installer "$dir/input" "$dir/install" "$bundle_path" "$update_script" >/dev/null

  [ -f "$bundle_path" ] || fail "empty input did not create bundle"
  pass "empty input directory succeeds"
}

test_one_crt_succeeds() {
  dir=$(case_dir "one-crt")
  update_script="$dir/update-ca-certificates"
  bundle_path="$dir/ca-certificates.crt"
  make_cert "one-crt" "$dir/input/private-root.crt"
  make_update_script "$update_script" "normal"

  run_installer "$dir/input" "$dir/install" "$bundle_path" "$update_script" >/dev/null

  [ -f "$dir/install/private-root.crt" ] || fail ".crt was not installed"
  assert_bundle_contains_cert "$bundle_path" "$dir/input/private-root.crt"
  pass "one .crt succeeds and is verified in the generated bundle"
}

test_one_pem_succeeds_as_crt() {
  dir=$(case_dir "one-pem")
  update_script="$dir/update-ca-certificates"
  bundle_path="$dir/ca-certificates.crt"
  make_cert "one-pem" "$dir/input/private-root.pem"
  make_update_script "$update_script" "normal"

  run_installer "$dir/input" "$dir/install" "$bundle_path" "$update_script" >/dev/null

  [ -f "$dir/install/private-root.crt" ] || fail ".pem was not installed as .crt"
  [ ! -f "$dir/install/private-root.pem" ] || fail ".pem destination should not exist"
  assert_bundle_contains_cert "$bundle_path" "$dir/input/private-root.pem"
  pass "one .pem succeeds, installs as .crt, and is verified in the generated bundle"
}

test_two_cert_file_fails() {
  dir=$(case_dir "two-cert-file")
  update_script="$dir/update-ca-certificates"
  bundle_path="$dir/ca-certificates.crt"
  make_cert "first" "$dir/first.crt"
  make_cert "second" "$dir/second.crt"
  cat "$dir/first.crt" "$dir/second.crt" > "$dir/input/two.crt"
  make_update_script "$update_script" "normal"

  expect_fail "two-cert-file" "$dir/input" "$dir/install" "$bundle_path" "$update_script"

  pass "one file containing two certificates fails"
}

test_cert_plus_private_key_fails() {
  dir=$(case_dir "cert-plus-private-key")
  update_script="$dir/update-ca-certificates"
  bundle_path="$dir/ca-certificates.crt"
  make_cert "cert-with-key" "$dir/input/private-root.crt"
  cat "$TMPDIR/cert-with-key.key" >> "$dir/input/private-root.crt"
  make_update_script "$update_script" "normal"

  expect_fail \
    "cert-plus-private-key" \
    "$dir/input" \
    "$dir/install" \
    "$bundle_path" \
    "$update_script" \
    "expected exactly one PEM certificate and no other PEM material"

  pass "cert plus private key file fails"
}

test_zero_cert_file_fails() {
  dir=$(case_dir "zero-cert-file")
  update_script="$dir/update-ca-certificates"
  bundle_path="$dir/ca-certificates.crt"
  printf '%s\n' 'this is not a certificate' > "$dir/input/empty.crt"
  make_update_script "$update_script" "normal"

  expect_fail \
    "zero-cert-file" \
    "$dir/input" \
    "$dir/install" \
    "$bundle_path" \
    "$update_script" \
    "expected exactly one PEM certificate and no other PEM material"

  pass ".crt/.pem file with zero certificate blocks fails"
}

test_cert_with_non_pem_text_fails() {
  dir=$(case_dir "cert-with-non-pem-text")
  update_script="$dir/update-ca-certificates"
  bundle_path="$dir/ca-certificates.crt"
  make_cert "cert-with-text" "$dir/private-root.crt"
  {
    printf '%s\n' 'not part of the certificate'
    cat "$dir/private-root.crt"
    printf '%s\n' 'also not part of the certificate'
  } > "$dir/input/private-root.crt"
  make_update_script "$update_script" "normal"

  expect_fail \
    "cert-with-non-pem-text" \
    "$dir/input" \
    "$dir/install" \
    "$bundle_path" \
    "$update_script" \
    "expected exactly one PEM certificate and no other content"

  pass "valid certificate plus leading/trailing non-PEM text fails"
}

test_unsupported_extension_fails() {
  dir=$(case_dir "unsupported-extension")
  update_script="$dir/update-ca-certificates"
  bundle_path="$dir/ca-certificates.crt"
  make_cert "unsupported" "$dir/input/private-root.txt"
  make_update_script "$update_script" "normal"

  expect_fail "unsupported-extension" "$dir/input" "$dir/install" "$bundle_path" "$update_script"

  pass "unsupported extension fails"
}

test_malformed_cert_fails() {
  dir=$(case_dir "malformed-cert")
  update_script="$dir/update-ca-certificates"
  bundle_path="$dir/ca-certificates.crt"
  printf '%s\n' \
    '-----BEGIN CERTIFICATE-----' \
    'not a certificate' \
    '-----END CERTIFICATE-----' \
    > "$dir/input/malformed.crt"
  make_update_script "$update_script" "normal"

  expect_fail "malformed-cert" "$dir/input" "$dir/install" "$bundle_path" "$update_script"

  pass "malformed cert file fails"
}

test_duplicate_destination_fails() {
  dir=$(case_dir "duplicate-destination")
  update_script="$dir/update-ca-certificates"
  bundle_path="$dir/ca-certificates.crt"
  make_cert "duplicate-crt" "$dir/input/private-root.crt"
  make_cert "duplicate-pem" "$dir/input/private-root.pem"
  make_update_script "$update_script" "normal"

  expect_fail "duplicate-destination" "$dir/input" "$dir/install" "$bundle_path" "$update_script"

  pass ".pem and .crt mapping to the same destination fails"
}

test_bundle_verification_fails() {
  dir=$(case_dir "bundle-verification")
  update_script="$dir/update-ca-certificates"
  bundle_path="$dir/ca-certificates.crt"
  make_cert "missing-from-bundle" "$dir/input/private-root.crt"
  make_update_script "$update_script" "empty"

  expect_fail "bundle-verification" "$dir/input" "$dir/install" "$bundle_path" "$update_script"

  pass "verification fails when generated bundle is empty after update-ca-certificates"
}

if [ ! -x "$INSTALLER" ]; then
  fail "installer is missing or not executable: $INSTALLER"
fi

test_empty_input_succeeds
test_one_crt_succeeds
test_one_pem_succeeds_as_crt
test_two_cert_file_fails
test_cert_plus_private_key_fails
test_zero_cert_file_fails
test_cert_with_non_pem_text_fails
test_unsupported_extension_fails
test_malformed_cert_fails
test_duplicate_destination_fails
test_bundle_verification_fails

echo "install-ca-certificates tests OK"
