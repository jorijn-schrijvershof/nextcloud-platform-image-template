# Release

This checklist is the publication gate for the image-template repository.

## Image Checks

The proof-of-concept companion image and any production image template output
must satisfy the runtime image contract.

```bash
sh -n build/scripts/*.sh
docker build -t nextcloud-poc:32.0.10-1 .
docker run --rm nextcloud-poc:32.0.10-1 /usr/local/bin/check-image-contract.sh
```

There is no CI and no image is pushed to a registry. Run these checks locally.

Expected contract-check output includes:

```text
image contract OK
```

## App Manifest Checks

```bash
bash build/scripts/test-app-signing-workflow.sh
```

The Docker build also verifies app archive checksums and Nextcloud code
signatures through `build/scripts/install-apps.sh`.

## Current Release Inputs

- Nextcloud target: 32.0.10.
- Example image tag: `32.0.10-1`.
- Image policy: production operators build their own compliant image; the
  companion image is a proof-of-concept reference.
