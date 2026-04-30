#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

cd "$ROOT_DIR"

patterns=(
  'api[_-]?key[[:space:]]*[:=]'
  'secret[[:space:]]*[:=]'
  'token[[:space:]]*[:=]'
  'password[[:space:]]*[:=]'
  'client_secret[[:space:]]*[:=]'
  'authorization:[[:space:]]*bearer'
  'AWS_ACCESS_KEY_ID'
  'AWS_SECRET_ACCESS_KEY'
  'DATABASE_URL'
  'DB_PASSWORD'
  'BEGIN (RSA|OPENSSH|EC|DSA|PRIVATE) KEY'
)

exclude_args=(
  --exclude-dir=.git
  --exclude-dir=.build
  --exclude-dir=.swiftpm
  --exclude-dir=DerivedData
  --exclude=Package.resolved
  --exclude=check-secrets.sh
)

found=0

for pattern in "${patterns[@]}"; do
  if grep -REIn "${exclude_args[@]}" "$pattern" .; then
    found=1
  fi
done

if [[ "$found" -eq 1 ]]; then
  echo "Potential secret found. Remove it or add a narrow false-positive exception."
  exit 1
fi

echo "No obvious secrets found."
