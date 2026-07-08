import { Flags, SfCommand } from '@salesforce/sf-plugins-core';

import { ManagerClient, type ClaimResult } from '../../api/managerClient.js';

export default class Claim extends SfCommand<ClaimResult> {
  public static readonly summary = 'Claim an available sandbox from a template pool.';

  public static readonly flags = {
    template: Flags.string({
      char: 't',
      required: true,
      summary: 'Template name to claim from.',
    }),
    ticket: Flags.string({
      required: true,
      summary: 'Ticket or work item reference.',
    }),
    description: Flags.string({
      char: 'd',
      required: false,
      summary: 'Short description of the work.',
    }),
    force: Flags.boolean({
      required: false,
      summary: 'Claim even when the pool cannot currently replenish the sandbox because production license capacity is exhausted.',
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
    const { flags } = await this.parse(Claim);
    const result = await new ManagerClient(flags['target-org'], {
      allowSourceDeploy: flags.dev,
    }).claim({
      template: flags.template,
      ticket: flags.ticket,
      description: flags.description,
      force: flags.force,
    });

    if (result.alreadyClaimed) {
      this.log(`Already claimed since ${this.formatClaimedAt(result.claimedAt)}: ${result.sandboxName}`);
    } else {
      this.log(`Claimed now: ${result.sandboxName}`);
    }
    if (result.capacityWarning) {
      this.warn(result.capacityWarning);
    }
    return result;
  }

  private formatClaimedAt(claimedAt?: string): string {
    if (!claimedAt) {
      return 'unknown time';
    }
    const parsed = new Date(claimedAt);
    if (Number.isNaN(parsed.getTime())) {
      return claimedAt;
    }
    return parsed.toISOString();
  }
}
