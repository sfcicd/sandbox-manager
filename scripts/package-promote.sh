#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Promotes a package version to Released and wires the CLI's
# packageManifest.ts to it in one step.
#
# Usage: scripts/package-promote.sh [<SubscriberPackageVersionId>]
#        (defaults to the id recorded by the last scripts/package-build.sh run)
# Env:   SANDBOXMANAGER_DEV_HUB (default: myOrg)

DEV_HUB="${SANDBOXMANAGER_DEV_HUB:-myOrg}"
IN_FILE=".tmp/package-version-create.json"

VERSION_ID="${1:-}"
if [[ -z "$VERSION_ID" ]]; then
  if [[ ! -f "$IN_FILE" ]]; then
    echo "No version id given and $IN_FILE not found." >&2
    echo "Usage: scripts/package-promote.sh <04t...>" >&2
    exit 1
  fi
  VERSION_ID=$(node -e "console.log(JSON.parse(require('fs').readFileSync('$IN_FILE','utf8')).result.SubscriberPackageVersionId)")
fi

echo "About to promote $VERSION_ID to Released on Dev Hub '$DEV_HUB'."
echo "This is IRREVERSIBLE: once released, no future build may reuse this major.minor.patch."
read -r -p "Have you already test-installed and manually verified this build? Continue? [y/N] " CONFIRM
if [[ "$CONFIRM" != "y" && "$CONFIRM" != "Y" ]]; then
  echo "Aborted."
  exit 1
fi

sf package version promote \
  --package "$VERSION_ID" \
  --target-dev-hub "$DEV_HUB" \
  --no-prompt \
  --json

node scripts/update-package-manifest.mjs "$VERSION_ID"

echo ""
echo "Done. Review the diff, then commit together (per docs/publishing.md):"
echo "  git add cli/src/packageManifest.ts sfdx-project.json"
echo "  git commit -m 'Promote SandboxManager <version> and wire CLI to it'"
echo ""
echo "Don't forget, if this release also includes CLI-side changes:"
echo "  - bump cli/package.json version"
echo "  - update CHANGELOG.md"
echo "  - npm publish (see docs/publishing.md)"
