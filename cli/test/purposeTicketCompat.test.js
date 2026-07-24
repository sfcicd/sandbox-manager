import assert from 'node:assert/strict';
import { test } from 'node:test';

import { ManagerClient } from '../dist/api/managerClient.js';

/**
 * Builds a ManagerClient whose Salesforce connection is replaced by a fake
 * that fails the package-version lookup (so requestWithPackageDiagnosis skips
 * straight to the real request) and records the request body it receives, so
 * we can assert on the wire shape without touching a real org.
 */
function clientRecordingRequests(capturedBodies) {
  const client = new ManagerClient();
  client.connection = async () => ({
    tooling: {
      query: async () => {
        throw new Error('INSUFFICIENT_ACCESS');
      },
    },
    request: async (options) => {
      capturedBodies.push(JSON.parse(options.body));
      return { status: 'ok' };
    },
    getUsername: () => 'test-user',
  });
  return client;
}

test('claim() sends both purpose and the legacy ticket key with the same value', async () => {
  const bodies = [];
  const client = clientRecordingRequests(bodies);

  await client.claim({ template: 'dev4x1', purpose: 'ABC-123' });

  assert.equal(bodies.length, 1);
  assert.equal(bodies[0].purpose, 'ABC-123');
  assert.equal(bodies[0].ticket, 'ABC-123');
});

test('delete() sends both purpose and the legacy ticket key with the same value', async () => {
  const bodies = [];
  const client = clientRecordingRequests(bodies);

  await client.delete({ purpose: 'ABC-123' });

  assert.equal(bodies.length, 1);
  assert.equal(bodies[0].purpose, 'ABC-123');
  assert.equal(bodies[0].ticket, 'ABC-123');
});
