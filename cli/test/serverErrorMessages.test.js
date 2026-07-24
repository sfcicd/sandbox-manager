import assert from 'node:assert/strict';
import { test } from 'node:test';

import { ManagerClient } from '../dist/api/managerClient.js';

/**
 * Builds a ManagerClient whose Salesforce connection is replaced by a fake
 * that fails the package-version lookup (so requestWithPackageDiagnosis skips
 * straight to the real request) and whose request always rejects with the
 * given error, so we can exercise error unwrapping without touching a real org.
 */
function clientFailingRequestWith(error) {
  const client = new ManagerClient();
  client.connection = async () => ({
    tooling: {
      query: async () => {
        throw new Error('INSUFFICIENT_ACCESS');
      },
    },
    request: async () => {
      throw error;
    },
    getUsername: () => 'test-user',
  });
  return client;
}

test('unwraps the Apex REST error body into a clean, readable error', async () => {
  const error = new Error(
    JSON.stringify({ error: 'Claim limit reached for template dev4x1.', type: 'tro.SandboxManagerException' })
  );
  const client = clientFailingRequestWith(error);

  await assert.rejects(
    () => client.list(),
    (thrown) => {
      assert.equal(thrown.message, 'Claim limit reached for template dev4x1.');
      assert.equal(thrown.name, 'tro.SandboxManagerException');
      return true;
    }
  );
});

test('falls back to SandboxManagerServerError when the body has no type', async () => {
  const error = new Error(JSON.stringify({ error: 'Something went wrong.' }));
  const client = clientFailingRequestWith(error);

  await assert.rejects(
    () => client.list(),
    (thrown) => {
      assert.equal(thrown.message, 'Something went wrong.');
      assert.equal(thrown.name, 'SandboxManagerServerError');
      return true;
    }
  );
});

test('leaves non-JSON errors untouched', async () => {
  const error = new Error('ENOTFOUND some.host');
  const client = clientFailingRequestWith(error);

  await assert.rejects(
    () => client.list(),
    (thrown) => {
      assert.equal(thrown.message, 'ENOTFOUND some.host');
      return true;
    }
  );
});
