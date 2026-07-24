#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Builds a validated SandboxManager unlocked package version and records the
# result for scripts/package-promote.sh to pick up.
#
# Usage: scripts/package-build.sh
# Env:   SANDBOXMANAGER_DEV_HUB (default: myOrg)

DEV_HUB="${SANDBOXMANAGER_DEV_HUB:-myOrg}"
DEFINITION_FILE="config/project-scratch-def.json"
OUT_FILE=".tmp/package-version-create.json"

# --definition-file is required: without it `sf package version create` uses a
# bare-minimum scratch org config that's missing Lightning Experience, which
# fails all four Lightning Record Pages with a confusing "invalid object type"
# error. See docs/publishing.md.
INSTALLATION_KEY=$(grep -oE "installationKey: '[^']*'" cli/src/packageManifest.ts | sed -E "s/installationKey: '([^']*)'/\1/")
if [[ -z "$INSTALLATION_KEY" ]]; then
  echo "Could not read installationKey from cli/src/packageManifest.ts" >&2
  exit 1
fi

mkdir -p .tmp

echo "Building validated SandboxManager package version on Dev Hub '$DEV_HUB'..."
echo "(Spins up an ephemeral scratch org, deploys, and runs Apex tests — can take 10-20+ minutes.)"
echo ""

sf package version create \
  --package SandboxManager \
  --installation-key "$INSTALLATION_KEY" \
  --target-dev-hub "$DEV_HUB" \
  --definition-file "$DEFINITION_FILE" \
  --wait 60 \
  --code-coverage \
  --json | tee "$OUT_FILE"

STATUS=$(node -e "console.log(JSON.parse(require('fs').readFileSync('$OUT_FILE','utf8')).status)")
if [[ "$STATUS" != "0" ]]; then
  echo "" >&2
  echo "Package version create failed — see $OUT_FILE for details." >&2
  exit 1
fi

SUBSCRIBER_ID=$(node -e "console.log(JSON.parse(require('fs').readFileSync('$OUT_FILE','utf8')).result.SubscriberPackageVersionId)")
VERSION=$(node -e "const r=JSON.parse(require('fs').readFileSync('$OUT_FILE','utf8')).result; console.log(\`\${r.MajorVersion}.\${r.MinorVersion}.\${r.PatchVersion}.\${r.BuildNumber}\`)")

echo ""
echo "Built package version $VERSION -> $SUBSCRIBER_ID"
echo "Recorded in $OUT_FILE"
echo ""
echo "Next: install it on a real org and test it manually. When you're happy, run:"
echo "  scripts/package-promote.sh"
