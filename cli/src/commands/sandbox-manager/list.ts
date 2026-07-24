import { Flags, SfCommand } from '@salesforce/sf-plugins-core';

import { ManagerClient, type ClaimResult } from '../../api/managerClient.js';

export default class List extends SfCommand<ClaimResult[]> {
  public static readonly summary = 'List sandbox pool availability.';

  public static readonly flags = {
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

  public async run(): Promise<ClaimResult[]> {
    const { flags } = await this.parse(List);
    const result = await new ManagerClient(flags['target-org'], {
      allowSourceDeploy: flags.dev,
    }).list();
    this.table({
      data: result,
      columns: [
        { key: 'templateName', name: 'Template' },
        { key: 'sandboxName', name: 'Sandbox' },
        { key: 'status', name: 'Status' },
        { key: 'purpose', name: 'Purpose' },
        { key: 'claimedByName', name: 'Claimed By' },
      ],
    });
    return result;
  }
}
