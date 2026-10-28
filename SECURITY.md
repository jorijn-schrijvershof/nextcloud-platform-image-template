# Security

Report security issues privately to the maintainer. Do not open public issues
with exploit details.

App tarballs are verified by checksum and Nextcloud signing metadata during the
Docker build. Do not add trusted checksums without matching provenance checks.

Runtime credentials must be supplied through Kubernetes Secrets by the Helm
chart or by the operator. Do not bake credentials, tokens, private hostnames, or
deployment-specific configuration into this image template.

The public companion image is a proof-of-concept reference. Production
operators should build and pin their own compliant image.
