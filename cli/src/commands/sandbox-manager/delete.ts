import { SfError } from '@salesforce/core';
import { Flags, SfCommand } from '@salesforce/sf-plugins-core';
import { stdin as input, stdout as output } from 'node:process';
import { createInterface } from 'node:readline/promises';

import { ManagerClient, type ClaimResult } from '../../api/managerClient.js';

export default class Delete extends SfCommand<ClaimResult> {
  public static readonly summary = 'Request deletion of a claimed sandbox.';

  public static readonly flags = {
    sandbox: Flags.string({
      char: 's',
      required: false,
      summary: 'Sandbox name to delete.',
    }),
    purpose: Flags.string({
      required: false,
      summary: 'Purpose reference for exactly one sandbox claimed by the current user.',
      // See claim.ts's --purpose flag for why --ticket is kept as an alias.
      aliases: ['ticket'],
      deprecateAliases: true,
    }),
    'no-prompt': Flags.boolean({
      required: false,
      summary: 'Skip the interactive delete confirmation.',
    }),
    'target-org': Flags.string({
      char: 'o',
      required: false,
      summary: 'CICD sandbox username or alias.',
    }),
    dev: Flags.boolean({
      required: false,
      summary: 'Development only: allow commands against a scratch org where source was pushed directly instead of installed as a package.',
    }),
  };

  public async run(): Promise<ClaimResult> {
    const { flags } = await this.parse(Delete);

    this.validateTarget(flags.sandbox, flags.purpose);
    const client = new ManagerClient(flags['target-org'], {
      allowSourceDeploy: flags.dev,
    });
    const sandboxName = flags.sandbox ?? await this.resolveSandboxNameForPurpose(client, flags.purpose);

    await this.confirmDelete(sandboxName, flags['no-prompt']);
    const result = await client.delete({ sandboxName });

    this.log(`Delete requested for sandbox: ${result.sandboxName ?? sandboxName}`);
    return result;
  }

  private validateTarget(sandbox?: string, purpose?: string): void {
    if (!sandbox && !purpose) {
      throw new SfError('Provide either --sandbox or --purpose.');
    }
    if (sandbox && purpose) {
      throw new SfError('Use either --sandbox or --purpose, not both.');
    }
  }

  private async resolveSandboxNameForPurpose(client: ManagerClient, purpose?: string): Promise<string> {
    if (!purpose) {
      throw new SfError('Purpose is required.');
    }
    const matchingClaims = (await client.mine()).filter((sandbox) => (
      sandbox.status === 'Claimed' && sandbox.purpose === purpose
    ));
    if (matchingClaims.length === 0) {
      throw new SfError(
        `No claimed sandbox for purpose ${purpose} belongs to your user.`,
        'SandboxDeletePurposeNotFound'
      );
    }
    if (matchingClaims.length > 1) {
      throw new SfError(
        `Purpose ${purpose} matches multiple claimed sandboxes: ${matchingClaims.map((sandbox) => sandbox.sandboxName).join(', ')}. Delete by sandbox name instead.`,
        'SandboxDeletePurposeAmbiguous'
      );
    }
    const sandboxName = matchingClaims[0].sandboxName;
    if (!sandboxName) {
      throw new SfError(`Purpose ${purpose} resolved to a claim without a sandbox name.`);
    }
    return sandboxName;
  }

  private async confirmDelete(sandboxName: string, noPrompt?: boolean): Promise<void> {
    if (noPrompt) {
      return;
    }
    if (!input.isTTY) {
      throw new SfError(
        `Delete confirmation requires an interactive terminal. Rerun with --no-prompt to delete ${sandboxName}.`,
        'SandboxDeletePromptRequired'
      );
    }

    const readline = createInterface({ input, output });
    try {
      const answer = await readline.question(`Type ${sandboxName} to confirm deletion: `);
      if (answer !== sandboxName) {
        throw new SfError('Delete cancelled.', 'SandboxDeleteCancelled');
      }
    } finally {
      readline.close();
    }
  }
}
