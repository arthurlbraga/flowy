# Security

Flowy is intended to be a public repository. Do not commit credentials, private keys, local environment files, provisioning profiles, signing certificates, analytics tokens, or API secrets.

## Local Secrets

Use untracked local files for machine-specific configuration. If an example is useful, commit a redacted `.env.example` file instead of a real `.env` file.

## Checks

Run this before pushing:

```sh
./scripts/check-secrets.sh
```

The GitHub Actions workflow runs the same check on pushes to `main` and on pull requests.
