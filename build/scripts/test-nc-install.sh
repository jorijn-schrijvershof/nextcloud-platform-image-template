#!/bin/sh
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
INSTALL_SCRIPT="$SCRIPT_DIR/nc-install.sh"
TMPDIR="${TMPDIR:-/tmp}/nc-install-test-$$"
BIN_DIR="$TMPDIR/bin"
SECRET_DIR="$TMPDIR/secrets"
CALL_LOG="$TMPDIR/php-calls.log"
mkdir -p "$BIN_DIR" "$SECRET_DIR/admin"
trap 'rm -rf "$TMPDIR"' EXIT INT TERM

cat >"$SECRET_DIR/admin/username" <<'EOF'
file-admin
EOF
cat >"$SECRET_DIR/admin/password" <<'EOF'
file-pass
EOF

cat >"$BIN_DIR/php" <<'SH'
#!/bin/sh
set -eu

args="$*"
printf '%s\n' "$args" >>"$PHP_CALL_LOG"

case "$args" in
  *"maintenance:install"*)
    for expected in \
      "--database-host=db" \
      "--database-port=5432" \
      "--database-name=nextcloud" \
      "--database-user=nextcloud" \
      "--database-pass=db-pass" \
      "--admin-user=file-admin" \
      "--admin-pass=file-pass"
    do
      case "$args" in
        *"$expected"*) ;;
        *)
          printf 'missing expected install argument: %s\nargs: %s\n' "$expected" "$args" >&2
          exit 1
          ;;
      esac
    done
    case "$args" in
      *env-admin*|*env-pass*)
        printf 'admin env values leaked into maintenance:install args: %s\n' "$args" >&2
        exit 1
        ;;
    esac
    ;;
  *"db:add-missing-indices"*|*"db:add-missing-columns"*|*"db:add-missing-primary-keys"*)
    ;;
  *"config:app:set"*"serverinfo token"*)
    case "$args" in
      *"--no-interaction"*) ;;
      *)
        printf 'serverinfo config write must be non-interactive: %s\n' "$args" >&2
        exit 1
        ;;
    esac
    ;;
  *)
    printf 'unexpected php invocation: %s\n' "$args" >&2
    exit 1
    ;;
esac
SH
chmod +x "$BIN_DIR/php"

PATH="$BIN_DIR:$PATH" \
PHP_CALL_LOG="$CALL_LOG" \
NC_DB_HOST=db \
NC_DB_PORT=5432 \
NC_DB_NAME=nextcloud \
NC_DB_USER=nextcloud \
NC_DB_PASSWORD=db-pass \
NC_ADMIN_USER=env-admin \
NC_ADMIN_PASSWORD=env-pass \
SERVERINFO_TOKEN=test-token \
NC_ADMIN_USER_FILE="$SECRET_DIR/admin/username" \
NC_ADMIN_PASSWORD_FILE="$SECRET_DIR/admin/password" \
"$INSTALL_SCRIPT"

install_calls=$(grep -c 'maintenance:install' "$CALL_LOG")
if [ "$install_calls" -ne 1 ]; then
  printf 'expected one maintenance:install call, got %s\n' "$install_calls" >&2
  cat "$CALL_LOG" >&2
  exit 1
fi

echo "nc-install tests OK"
