import assert from 'node:assert/strict';
import { test } from 'node:test';

import { ManagerClient } from '../dist/api/managerClient.js';
import { packageManifest } from '../dist/packageManifest.js';

/**
 * Builds a ManagerClient whose Salesforce connection is replaced by a fake
 * that answers the SubscriberPackageVersion verification query, so we can
 * exercise the pinned-package integrity check without touching a real org.
 */
function clientAnswering(records) {
  const client = new ManagerClient();
  client.connection = async () => ({
    tooling: {
      query: async () => ({ records }),
    },
  });
  return client;
}

test('accepts a version id that belongs to the pinned package', async () => {
  const client = clientAnswering([
    { SubscriberPackageId: packageManifest.subscriberPackageId },
  ]);
  await client.assertPinnedVersionBelongsToPinnedPackage();
});

test('accepts the pinned package id in 15-character form', async () => {
  const client = clientAnswering([
    { SubscriberPackageId: packageManifest.subscriberPackageId.slice(0, 15) },
  ]);
  await client.assertPinnedVersionBelongsToPinnedPackage();
});

test('rejects a version id that belongs to a different package', async () => {
  const client = clientAnswering([
    { SubscriberPackageId: '033000000000FakeAA' },
  ]);
  await assert.rejects(
    () => client.assertPinnedVersionBelongsToPinnedPackage(),
    (error) => {
      assert.equal(error.name, 'SandboxManagerPackageMismatch');
      assert.match(error.message, /Refusing to install/);
      return true;
    }
  );
});

test('fails closed when the version cannot be found on the org', async () => {
  const client = clientAnswering([]);
  await assert.rejects(
    () => client.assertPinnedVersionBelongsToPinnedPackage(),
    (error) => {
      assert.equal(error.name, 'SandboxManagerPackageVerificationFailed');
      return true;
    }
  );
});

test('fails closed when the verification query itself fails', async () => {
  const client = new ManagerClient();
  client.connection = async () => {
    throw new Error('INSUFFICIENT_ACCESS');
  };
  await assert.rejects(
    () => client.assertPinnedVersionBelongsToPinnedPackage(),
    (error) => {
      assert.equal(error.name, 'SandboxManagerPackageVerificationFailed');
      assert.match(error.message, /INSUFFICIENT_ACCESS/);
      return true;
    }
  );
});
