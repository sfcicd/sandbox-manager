import { spawn } from 'node:child_process';

import { Flags, SfCommand } from '@salesforce/sf-plugins-core';
import { SfError } from '@salesforce/core';

import { ManagerClient } from '../../api/managerClient.js';
import { packageManifest } from '../../packageManifest.js';

export type InstallResult = {
  action: 'installed' | 'upgraded' | 'already-current' | 'unknown';
  packageVersionId: string;
  requiredVersion: string;
  installedVersion?: string;
};

/**
 * Installs (or upgrades) the Sandbox Manager unlocked package on the CICD
 * sandbox to at least the version this CLI build requires.
 *
 * The command is idempotent: when the org already has a new-enough version it
 * does nothing and exits successfully, so projects can safely run it as part of
 * their CI bootstrap. The pinned package version id and its installation key are
 * baked into the CLI (see packageManifest.ts), so callers never supply them.
 */
export default class Install extends SfCommand<InstallResult> {
  public static readonly summary =
    'Install or upgrade the Sandbox Manager package on the CICD sandbox to the version this CLI requires.';

  public static readonly description =
    'Idempotent: if the org already has a new-enough package version, nothing is installed. ' +
    'The required package version and its installation key are embedded in the CLI, so no key is needed.';

  public static readonly examples = [
    '<%= config.bin %> <%= command.id %> --target-org my-cicd-sandbox',
    '<%= config.bin %> <%= command.id %> --target-org my-cicd-sandbox --wait 45',
  ];

  public static readonly flags = {
    'target-org': Flags.string({
      char: 'o',
      required: false,
      summary: 'CICD sandbox username or alias. Defaults to the configured default org.',
    }),
    wait: Flags.integer({
      char: 'w',
      required: false,
      default: 30,
      summary: 'Number of minutes to wait for the package install to complete.',
    }),
    force: Flags.boolean({
      required: false,
      summary: 'Run the install even when the CLI already sees a new-enough version installed.',
    }),
  };

  public async run(): Promise<InstallResult> {
    const { flags } = await this.parse(Install);

    if (packageManifest.subscriberPackageVersionId.startsWith('<')) {
      throw new SfError(
        'No Sandbox Manager package version has been wired into this CLI build yet. ' +
          'Create a package version and update cli/src/packageManifest.ts first.',
        'SandboxManagerPackageNotWired'
      );
    }

    const requiredVersion = this.requiredVersionLabel();
    const client = new ManagerClient(flags['target-org']);

    // The pinned 04t version id must belong to the one pinned package (033).
    // This blocks installs of foreign packages via a swapped version id and
    // fails closed when the org cannot answer the verification query.
    await client.assertPinnedVersionBelongsToPinnedPackage();

    const status = await client.installedPackageStatus();

    if (status.determined && status.upToDate && !flags.force) {
      this.log(
        `${packageManifest.packageName} ${status.installedVersionLabel} is already installed ` +
          `and meets the required ${requiredVersion}. Nothing to do.`
      );
      return {
        action: 'already-current',
        packageVersionId: packageManifest.subscriberPackageVersionId,
        requiredVersion,
        installedVersion: status.installedVersionLabel,
      };
    }

    const upgrading = status.determined && status.installed;
    if (upgrading) {
      this.log(
        `Upgrading ${packageManifest.packageName} from ${status.installedVersionLabel} to ${requiredVersion}...`
      );
    } else if (status.determined) {
      this.log(`Installing ${packageManifest.packageName} ${requiredVersion}...`);
    } else {
      this.log(
        `Could not verify the installed ${packageManifest.packageName} version; ` +
          'attempting the install and letting Salesforce report the result...'
      );
    }

    await this.runPackageInstall(flags['target-org'], flags.wait);

    this.log(`${packageManifest.packageName} ${requiredVersion} is installed.`);
    return {
      action: upgrading ? 'upgraded' : status.determined ? 'installed' : 'unknown',
      packageVersionId: packageManifest.subscriberPackageVersionId,
      requiredVersion,
      installedVersion: status.installedVersionLabel,
    };
  }

  /**
   * Runs `sf package install` as a subprocess using the very Salesforce CLI that
   * is executing this command (via `process.execPath` and `process.argv[1]`)
   * rather than whichever `sf` happens to be first on the PATH. This keeps the
   * install on the same CLI version and install location the user already
   * launched, avoiding surprises from a different global `sf`.
   */
  private async runPackageInstall(targetOrg: string | undefined, wait: number): Promise<void> {
    const args = [
      process.argv[1],
      'package',
      'install',
      '--package',
      packageManifest.subscriberPackageVersionId,
      '--wait',
      String(wait),
      '--security-type',
      'AdminsOnly',
      '--no-prompt',
    ];
    if (packageManifest.installationKey) {
      args.push('--installation-key', packageManifest.installationKey);
    }
    if (targetOrg) {
      args.push('--target-org', targetOrg);
    }

    await new Promise<void>((resolve, reject) => {
      const child = spawn(process.execPath, args, { stdio: 'inherit' });
      child.on('error', (error) => {
        reject(new SfError(`Failed to launch package install: ${error.message}`, 'SandboxManagerInstallSpawnFailed'));
      });
      child.on('close', (code) => {
        if (code === 0) {
          resolve();
        } else {
          reject(
            new SfError(
              `Package install failed (sf package install exited with code ${code ?? 'unknown'}).`,
              'SandboxManagerInstallFailed'
            )
          );
        }
      });
    });
  }

  private requiredVersionLabel(): string {
    const { major, minor, patch, build } = packageManifest.version;
    return [major, minor, patch, build].join('.');
  }
}
