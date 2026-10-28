# Custom CA Certificates

This image template can install private runtime trust roots during the Docker
build. Put one PEM-encoded CA certificate per `.crt` or `.pem` file in
`build/ca-certificates/`.

Each file must contain exactly one PEM certificate. Multi-cert files fail the
build, and files with extra PEM blocks or non-certificate content outside the
certificate fail the build.

Public CA roots are not bundled by this feature. Public trust roots come from
Debian's `ca-certificates` package. The app-signing trust root at
`build/codesigning/root.crt` is unrelated to runtime TLS trust and must not be
used as a custom CA input.

The installer normalizes each custom certificate, runs `update-ca-certificates`,
then verifies the installed certificate by SHA-256 fingerprint against the
generated CA bundle.

Example build and contract check:

```sh
docker build -t nextcloud-platform-image-template:ca-test .
docker run --rm nextcloud-platform-image-template:ca-test check-image-contract.sh
```
