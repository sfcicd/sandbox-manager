import assert from 'node:assert/strict';
import { test } from 'node:test';

import { ManagerClient } from '../dist/api/managerClient.js';
import { packageManifest } from '../dist/packageManifest.js';

const required = packageManifest.version;

/**
 * Builds a ManagerClient whose Salesforce connection is replaced by a fake that
 * returns the given InstalledSubscriberPackage records, so we can exercise the
 * min-version decision logic without touching a real org.
 */
function clientReturning(records) {
  const client = new ManagerClient();
  // `connection` is private in TS but a plain method at runtime.
  client.connection = async () => ({
    tooling: {
      query: async () => ({ records }),
    },
  });
  return client;
}

function packageRecord(version) {
  return {
    SubscriberPackage: {
      Name: packageManifest.packageName,
      NamespacePrefix: packageManifest.namespace,
    },
    SubscriberPackageVersion: {
      MajorVersion: version.major,
      MinorVersion: version.minor,
      PatchVersion: version.patch,
      BuildNumber: version.build,
    },
  };
}

test('reports not installed when no matching package is present', async () => {
  const status = await clientReturning([]).installedPackageStatus();
  assert.equal(status.determined, true);
  assert.equal(status.installed, false);
  assert.equal(status.upToDate, false);
});

test('exact required version is up to date', async () => {
  const status = await clientReturning([packageRecord(required)]).installedPackageStatus();
  assert.equal(status.installed, true);
  assert.equal(status.upToDate, true);
});

test('a newer installed version still counts as up to date', async () => {
  const newer = { ...required, build: required.build + 1 };
  const status = await clientReturning([packageRecord(newer)]).installedPackageStatus();
  assert.equal(status.upToDate, true);
});

test('an older installed version is not up to date', async () => {
  const older = { ...required, build: Math.max(0, required.build - 1) };
  // Only meaningful when the required build is > 0; otherwise drop a patch.
  const stale = required.build > 0 ? older : { ...required, minor: Math.max(0, required.minor - 1) };
  const status = await clientReturning([packageRecord(stale)]).installedPackageStatus();
  assert.equal(status.installed, true);
  assert.equal(status.upToDate, false);
});

test('reports undetermined when the package query fails', async () => {
  const client = new ManagerClient();
  client.connection = async () => {
    throw new Error('INSUFFICIENT_ACCESS');
  };
  const status = await client.installedPackageStatus();
  assert.equal(status.determined, false);
  assert.equal(status.upToDate, false);
});

test('ignores packages from a different namespace', async () => {
  const foreign = packageRecord(required);
  foreign.SubscriberPackage.NamespacePrefix = 'other';
  const status = await clientReturning([foreign]).installedPackageStatus();
  assert.equal(status.installed, false);
});
