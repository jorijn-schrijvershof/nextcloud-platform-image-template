# syntax=docker/dockerfile:1.24

ARG NEXTCLOUD_VERSION=32.0.10
FROM registry.k8s.io/kubectl:v1.36.1@sha256:d08f476d04d0e30f426f06bc6ff6c38913aaa4591943046b77e2f74a72d3611c AS kubectl
FROM nextcloud:${NEXTCLOUD_VERSION}-fpm

USER root
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
      ca-certificates \
      curl \
      gettext-base \
      jq \
      openssl \
      postgresql-client; \
    rm -rf /var/lib/apt/lists/*

COPY --from=kubectl /bin/kubectl /usr/local/bin/kubectl
RUN set -eux; kubectl version --client

# Bake third-party apps from the manifest, then install custom runtime CA roots.
# The app install script downloads each tarball, verifies its sha256 and
# Nextcloud code signature, and extracts it.
COPY build/apps.json /tmp/build/apps.json
COPY build/ca-certificates/ /tmp/build/ca-certificates/
COPY build/codesigning/root.crt /tmp/build/codesigning/root.crt
COPY build/scripts/lib/appstore.sh /tmp/build/scripts/lib/appstore.sh
COPY build/scripts/install-apps.sh /tmp/build/scripts/install-apps.sh
COPY --chmod=0755 build/scripts/install-ca-certificates.sh /tmp/build/scripts/install-ca-certificates.sh
RUN /tmp/build/scripts/install-apps.sh /tmp/build/apps.json \
    && /tmp/build/scripts/install-ca-certificates.sh /tmp/build/ca-certificates \
    && rm -rf /tmp/build

COPY --chown=www-data:www-data build/themes/ /usr/src/nextcloud/themes/

# Bake the codebase into /var/www/html for the non-web workloads (cron,
# notify_push, preview, and the occ jobs) that run directly off this path
# and overlay only config/. The web deployment ignores this layer: nginx
# and php-fpm need a shared writable webroot, so its copy-webroot init
# container rsyncs a fresh copy from /usr/src/nextcloud into an emptyDir.
RUN set -eux; \
    rsync -a /usr/src/nextcloud/ /var/www/html/; \
    chown -R www-data:www-data /var/www/html

# Inner upgrade script — invoked by nc-orchestrate-upgrade.sh from both
# the full-orchestration path and the light path. Runs occ upgrade.
COPY --chown=root:root --chmod=0755 build/scripts/nc-upgrade.sh /usr/local/bin/nc-upgrade.sh

# First-install script. Runs maintenance:install and post-install database
# maintenance for a fresh Nextcloud database.
COPY --chown=root:root --chmod=0755 build/scripts/nc-install.sh /usr/local/bin/nc-install.sh

# Stable notify_push launcher. The image owns CPU architecture detection so
# consumers can call this path instead of app-internal architecture-specific
# binaries.
COPY --chown=root:root --chmod=0755 build/scripts/nc-notify-push /usr/local/bin/nc-notify-push

# Lifecycle dispatcher. Detects first install vs installed DB state, then
# delegates to nc-install.sh or nc-orchestrate-upgrade.sh.
COPY --chown=root:root --chmod=0755 build/scripts/nc-lifecycle-state.sh /usr/local/bin/nc-lifecycle-state.sh
COPY --chown=root:root --chmod=0755 build/scripts/nc-lifecycle.sh /usr/local/bin/nc-lifecycle.sh

# Pre-upgrade orchestrator. Calls the PHP gate, then either exits 0
# (no-op), exec's nc-upgrade.sh directly (light path), or scales down
# DB-touching workloads before exec'ing nc-upgrade.sh (full path).
COPY --chown=root:root --chmod=0755 build/scripts/nc-orchestrate-upgrade.sh /usr/local/bin/nc-orchestrate-upgrade.sh

# PHP gate — reads oc_migrations and oc_appconfig to decide whether
# orchestration is needed. Read by nc-orchestrate-upgrade.sh.
COPY --chown=root:root --chmod=0644 build/scripts/nc-upgrade-gate.php /usr/local/lib/nc-upgrade-gate.php

# Contract smoke check for operators building derived images.
COPY --chown=root:root --chmod=0755 build/scripts/check-image-contract.sh /usr/local/bin/check-image-contract.sh

# Bypass the upstream entrypoint: image is fully baked, projected config does the rest.
ENTRYPOINT []
CMD ["php-fpm"]

USER www-data
WORKDIR /var/www/html

ARG NEXTCLOUD_VERSION
ARG IMAGE_VERSION="${NEXTCLOUD_VERSION}"
ARG IMAGE_CREATED=""
ARG IMAGE_REVISION=""
ARG IMAGE_SOURCE=""

LABEL org.opencontainers.image.title="Nextcloud Platform image template" \
      org.opencontainers.image.description="Nextcloud FPM with apps/themes baked in for the Nextcloud Platform runtime contract" \
      org.opencontainers.image.version="${IMAGE_VERSION}" \
      org.opencontainers.image.created="${IMAGE_CREATED}" \
      org.opencontainers.image.revision="${IMAGE_REVISION}" \
      org.opencontainers.image.source="${IMAGE_SOURCE}" \
      org.opencontainers.image.url="${IMAGE_SOURCE}" \
      org.opencontainers.image.licenses="AGPL-3.0-only"
