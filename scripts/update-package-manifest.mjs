#!/usr/bin/env node
// Rewrites cli/src/packageManifest.ts to point at the given package version.
// Called by scripts/package-promote.sh; can also be run standalone:
//   node scripts/update-package-manifest.mjs <SubscriberPackageVersionId>

import { execSync } from 'node:child_process';
import { readFileSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';

const versionId = process.argv[2];
if (!versionId) {
  console.error('Usage: update-package-manifest.mjs <SubscriberPackageVersionId>');
  process.exit(1);
}

const devHub = process.env.SANDBOXMANAGER_DEV_HUB ?? 'myOrg';
const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const manifestPath = join(root, 'cli/src/packageManifest.ts');

const reportRaw = execSync(
  `sf package version report --package ${versionId} --target-dev-hub ${devHub} --json`,
  { encoding: 'utf8' },
);
const report = JSON.parse(reportRaw);
if (report.status !== 0) {
  console.error('sf package version report failed:', reportRaw);
  process.exit(1);
}

const { MajorVersion: major, MinorVersion: minor, PatchVersion: patch, BuildNumber: build } =
  report.result;

let manifest = readFileSync(manifestPath, 'utf8');

const idPattern = /subscriberPackageVersionId: '[^']*'/;
const versionPattern = /version: \{\s*major: \d+,\s*minor: \d+,\s*patch: \d+,\s*build: \d+,\s*\}/;

if (!idPattern.test(manifest) || !versionPattern.test(manifest)) {
  console.error(`Could not find expected fields in ${manifestPath} — check it wasn't restructured.`);
  process.exit(1);
}

manifest = manifest.replace(idPattern, `subscriberPackageVersionId: '${versionId}'`);
manifest = manifest.replace(
  versionPattern,
  `version: {\n    major: ${major},\n    minor: ${minor},\n    patch: ${patch},\n    build: ${build},\n  }`,
);

writeFileSync(manifestPath, manifest);

console.log(`Updated ${manifestPath}`);
console.log(`  subscriberPackageVersionId: ${versionId}`);
console.log(`  version: ${major}.${minor}.${patch}.${build}`);
