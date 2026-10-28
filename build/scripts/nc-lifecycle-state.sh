#!/bin/sh
set -eu

: "${NC_DB_HOST:?missing NC_DB_HOST}"
: "${NC_DB_PORT:?missing NC_DB_PORT}"
: "${NC_DB_NAME:?missing NC_DB_NAME}"
: "${NC_DB_USER:?missing NC_DB_USER}"
: "${NC_DB_PASSWORD:?missing NC_DB_PASSWORD}"

export PGPASSWORD="$NC_DB_PASSWORD"
PGCONNECT_TIMEOUT="${PGCONNECT_TIMEOUT:-5}"
export PGCONNECT_TIMEOUT

psql_query() {
  psql \
    -h "$NC_DB_HOST" \
    -p "$NC_DB_PORT" \
    -U "$NC_DB_USER" \
    -d "$NC_DB_NAME" \
    -Atq \
    -v ON_ERROR_STOP=1 \
    -c "$1"
}

set +e
has_appconfig=$(psql_query "select to_regclass('public.oc_appconfig') is not null" 2>/dev/null)
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
  printf 'state=db-error reason=oc_appconfig-probe-failed\n'
  exit 12
fi

if [ "$has_appconfig" != "t" ]; then
  set +e
  nextcloud_table_count=$(psql_query "select count(*) from information_schema.tables where table_schema='public' and table_name like 'oc!_%' escape '!'" 2>/dev/null)
  rc=$?
  set -e
  if [ "$rc" -ne 0 ]; then
    printf 'state=db-error reason=nextcloud-table-probe-failed\n'
    exit 12
  fi
  case "$nextcloud_table_count" in
    ''|*[!0-9]*)
      printf 'state=db-error reason=nextcloud-table-probe-invalid value=%s\n' "$nextcloud_table_count"
      exit 12
      ;;
  esac
  if [ "$nextcloud_table_count" -gt 0 ]; then
    printf 'state=partial-install reason=oc_appconfig-missing nextcloud_tables=%s\n' "$nextcloud_table_count"
    exit 13
  fi
  printf 'state=install reason=oc_appconfig-missing\n'
  exit 10
fi

set +e
installedat=$(psql_query "select configvalue from oc_appconfig where appid='core' and configkey='installedat' limit 1" 2>/dev/null)
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
  printf 'state=db-error reason=core-installedat-probe-failed\n'
  exit 12
fi

if [ -z "$installedat" ]; then
  printf 'state=partial-install reason=core-installedat-missing\n'
  exit 13
fi

printf 'state=installed installedat=%s\n' "$installedat"
