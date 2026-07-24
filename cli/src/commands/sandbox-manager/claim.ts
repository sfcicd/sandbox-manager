import { spawn } from 'node:child_process';

import { Flags, SfCommand } from '@salesforce/sf-plugins-core';

import { ManagerClient, type ClaimResult } from '../../api/managerClient.js';

const DEFAULT_SANDBOX_LOGIN_URL = 'https://test.salesforce.com';

export default class Claim extends SfCommand<ClaimResult> {
  public static readonly summary = 'Claim an available sandbox from a template pool.';

  public static readonly flags = {
    template: Flags.string({
      char: 't',
      required: true,
      summary: 'Template name to claim from.',
    }),
    purpose: Flags.string({
      required: true,
      summary: 'Purpose reference (ticket, project, task, etc.) identifying why this sandbox is claimed.',
      // --ticket is the pre-rename flag name. Kept working indefinitely for
      // existing scripts/CI configs; --purpose is the name shown in help and
      // used in new docs/examples going forward.
      aliases: ['ticket'],
      deprecateAliases: true,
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
    alias: Flags.string({
      char: 'a',
      required: false,
      summary: 'Alias to assign after a newly claimed sandbox, via an interactive sf org login web.',
      description:
        'Only runs for a fresh claim, not when the purpose already had a claim. Uses the claimed ' +
        "sandbox's own login URL when Production My Domain is configured on the control record, " +
        `otherwise falls back to ${DEFAULT_SANDBOX_LOGIN_URL}. Skipped entirely when --json is set, ` +
        "since it opens an interactive browser window that a scripted/CI caller can't respond to.",
    }),
  };

  public async run(): Promise<ClaimResult> {
    const { flags } = await this.parse(Claim);
    const result = await new ManagerClient(flags['target-org'], {
      allowSourceDeploy: flags.dev,
    }).claim({
      template: flags.template,
      purpose: flags.purpose,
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

    if (flags.alias && !result.alreadyClaimed) {
      await this.loginAndSetAlias(flags.alias, result);
    }

    return result;
  }

  /**
   * Logs into the freshly claimed sandbox and assigns the given alias, via the
   * same interactive `sf org login web` flow a user would run manually. Never
   * fails the command: the claim itself already succeeded, so a login problem
   * is reported as a warning with the manual command to retry, not an error.
   */
  private async loginAndSetAlias(alias: string, result: ClaimResult): Promise<void> {
    if (this.jsonEnabled()) {
      this.warn(
        `Skipped login for alias '${alias}' because --json is set (it needs an interactive browser). ` +
          `Run manually: sf org login web --alias ${alias} --instance-url ${result.loginUrl ?? DEFAULT_SANDBOX_LOGIN_URL}`
      );
      return;
    }

    const instanceUrl = result.loginUrl ?? DEFAULT_SANDBOX_LOGIN_URL;
    this.log(`Logging in to ${result.sandboxName} (${instanceUrl}) and setting alias '${alias}'...`);
    try {
      await this.runLoginWeb(alias, instanceUrl);
      this.log(`Logged in. Use --target-org ${alias} to run commands against ${result.sandboxName}.`);
    } catch (error) {
      const details = error instanceof Error ? error.message : String(error);
      this.warn(
        `${result.sandboxName} was claimed successfully, but the login did not complete: ${details}\n` +
          `Log in manually: sf org login web --alias ${alias} --instance-url ${instanceUrl}`
      );
    }
  }

  /**
   * Runs `sf org login web` as a subprocess using the very Salesforce CLI that
   * is executing this command, mirroring the pattern `install.ts` uses for
   * `sf package install` so the login runs on the same CLI the user launched.
   */
  private async runLoginWeb(alias: string, instanceUrl: string): Promise<void> {
    const args = [process.argv[1], 'org', 'login', 'web', '--alias', alias, '--instance-url', instanceUrl];

    await new Promise<void>((resolve, reject) => {
      const child = spawn(process.execPath, args, { stdio: 'inherit' });
      child.on('error', (error) => {
        reject(new Error(`Failed to launch sf org login web: ${error.message}`));
      });
      child.on('close', (code) => {
        if (code === 0) {
          resolve();
        } else {
          reject(new Error(`sf org login web exited with code ${code ?? 'unknown'}`));
        }
      });
    });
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
