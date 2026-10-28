#!/bin/sh
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
LIFECYCLE_SCRIPT="$SCRIPT_DIR/nc-lifecycle.sh"
TMPDIR="${TMPDIR:-/tmp}/nc-lifecycle dispatch test-$$"
BIN_DIR="$TMPDIR/bin with spaces"
mkdir -p "$BIN_DIR"
trap 'rm -rf "$TMPDIR"' EXIT INT TERM

STATE_BIN="$BIN_DIR/state script.sh"
INSTALL_BIN="$BIN_DIR/install script.sh"
UPGRADE_BIN="$BIN_DIR/upgrade script.sh"

cat >"$STATE_BIN" <<'SH'
#!/bin/sh
printf 'stub state rc=%s\n' "$STATE_RC"
exit "$STATE_RC"
SH
chmod +x "$STATE_BIN"

cat >"$INSTALL_BIN" <<'SH'
#!/bin/sh
printf 'stub install ran\n'
SH
chmod +x "$INSTALL_BIN"

cat >"$UPGRADE_BIN" <<'SH'
#!/bin/sh
printf 'stub upgrade ran\n'
SH
chmod +x "$UPGRADE_BIN"

run_case() {
  state_rc="$1"
  expected_rc="$2"
  expected_output="$3"
  expected_delegate_output="${4:-}"

  set +e
  output=$(
    STATE_RC="$state_rc" \
    NC_LIFECYCLE_STATE_BIN="$STATE_BIN" \
    NC_INSTALL_BIN="$INSTALL_BIN" \
    NC_UPGRADE_ORCHESTRATOR_BIN="$UPGRADE_BIN" \
    "$LIFECYCLE_SCRIPT" 2>&1
  )
  rc=$?
  set -e

  if [ "$rc" -ne "$expected_rc" ]; then
    printf 'state rc %s: expected lifecycle rc %s, got %s\noutput:\n%s\n' "$state_rc" "$expected_rc" "$rc" "$output" >&2
    exit 1
  fi

  case "$output" in
    *"$expected_output"*) ;;
    *)
      printf 'state rc %s: expected output containing %s, got:\n%s\n' "$state_rc" "$expected_output" "$output" >&2
      exit 1
      ;;
  esac

  if [ -n "$expected_delegate_output" ]; then
    case "$output" in
      *"$expected_delegate_output"*) ;;
      *)
        printf 'state rc %s: expected delegate output containing %s, got:\n%s\n' "$state_rc" "$expected_delegate_output" "$output" >&2
        exit 1
        ;;
    esac
  fi
}

run_case 10 0 "first install required" "stub install ran"
run_case 0 0 "installed database detected" "stub upgrade ran"
run_case 12 12 "lifecycle state check failed"
run_case 13 13 "partial install detected"

echo "nc-lifecycle dispatch tests OK"
