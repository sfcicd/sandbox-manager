#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Runs the mechanical pre-publish checklist from docs/publishing.md and prints
# the final `npm publish` command — it does NOT publish. Publishing is a
# public, irreversible action and stays a deliberate manual step.
#
# Usage: scripts/cli-prepublish-check.sh

echo "== Building CLI =="
npm --workspace cli run build

echo ""
echo "== Linting =="
npm --workspace cli run lint

echo ""
echo "== Testing =="
npm --workspace cli run test

echo ""
echo "== Package contents (dry run) =="
npm --workspace cli pack --dry-run

echo ""
echo "== npm identity & registry =="
echo -n "npm whoami: "
npm whoami
echo -n "registry:   "
npm config get registry

echo ""
echo "== packageManifest.ts wired version =="
grep -A5 "subscriberPackageVersionId\|version: {" cli/src/packageManifest.ts | head -8

CLI_VERSION=$(node -e "console.log(require('./cli/package.json').version)")

echo ""
echo "== Checklist (manual) =="
echo "  [ ] CHANGELOG.md: [Unreleased] renamed to [$CLI_VERSION] - $(date +%Y-%m-%d)"
echo "  [ ] LICENSE and NOTICE present in the file list above"
echo "  [ ] No org-specific artifacts in the file list above"
echo "  [ ] packageManifest.ts above points at the intended, promoted package version"
echo ""
echo "If everything looks right, publish manually:"
echo ""
echo "  cd cli && npm publish --access public"
echo ""
echo "Then tag the release:"
echo "  git tag cli-v$CLI_VERSION"
echo "  git push origin cli-v$CLI_VERSION"
