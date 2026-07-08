import { Flags, SfCommand } from '@salesforce/sf-plugins-core';
import { SfError } from '@salesforce/core';

import { ManagerClient, type ClaimResult } from '../../api/managerClient.js';

export default class Wait extends SfCommand<ClaimResult> {
  public static readonly summary = 'Wait until a managed sandbox is ready.';

  public static readonly flags = {
    sandbox: Flags.string({
      char: 's',
      required: true,
      summary: 'Managed sandbox name.',
    }),
    timeout: Flags.integer({
      required: false,
      default: 120,
      summary: 'Maximum time to wait in minutes.',
    }),
    interval: Flags.integer({
      required: false,
      default: 60,
      summary: 'Polling interval in seconds.',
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
    const { flags } = await this.parse(Wait);

    const client = new ManagerClient(flags['target-org'], {
      allowSourceDeploy: flags.dev,
    });
    const deadline = Date.now() + flags.timeout * 60 * 1000;
    let lastResult: ClaimResult | undefined;

    while (Date.now() <= deadline) {
      lastResult = await client.status({
        sandbox: flags.sandbox,
      });
      if (lastResult.ready) {
        this.log(`${lastResult.sandboxName}: ready`);
        return lastResult;
      }
      this.log(`${lastResult.sandboxName}: ${lastResult.status}; waiting ${flags.interval}s`);
      await this.sleep(flags.interval * 1000);
    }

    throw new SfError(
      `Timed out waiting for sandbox readiness. Last status: ${lastResult?.status ?? 'unknown'}.`,
      'SandboxWaitTimeout'
    );
  }

  private async sleep(milliseconds: number): Promise<void> {
    await new Promise((resolve) => {
      setTimeout(resolve, milliseconds);
    });
  }
}
