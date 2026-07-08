import { Flags, SfCommand } from '@salesforce/sf-plugins-core';
import { SfError } from '@salesforce/core';

import { ManagerClient, type ClaimResult } from '../../api/managerClient.js';

export default class Status extends SfCommand<ClaimResult> {
  public static readonly summary = 'Show whether a managed sandbox is ready.';

  public static readonly flags = {
    sandbox: Flags.string({
      char: 's',
      required: false,
      summary: 'Managed sandbox name.',
    }),
    template: Flags.string({
      char: 't',
      required: false,
      summary: 'Template name when the sandbox name is not known yet.',
    }),
    'fail-if-not-ready': Flags.boolean({
      required: false,
      summary: 'Exit with an error when the sandbox is not ready.',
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
    const { flags } = await this.parse(Status);
    this.validateTarget(flags.sandbox, flags.template);

    const result = await new ManagerClient(flags['target-org'], {
      allowSourceDeploy: flags.dev,
    }).status({
      sandbox: flags.sandbox,
      template: flags.template,
    });

    if (result.sandboxName) {
      this.log(`${result.sandboxName}: ${result.status}${result.ready ? ' (ready)' : ' (not ready)'}`);
    } else {
      this.log(`${result.templateName}: ${result.status}${result.ready ? ' (ready)' : ' (not ready)'}`);
      if (result.managementMode) {
        this.log(`Mode: ${result.managementMode}`);
      }
      if (result.totalManagedCount !== undefined) {
        this.log([
          `Available: ${result.availableCount ?? 0}`,
          `Claimed: ${result.claimedCount ?? 0}`,
          `Planned: ${result.plannedCount ?? 0}`,
          `Creating: ${result.creatingCount ?? 0}`,
          `Refreshing: ${result.refreshingCount ?? 0}`,
          `Deleting: ${result.deletingCount ?? 0}`,
          `Failed: ${result.failedCount ?? 0}`,
          `Unknown: ${result.unknownCount ?? 0}`,
          `Total: ${result.totalManagedCount ?? 0}`,
        ].join(', '));
      }
    }
    if (result.lastKnownRemoteStatus) {
      this.log(`Remote status: ${result.lastKnownRemoteStatus}`);
    }
    if (result.lastError) {
      this.warn(result.lastError);
    }
    if (flags['fail-if-not-ready'] && !result.ready) {
      throw new SfError(`Sandbox is not ready. Current status: ${result.status}.`, 'SandboxNotReady');
    }
    return result;
  }

  private validateTarget(sandbox?: string, template?: string): void {
    if (!sandbox && !template) {
      throw new SfError('Provide either --sandbox or --template.');
    }
    if (sandbox && template) {
      throw new SfError('Use either --sandbox or --template, not both.');
    }
  }
}
