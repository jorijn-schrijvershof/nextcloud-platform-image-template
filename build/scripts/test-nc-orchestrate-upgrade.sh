#!/bin/sh
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
ORCHESTRATOR_SCRIPT="$SCRIPT_DIR/nc-orchestrate-upgrade.sh"
TMPDIR="${TMPDIR:-/tmp}/nc-orchestrate-upgrade-test-$$"
BIN_DIR="$TMPDIR/bin"
KUBECTL_LOG="$TMPDIR/kubectl.log"
UPGRADE_BIN="$TMPDIR/upgrade.sh"
mkdir -p "$BIN_DIR"
trap 'rm -rf "$TMPDIR"' EXIT INT TERM

write_fake_php() {
  cat >"$BIN_DIR/php" <<'SH'
#!/bin/sh
printf 'schema work pending from fake gate\n'
exit 2
SH
  chmod +x "$BIN_DIR/php"
}

write_fake_upgrade() {
  cat >"$UPGRADE_BIN" <<'SH'
#!/bin/sh
printf 'fake upgrade ran\n'
SH
  chmod +x "$UPGRADE_BIN"
}

run_orchestrator() {
  set +e
  output=$(
    PATH="$BIN_DIR:$PATH" \
    KUBECTL_LOG="$KUBECTL_LOG" \
    NC_UPGRADE_BIN="$UPGRADE_BIN" \
    NAMESPACE=nextcloud \
    WEB_NAME=nextcloud-web \
    NOTIFY_PUSH_NAME=nextcloud-notify-push \
    CRON_NAME=nextcloud-cron \
    PREVIEW_GENERATOR_MODE=dedicatedCronJob \
    PREVIEW_CRON_NAME=nextcloud-preview \
    DB_TOUCHING_POD_SELECTOR='app.kubernetes.io/component in (web,notify-push)' \
    CRON_JOB_SELECTOR='app.kubernetes.io/component=cron' \
    PREVIEW_JOB_SELECTOR='app.kubernetes.io/component=preview' \
    "$ORCHESTRATOR_SCRIPT" 2>&1
  )
  rc=$?
  set -e
}

assert_success() {
  if [ "$rc" -ne 0 ]; then
    printf 'expected orchestrator rc 0, got %s\noutput:\n%s\n' "$rc" "$output" >&2
    exit 1
  fi
}

assert_output_contains() {
  expected="$1"
  case "$output" in
    *"$expected"*) ;;
    *)
      printf 'expected output containing %s, got:\n%s\n' "$expected" "$output" >&2
      exit 1
      ;;
  esac
}

assert_log_not_contains() {
  unexpected="$1"
  if grep -F "$unexpected" "$KUBECTL_LOG" >/dev/null 2>&1; then
    printf 'did not expect kubectl log containing %s\nlog:\n' "$unexpected" >&2
    cat "$KUBECTL_LOG" >&2
    exit 1
  fi
}

test_missing_chart_workloads_are_non_fatal() {
  : >"$KUBECTL_LOG"
  cat >"$BIN_DIR/kubectl" <<'SH'
#!/bin/sh
set -eu
printf '%s\n' "$*" >>"$KUBECTL_LOG"

case "$*" in
  *" get cronjob nextcloud-cron"*|\
  *" get cronjob nextcloud-preview"*|\
  *" get deployment nextcloud-web"*|\
  *" get deployment nextcloud-notify-push"*)
    printf 'Error from server (NotFound): %s not found\n' "$*" >&2
    exit 1
    ;;
  *" patch cronjob "*|*" scale deployment "*|*" wait --for=delete pod "*)
    printf 'unexpected mutating/wait call for missing resource path: %s\n' "$*" >&2
    exit 42
    ;;
  *" get jobs "*)
    exit 0
    ;;
esac

printf 'unexpected kubectl invocation: %s\n' "$*" >&2
exit 43
SH
  chmod +x "$BIN_DIR/kubectl"

  run_orchestrator

  assert_success
  assert_output_contains "Schema work pending"
  assert_output_contains "CronJob/nextcloud-cron not found; skipping suspend"
  assert_output_contains "CronJob/nextcloud-preview not found; skipping suspend"
  assert_output_contains "Deployment/nextcloud-web not found; skipping scale-down"
  assert_output_contains "Deployment/nextcloud-notify-push not found; skipping scale-down"
  assert_output_contains "No web/notify-push Deployments found; skipping pod termination wait"
  assert_output_contains "fake upgrade ran"
  assert_log_not_contains " patch cronjob "
  assert_log_not_contains " scale deployment "
}

test_empty_pod_wait_selector_after_scale_is_non_fatal() {
  : >"$KUBECTL_LOG"
  cat >"$BIN_DIR/kubectl" <<'SH'
#!/bin/sh
set -eu
printf '%s\n' "$*" >>"$KUBECTL_LOG"

case "$*" in
  *" get cronjob nextcloud-cron"*|\
  *" get cronjob nextcloud-preview"*|\
  *" get deployment nextcloud-web"*|\
  *" get deployment nextcloud-notify-push"*)
    exit 0
    ;;
  *" patch cronjob "*|*" scale deployment "*)
    exit 0
    ;;
  *" wait --for=delete pod "*)
    printf 'error: no matching resources found\n' >&2
    exit 1
    ;;
  *" get pods "*)
    exit 0
    ;;
  *" get jobs "*)
    exit 0
    ;;
esac

printf 'unexpected kubectl invocation: %s\n' "$*" >&2
exit 43
SH
  chmod +x "$BIN_DIR/kubectl"

  run_orchestrator

  assert_success
  assert_output_contains "No web/notify-push pods remain"
  assert_output_contains "fake upgrade ran"
}

write_fake_php
write_fake_upgrade
test_missing_chart_workloads_are_non_fatal
test_empty_pod_wait_selector_after_scale_is_non_fatal

echo "nc-orchestrate-upgrade tests OK"
