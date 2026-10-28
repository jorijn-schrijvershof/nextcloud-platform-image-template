# Contributing

This project is pre-1.0. Breaking changes are allowed when they reduce future
ambiguity, but they require migration notes, image tag bumps, and checks.

Public docs describe current state. Do not add non-public cluster details or
local hostnames to public docs.

For image changes:

- keep `build/apps.json` entries complete: version, URL, checksum, and signing
  metadata;
- use `build/scripts/add-app.sh` or `build/scripts/update-apps.sh` for app
  manifest changes;
- keep runtime helper paths stable unless the Helm chart contract is updated in
  the same release train;
- run the image contract check before release.
