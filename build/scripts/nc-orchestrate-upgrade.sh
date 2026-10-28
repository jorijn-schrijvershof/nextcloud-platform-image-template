#!/bin/sh
# Pre-upgrade orchestrator. Runs inside the pre-upgrade Helm Job pod.
#
# Decides which of three paths to take based on nc-upgrade-gate.php:
#   rc=0  → exit 0; helm proceeds with a plain rolling update.
#   rc=1  → exec nc-upgrade.sh without scale-down (app version bump only).
#   rc=2  → suspend cron, scale web/notify-push to 0, wait for pods and
#           active cron/preview Jobs to drain, then exec nc-upgrade.sh.
#   rc=11 → FATAL: bootstrap / MigrationService API failure.
#   rc=12 → FATAL: DB auth failure.
#   other → FATAL: unexpected.
#
# Helm's subsequent manifest-apply phase restores the workloads (the
# chart declares the original replicas + suspend=false), so this script
# does not need an explicit scale-up path.

set -eu

: "${NAMESPACE:?NAMESPACE must be set}"
: "${WEB_NAME:?WEB_NAME must be set}"
: "${NOTIFY_PUSH_NAME:?NOTIFY_PUSH_NAME must be set}"
: "${CRON_NAME:?CRON_NAME must be set}"
: "${DB_TOUCHING_POD_SELECTOR:?DB_TOUCHING_POD_SELECTOR must be set}"
: "${CRON_JOB_SELECTOR:?CRON_JOB_SELECTOR must be set}"
: "${PREVIEW_JOB_SELECTOR:?PREVIEW_JOB_SELECTOR must be set}"
PREVIEW_GENERATOR_MODE="${PREVIEW_GENERATOR_MODE:-backgroundJob}"
PREVIEW_CRON_NAME="${PREVIEW_CRON_NAME:-}"
CRON_DRAIN_TIMEOUT="${CRON_DRAIN_TIMEOUT_SECONDS:-300}"
UPGRADE_BIN="${NC_UPGRADE_BIN:-/usr/local/bin/nc-upgrade.sh}"

# ------------------------------------------------------------------
# Gate: ask the canonical NC APIs what work is pending.
# ------------------------------------------------------------------
# `set -e` would abort the script on a bare assignment like
#   GATE_OUTPUT="$(cmd)"
# when `cmd` exits non-zero — which is EXACTLY what the gate does
# on tiers 1, 2, 11, 12. Wrapping the assignment in `if` suspends
# `set -e` for the test expression (POSIX behavior), letting us
# capture both the output and the exit code cleanly.
if GATE_OUTPUT="$(php /usr/local/lib/nc-upgrade-gate.php 2>&1)"; then
  GATE_RC=0
else
  GATE_RC=$?
fi
echo "$GATE_OUTPUT"

case "$GATE_RC" in
  0)
    echo "No upgrade work — skipping orchestration entirely."
    exit 0
    ;;
  1)
    echo "App version bump(s) only — running occ upgrade without scale-down."
    # exec replaces this process: the Job's exit status becomes
    # nc-upgrade.sh's exit status, and PID 1 ends up being the occ
    # process. With no schema work pending, existing pods keep serving
    # old code until Helm rolls them onto the new image.
    exec "$UPGRADE_BIN"
    ;;
  2)
    echo "Schema work pending — running full orchestration."
    # fall through
    ;;
  11|12)
    echo "FATAL: gate check failed (rc=$GATE_RC)" >&2
    exit "$GATE_RC"
    ;;
  *)
    echo "FATAL: gate returned unexpected rc=$GATE_RC" >&2
    exit 1
    ;;
esac

# ------------------------------------------------------------------
# Full orchestration (tier 2): drain DB-touching workloads, then
# hand off to nc-upgrade.sh for the actual occ upgrade.
# ------------------------------------------------------------------

resource_exists() {
  kind="$1"
  name="$2"

  set +e
  get_output="$(kubectl -n "$NAMESPACE" get "$kind" "$name" 2>&1 >/dev/null)"
  get_rc=$?
  set -e

  if [ "$get_rc" -eq 0 ]; then
    return 0
  fi

  case "$get_output" in
    *NotFound*|*"not found"*)
      return 1
      ;;
  esac

  echo "FATAL: failed to read $kind/$name before orchestration" >&2
  echo "$get_output" >&2
  exit "$get_rc"
}

suspend_cronjob_if_present() {
  name="$1"
  if resource_exists cronjob "$name"; then
    echo "Suspending CronJob/$name"
    # Plain merge patch (no SSA). The chart is deployed with client-side
    # apply (`helm upgrade --server-side=false` in dev; Argo uses CSA by
    # default in prod), so there are no managedFields owners to fight with
    # — helm's subsequent 3-way merge restores `suspend: false` from the
    # rendered manifest.
    kubectl -n "$NAMESPACE" patch cronjob "$name" \
      --type=merge -p '{"spec":{"suspend":true}}'
  else
    echo "CronJob/$name not found; skipping suspend"
  fi
}

scale_deployment_if_present() {
  name="$1"
  if resource_exists deployment "$name"; then
    echo "Scaling Deployment/$name to 0"
    kubectl -n "$NAMESPACE" scale deployment "$name" --replicas=0
    SCALED_DEPLOYMENTS=$((SCALED_DEPLOYMENTS + 1))
  else
    echo "Deployment/$name not found; skipping scale-down"
  fi
}

suspend_cronjob_if_present "$CRON_NAME"

if [ "$PREVIEW_GENERATOR_MODE" = "dedicatedCronJob" ]; then
  if [ -z "$PREVIEW_CRON_NAME" ]; then
    echo "FATAL: PREVIEW_CRON_NAME is required when PREVIEW_GENERATOR_MODE=dedicatedCronJob" >&2
    exit 1
  fi
  suspend_cronjob_if_present "$PREVIEW_CRON_NAME"
fi

# Always scale web and notify-push. Dedicated preview generation is scheduled
# Job work, so it is suspended/drained separately instead of scaled.
DEPLOYMENTS_TO_SCALE="$WEB_NAME $NOTIFY_PUSH_NAME"
SCALED_DEPLOYMENTS=0
for d in $DEPLOYMENTS_TO_SCALE; do
  scale_deployment_if_present "$d"
done

if [ "$SCALED_DEPLOYMENTS" -gt 0 ]; then
  echo "Waiting up to 120s for web/notify-push pods to terminate..."
  set +e
  wait_output="$(kubectl -n "$NAMESPACE" wait --for=delete pod \
    -l "$DB_TOUCHING_POD_SELECTOR" \
    --timeout=120s 2>&1)"
  wait_rc=$?
  set -e

  if [ "$wait_rc" -eq 0 ]; then
    echo "web/notify-push pods terminated"
  else
    set +e
    remaining_pods="$(kubectl -n "$NAMESPACE" get pods \
      -l "$DB_TOUCHING_POD_SELECTOR" \
      -o name 2>&1)"
    pod_get_rc=$?
    set -e

    if [ "$pod_get_rc" -eq 0 ] && [ -z "$remaining_pods" ]; then
      echo "No web/notify-push pods remain"
    else
      echo "$wait_output" >&2
      if [ "$pod_get_rc" -ne 0 ]; then
        echo "FATAL: failed to list remaining web/notify-push pods" >&2
        echo "$remaining_pods" >&2
      else
        echo "FATAL: web/notify-push pods did not terminate" >&2
        echo "$remaining_pods" >&2
      fi
      exit "$wait_rc"
    fi
  fi
else
  echo "No web/notify-push Deployments found; skipping pod termination wait"
fi

echo "Looking for an actively-running cron Job..."
# jsonpath filter on .status.active>0 avoids matching failed/completed
# Jobs that linger via the CronJob's history limits.
ACTIVE_CRON_JOB="$(kubectl -n "$NAMESPACE" get jobs \
  -l "$CRON_JOB_SELECTOR" \
  -o jsonpath='{range .items[?(@.status.active>0)]}{.metadata.name}{"\n"}{end}' \
  2>/dev/null | head -n1)"
if [ -n "$ACTIVE_CRON_JOB" ]; then
  echo "Waiting up to ${CRON_DRAIN_TIMEOUT}s for job/$ACTIVE_CRON_JOB to finish"
  kubectl -n "$NAMESPACE" wait --for=condition=complete \
    "job/$ACTIVE_CRON_JOB" --timeout="${CRON_DRAIN_TIMEOUT}s"
else
  echo "No actively-running cron Job found"
fi

if [ "$PREVIEW_GENERATOR_MODE" = "dedicatedCronJob" ]; then
  echo "Looking for an actively-running preview generation Job..."
  ACTIVE_PREVIEW_JOB="$(kubectl -n "$NAMESPACE" get jobs \
    -l "$PREVIEW_JOB_SELECTOR" \
    -o jsonpath='{range .items[?(@.status.active>0)]}{.metadata.name}{"\n"}{end}' \
    2>/dev/null | head -n1)"
  if [ -n "$ACTIVE_PREVIEW_JOB" ]; then
    echo "Waiting up to ${CRON_DRAIN_TIMEOUT}s for job/$ACTIVE_PREVIEW_JOB to finish"
    kubectl -n "$NAMESPACE" wait --for=condition=complete \
      "job/$ACTIVE_PREVIEW_JOB" --timeout="${CRON_DRAIN_TIMEOUT}s"
  else
    echo "No actively-running preview generation Job found"
  fi
fi

echo "All DB-touching workloads quiesced; running occ upgrade"
exec "$UPGRADE_BIN"
