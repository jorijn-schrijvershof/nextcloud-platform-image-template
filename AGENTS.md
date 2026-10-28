# AGENTS.md

This file gives agents the rules for working in the public image-template
repository. Read it before editing the Dockerfile, app manifest, runtime
scripts, themes, image checks, or docs.

## Repository Scope

This repository owns the Dockerfile, app manifest, app update scripts,
runtime scripts, themes, image contract checks, image build checks, and the
proof-of-concept companion image.

It does not own chart templates or chart values.

## Image Rules

1. Keep the image target aligned with the chart target. Current target:
   Nextcloud 32.0.10.
2. The public companion image is a proof-of-concept reference for fast testing.
   Production operators should build their own compliant images from this
   template.
3. App manifest entries include version, URL, checksum, and signing metadata.
   Do not add trusted checksums without matching provenance checks.
4. Signed app archives must pass Nextcloud signature verification. Unsigned or
   incomplete manifest stubs are rejected.
5. Required runtime contract paths must exist:
   `/usr/src/nextcloud`, `/var/www/html`, `/var/www/html/occ`,
   `/var/www/html/cron.php`, `/var/www/html/custom_apps`,
   `/usr/local/bin/nc-upgrade.sh`, `/usr/local/bin/nc-orchestrate-upgrade.sh`,
   `/usr/local/lib/nc-upgrade-gate.php`, `/usr/local/bin/kubectl`, and
   `/usr/local/bin/nc-notify-push`.
6. `nc-notify-push` is the stable launcher for notify_push. Do not make the
   chart call architecture-specific app internals.
7. Image contract metadata records Nextcloud version, image contract version,
   app manifest digest, supported CPU architectures, UID/GID expectations, and
   required runtime tools.
8. Prefer immutable tags and digest-pinned deployment references. Do not publish
   or document `latest` as a supported image reference.
9. Multi-architecture builds must verify that runtime scripts and baked app
   paths work on every supported architecture.

## Required Checks

```bash
sh -n build/scripts/*.sh
bash build/scripts/test-app-signing-workflow.sh
docker build -t nextcloud-poc:32.0.10-1 .
docker run --rm nextcloud-poc:32.0.10-1 /usr/local/bin/check-image-contract.sh
```

Expected contract-check output includes:

```text
image contract OK
```
