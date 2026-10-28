#!/usr/bin/env bash
# Validate that kubectl comes from a digest-pinned image stage instead of an
# unauthenticated executable download.

set -euo pipefail

DOCKERFILE="${1:-Dockerfile}"

fail() {
  echo "FATAL: $*" >&2
  exit 1
}

test -f "$DOCKERFILE" || fail "Dockerfile not found: $DOCKERFILE"

KUBECTL_STAGE_RE='^FROM[[:space:]]+registry\.k8s\.io/kubectl:v[0-9]+\.[0-9]+\.[0-9]+@sha256:[a-f0-9]{64}[[:space:]]+AS[[:space:]]+kubectl$'

grep -Eq "$KUBECTL_STAGE_RE" "$DOCKERFILE" \
  || fail "Dockerfile must use a digest-pinned registry.k8s.io/kubectl stage named kubectl"

grep -Eq '^COPY[[:space:]]+--from=kubectl[[:space:]]+/bin/kubectl[[:space:]]+/usr/local/bin/kubectl$' "$DOCKERFILE" \
  || fail "Dockerfile must copy /bin/kubectl from the kubectl stage"

if grep -Eq 'ARG[[:space:]]+KUBECTL_VERSION|dl\.k8s\.io/release|curl .*kubectl' "$DOCKERFILE"; then
  fail "Dockerfile must not download kubectl directly or keep KUBECTL_VERSION"
fi

echo "kubectl source check passed"
