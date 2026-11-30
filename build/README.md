# Nextcloud Image Build

This directory contains everything needed to build a custom Nextcloud
Docker image with third-party apps baked in.

The image produced by this directory is the proof-of-concept companion image
for the Helm chart. It must satisfy the chart runtime image contract in
the canonical chart repository:
<https://github.com/jorijn-schrijvershof/nextcloud-platform-helm-chart/blob/main/charts/nextcloud/docs/image-contract.md>.

## Prerequisites

- Docker (with buildx)
- bash, curl, jq, sha256sum, openssl, php (for the app management scripts)

## How it works

`apps.json` is the manifest. It declares which apps to install, their
versions, download URLs, sha256 checksums, and signature metadata. At
`docker build` time, `scripts/install-apps.sh` downloads each tarball,
verifies its sha256, verifies a Nextcloud code-signing proof against
`codesigning/root.crt`, and extracts it into the image.

## Managing apps

### Add an app

Run the helper with the app ID. Omit the version to add the latest stable
release compatible with the `nextcloud_version` in `apps.json`.

```bash
./scripts/add-app.sh drawio
./scripts/add-app.sh drawio 4.1.4
```

The helper queries the Nextcloud App Store API, selects the requested
release, downloads the tarball, verifies its Nextcloud signature, computes
the sha256, and writes the complete manifest entry.

Build the image to verify:

```bash
docker buildx build --build-arg NEXTCLOUD_VERSION=32.0.10 -t my-nextcloud .
docker run --rm my-nextcloud /usr/local/bin/check-image-contract.sh
```

### Remove an app

Delete the app's key from `apps.json` and rebuild the image.

### Update apps to latest versions

```bash
./scripts/update-apps.sh
```

The script checks each app against the Nextcloud App Store API. If a
newer compatible version exists, it downloads the tarball, verifies the
Nextcloud signature, computes the sha256, and updates the manifest. Apps
already at the latest version are skipped.

For review notes, the script writes `changelog.md` next to the
manifest. Each updated app gets a section: App Store changelog first,
GitHub release notes fallback for GitHub-hosted releases, and an explicit
missing-changelog note if neither source has release notes.

### Pin a specific version

Use `add-app.sh <app-id> <version>` when adding a new app at a specific
version. Existing apps are managed by `update-apps.sh`, which intentionally
moves signed apps to the latest stable compatible release. To downgrade or
pin an already complete app, remove that app entry and re-add it with
`add-app.sh <app-id> <version>`.

## Changing the Nextcloud version

Edit `nextcloud_version` in `apps.json` (major only, e.g. `"32"`),
then run `./scripts/update-apps.sh`. The script re-evaluates all apps
against the new version's compatibility constraints. Some apps may not
have a compatible release yet — the script will warn about those.

Also update the `NEXTCLOUD_VERSION` build arg in the Dockerfile.

## Security

Each app tarball is verified against its sha256 checksum and a Nextcloud
code-signing proof at build time. The install script aborts immediately on
either a mismatch or a signature failure.

The sha256 values are still computed by the helper or update script when
it downloads a release. That checksum protects against later archive
mutation. The signature metadata provides the independent provenance
check. Most apps are verified with their embedded `appinfo/signature.json`:
all signed file hashes must match, the RSA-PSS signature must verify, the
signing certificate must chain to the bundled Nextcloud code-signing root,
and the certificate common name must match the app ID. Apps without an
embedded app signature can use the Nextcloud App Store archive signature
instead; that archive signature is rechecked at build time.

Incomplete manifest stubs are rejected. New apps must be added through
`scripts/add-app.sh` so the manifest never gains a trusted checksum without
matching Nextcloud signing metadata.
