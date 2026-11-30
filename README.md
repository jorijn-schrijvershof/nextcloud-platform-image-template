# Nextcloud Platform Image Template

Unofficial image template for building compliant Nextcloud runtime images for
the high-availability Nextcloud Platform Helm chart.

Built and maintained by [Jorijn Schrijvershof](https://jorijn.com).

This project is not affiliated with Nextcloud GmbH. It provides a
proof-of-concept companion image and a template operators can adapt for their
own production images.

## Status

**Proof of concept, not actively maintained.** This template backs images that
run in production, but it is published as a reference implementation. There is
no support, no release schedule, and no prebuilt image: build your own from this
template. Issues and pull requests are welcome but may go unanswered. Forks are
encouraged.

## Repository Location

The canonical repository is:

- <https://github.com/jorijn-schrijvershof/nextcloud-platform-image-template>

## What This Repo Contains

- `Dockerfile` - builds a Nextcloud FPM image with required runtime helpers.
- `build/apps.json` - signed app manifest.
- `build/scripts/` - app update/install scripts and runtime helper scripts.
- `build/codesigning/root.crt` - Nextcloud app code-signing root.

The image is designed to satisfy the Helm chart runtime contract. The chart
repository documents the contract at:

- <https://github.com/jorijn-schrijvershof/nextcloud-platform-helm-chart/blob/main/charts/nextcloud/docs/image-contract.md>

The chart's primary feature is high availability for Nextcloud. Its upgrade
orchestration depends on the runtime helpers baked by this image template. The
HA and upgrade behavior is documented in:

- <https://github.com/jorijn-schrijvershof/nextcloud-platform-helm-chart/blob/main/charts/nextcloud/docs/upgrades/architecture.md>
- <https://github.com/jorijn-schrijvershof/nextcloud-platform-helm-chart/blob/main/charts/nextcloud/docs/upgrades/sequencing.md>
- <https://github.com/jorijn-schrijvershof/nextcloud-platform-helm-chart/blob/main/charts/nextcloud/docs/upgrades/runbook.md>

## Why This Image Template

The Helm chart's HA behavior depends on image-level contracts that generic
Nextcloud images do not promise: upgrade helper scripts, migration detection,
stable app paths, a CPU-architecture-neutral notify_push launcher, baked app
capabilities, and a reproducible app manifest with checksum and signature
verification.

Use this template when you want to build your own production image while
keeping those runtime guarantees intact.

## Build

```bash
docker build -t nextcloud-poc:32.0.10-1 .
docker run --rm nextcloud-poc:32.0.10-1 /usr/local/bin/check-image-contract.sh
```

Expected contract-check output includes:

```text
image contract OK
```

## Managing Apps

App metadata lives in `build/apps.json`. Use the helper scripts so checksums
and signing metadata stay complete:

```bash
build/scripts/add-app.sh drawio
build/scripts/update-apps.sh
```

New app entries must include version, URL, checksum, and Nextcloud signing
metadata. Incomplete manifest stubs are rejected by the install script.

## License

Licensed under the [Apache License, Version 2.0](LICENSE). Images built from
this template contain Nextcloud Server and apps under their own licenses
(mostly AGPL-3.0).
