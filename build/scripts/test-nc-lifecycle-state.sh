#!/bin/sh
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
STATE_SCRIPT="$SCRIPT_DIR/nc-lifecycle-state.sh"
TMPDIR="${TMPDIR:-/tmp}/nc-lifecycle-state-test-$$"
BIN_DIR="$TMPDIR/bin"
mkdir -p "$BIN_DIR"
trap 'rm -rf "$TMPDIR"' EXIT INT TERM

write_fake_psql() {
  scenario="$1"
  expected_timeout="$2"
  cat >"$BIN_DIR/psql" <<SH
#!/bin/sh
if [ "\${PGCONNECT_TIMEOUT:-}" != "$expected_timeout" ]; then
  printf 'expected PGCONNECT_TIMEOUT=$expected_timeout, got %s\n' "\${PGCONNECT_TIMEOUT:-}" >&2
  exit 98
fi

case "$scenario" in
  empty)
    case "\$*" in
      *to_regclass*) printf 'f\n'; exit 0 ;;
      *information_schema.tables*) printf '0\n'; exit 0 ;;
    esac
    ;;
  dirty_without_appconfig)
    case "\$*" in
      *to_regclass*) printf 'f\n'; exit 0 ;;
      *information_schema.tables*) printf '2\n'; exit 0 ;;
    esac
    ;;
  partial)
    case "\$*" in
      *to_regclass*) printf 't\n'; exit 0 ;;
      *installedat*) exit 0 ;;
    esac
    ;;
  installed)
    case "\$*" in
      *to_regclass*) printf 't\n'; exit 0 ;;
      *installedat*) printf '1700000000.000000\n'; exit 0 ;;
    esac
    ;;
  dberror)
    exit 2
    ;;
esac
printf 'unexpected fake psql query: %s\n' "\$*" >&2
exit 99
SH
  chmod +x "$BIN_DIR/psql"
}

run_case() {
  scenario="$1"
  expected_rc="$2"
  expected_output="$3"
  expected_timeout="$4"
  timeout_override="${5:-}"
  write_fake_psql "$scenario" "$expected_timeout"
  set +e
  output=$(
    if [ -n "$timeout_override" ]; then
      PGCONNECT_TIMEOUT="$timeout_override"
      export PGCONNECT_TIMEOUT
    else
      unset PGCONNECT_TIMEOUT
    fi
    PATH="$BIN_DIR:$PATH" \
    NC_DB_HOST=db \
    NC_DB_PORT=5432 \
    NC_DB_NAME=nextcloud \
    NC_DB_USER=nextcloud \
    NC_DB_PASSWORD=secret \
    "$STATE_SCRIPT" 2>&1
  )
  rc=$?
  set -e
  if [ "$rc" -ne "$expected_rc" ]; then
    printf 'scenario %s: expected rc %s, got %s\noutput:\n%s\n' "$scenario" "$expected_rc" "$rc" "$output" >&2
    exit 1
  fi
  case "$output" in
    *"$expected_output"*) ;;
    *)
      printf 'scenario %s: expected output containing %s, got:\n%s\n' "$scenario" "$expected_output" "$output" >&2
      exit 1
      ;;
  esac
}

run_case empty 10 "state=install" 5
run_case dirty_without_appconfig 13 "state=partial-install" 5
run_case partial 13 "state=partial-install" 5
run_case installed 0 "state=installed" 5
run_case dberror 12 "state=db-error" 5
run_case installed 0 "state=installed" 2 2

echo "nc-lifecycle-state tests OK"
