#!/usr/bin/env node

import { execute } from '@oclif/core';

// Developers often run this file directly while testing the plugin locally.
// When Node executes this script, the Salesforce CLI binary name is already
// implicit, so this compatibility shim removes an accidentally repeated binary
// name and lets `bin/run.js sf sandbox-manager list` behave like
// `bin/run.js sandbox-manager list`.
if (process.argv[2] === 'sf' || process.argv[2] === 'sf-sandbox-manager') {
  process.argv.splice(2, 1);
}

await execute({ development: false, dir: import.meta.url });
