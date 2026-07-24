import { Connection, Org, SfError } from '@salesforce/core';

import { packageManifest } from '../packageManifest.js';

/**
 * Thin client around the packaged Apex REST API in the CICD sandbox.
 *
 * The CLI never talks to production directly. It authenticates only to the CICD
 * sandbox and lets the package perform production Tooling API calls through the
 * configured Named Credential.
 */
export type ClaimOptions = {
  template: string;
  purpose: string;
  description?: string;
  force?: boolean;
};

export type DeleteOptions = {
  sandboxName?: string;
  purpose?: string;
};

export type ClaimResult = {
  sandboxInstanceId?: string;
  templateName?: string;
  sandboxName?: string;
  loginUrl?: string;
  status: string;
  ready?: boolean;
  /** @deprecated Pre-rename field name, still populated. Prefer `purpose`. */
  ticket?: string;
  purpose?: string;
  description?: string;
  claimedByName?: string;
  claimedAt?: string;
  lastKnownRemoteStatus?: string;
  lastSyncAt?: string;
  lastError?: string;
  forced?: boolean;
  capacityWarning?: string;
  alreadyClaimed?: boolean;
  managementMode?: string;
  availableCount?: number;
  claimedCount?: number;
  plannedCount?: number;
  creatingCount?: number;
  refreshingCount?: number;
  deletingCount?: number;
  failedCount?: number;
  unknownCount?: number;
  totalManagedCount?: number;
};

export type ManagerClientOptions = {
  allowSourceDeploy?: boolean;
};

type InstalledPackageRecord = {
  SubscriberPackage?: {
    Name?: string;
    NamespacePrefix?: string;
  };
  SubscriberPackageVersion?: {
    MajorVersion?: number;
    MinorVersion?: number;
    PatchVersion?: number;
    BuildNumber?: number;
  };
};

type QueryResult<T> = {
  records?: T[];
};

type PackageCheck = {
  installedPackage?: InstalledPackageRecord;
  verified: boolean;
};

/**
 * Result of inspecting the target org for the Sandbox Manager package, used by
 * the `install` command to decide whether an install/upgrade is required.
 *
 * `determined` is false when the connected user cannot query installed packages
 * (or the query fails); callers should then attempt the install and let the
 * package tooling report the authoritative outcome instead of trusting a guess.
 */
export type InstalledPackageStatus = {
  determined: boolean;
  installed: boolean;
  upToDate: boolean;
  installedVersionLabel?: string;
  requiredVersionLabel: string;
};

export class ManagerClient {
  public constructor(
    private readonly targetOrg?: string,
    private readonly options: ManagerClientOptions = {}
  ) {}

  public async claim(options: ClaimOptions): Promise<ClaimResult> {
    return this.post<ClaimResult>('claim', {
      templateName: options.template,
      purpose: options.purpose,
      // Also send the legacy "ticket" key so this CLI keeps working against
      // an older, not-yet-upgraded package version that only recognizes it.
      ticket: options.purpose,
      description: options.description,
      force: options.force,
    });
  }

  public async delete(options: DeleteOptions): Promise<ClaimResult> {
    if (!options.sandboxName && !options.purpose) {
      throw new SfError('Sandbox name or purpose is required.');
    }
    return this.post<ClaimResult>('delete', {
      sandboxName: options.sandboxName,
      purpose: options.purpose,
      ticket: options.purpose,
    });
  }

  public async list(): Promise<ClaimResult[]> {
    return this.get<ClaimResult[]>('list');
  }

  public async mine(): Promise<ClaimResult[]> {
    return this.get<ClaimResult[]>('mine');
  }

  /**
   * Inspects the target org and reports whether the Sandbox Manager package is
   * installed and at least the version this CLI build requires. Reuses the same
   * detection and version-comparison logic the runtime diagnosis relies on, so
   * the `install` command and the "package missing/outdated" errors never drift.
   */
  public async installedPackageStatus(): Promise<InstalledPackageStatus> {
    const requiredVersionLabel = this.requiredVersionLabel();
    try {
      const connection = await this.connection();
      const installedPackage = await this.findInstalledPackage(connection);
      if (!installedPackage) {
        return { determined: true, installed: false, upToDate: false, requiredVersionLabel };
      }
      return {
        determined: true,
        installed: true,
        upToDate: !this.isOlderThanRequired(installedPackage),
        installedVersionLabel: this.versionLabel(installedPackage),
        requiredVersionLabel,
      };
    } catch {
      // Low-privilege users cannot query installed packages, and the query can
      // fail transiently. Report "undetermined" so the caller installs anyway
      // and lets the package tooling produce the authoritative result.
      return { determined: false, installed: false, upToDate: false, requiredVersionLabel };
    }
  }

  /**
   * Verifies on the target org that the pinned SubscriberPackageVersion (04t)
   * really is a version of the one SubscriberPackage (033) this CLI is allowed
   * to install. Package versions can only be created on the Dev Hub that owns
   * the package and its globally unique namespace, so this check guarantees
   * the version id cannot be silently swapped for a version of a different
   * package. The check fails closed: when the org cannot answer the query,
   * the install is aborted rather than performed unverified.
   */
  public async assertPinnedVersionBelongsToPinnedPackage(): Promise<void> {
    const versionId = packageManifest.subscriberPackageVersionId;
    const keyFilter = packageManifest.installationKey
      ? ` AND InstallationKey = '${packageManifest.installationKey}'`
      : '';
    const soql =
      `SELECT SubscriberPackageId FROM SubscriberPackageVersion WHERE Id = '${versionId}'${keyFilter}`;

    let records: Array<{ SubscriberPackageId?: string }> | undefined;
    try {
      const connection = await this.connection();
      const result = await connection.tooling.query(soql) as QueryResult<{ SubscriberPackageId?: string }>;
      records = result.records;
    } catch (error) {
      const details = error instanceof Error ? error.message : String(error);
      throw new SfError(
        `Could not verify that package version ${versionId} belongs to ${packageManifest.packageName} ` +
          `(${packageManifest.subscriberPackageId}). The install was aborted because unverified package ` +
          `versions are never installed.\nVerification error: ${details}`,
        'SandboxManagerPackageVerificationFailed'
      );
    }

    const subscriberPackageId = records?.[0]?.SubscriberPackageId;
    if (!subscriberPackageId) {
      throw new SfError(
        `Package version ${versionId} was not found or is not visible to this org, so it cannot be ` +
          'verified. The install was aborted.',
        'SandboxManagerPackageVerificationFailed'
      );
    }
    if (!this.sameSalesforceId(subscriberPackageId, packageManifest.subscriberPackageId)) {
      throw new SfError(
        `SECURITY: package version ${versionId} belongs to package ${subscriberPackageId}, not to ` +
          `${packageManifest.packageName} (${packageManifest.subscriberPackageId}). Refusing to install. ` +
          'If you did not edit packageManifest.ts yourself, treat this CLI build as compromised.',
        'SandboxManagerPackageMismatch'
      );
    }
  }

  /** Compares two Salesforce ids independent of 15- vs 18-character form. */
  private sameSalesforceId(left: string, right: string): boolean {
    return left.slice(0, 15) === right.slice(0, 15);
  }

  public async status(options: { sandbox?: string; template?: string }): Promise<ClaimResult> {
    const params = new URLSearchParams();
    if (options.sandbox) {
      params.set('sandbox', options.sandbox);
    }
    if (options.template) {
      params.set('template', options.template);
    }
    const suffix = params.toString() ? `?${params.toString()}` : '';
    return this.get<ClaimResult>(`status${suffix}`);
  }

  private async get<T>(action: string): Promise<T> {
    const connection = await this.connection();
    return this.requestWithPackageDiagnosis(connection, () => connection.request<T>(this.path(action)));
  }

  private async post<T>(action: string, body: unknown): Promise<T> {
    const connection = await this.connection();
    return this.requestWithPackageDiagnosis(connection, () => connection.request<T>({
      method: 'POST',
      url: this.path(action),
      body: JSON.stringify(body),
      headers: {
        'content-type': 'application/json',
      },
    }));
  }

  private async connection(): Promise<Connection> {
    const org = await Org.create({ aliasOrUsername: this.targetOrg });
    return org.getConnection();
  }

  private path(action: string): string {
    return `/services/apexrest/${packageManifest.namespace}/sandbox-manager/v1/${action}`;
  }

  /**
   * Converts the most common "package missing or old" failure into an actionable
   * CLI error. A raw Apex REST 404 is technically correct, but it leaves users
   * guessing whether they picked the wrong org, forgot the package installation,
   * or are running a CLI that expects a newer package contract.
   */
  private async requestWithPackageDiagnosis<T>(connection: Connection, request: () => Promise<T>): Promise<T> {
    const packageCheck = await this.compatibleInstalledPackageOrUndefined(connection);

    try {
      const result = await request();
      this.assertSourceDeployAllowedWhenNoPackage(connection, packageCheck);
      return result;
    } catch (error) {
      if (this.looksLikeMissingPackageEndpoint(error)) {
        throw new SfError(
          await this.packageInstallMessage(connection),
          'SandboxManagerPackageMissingOrOutdated'
        );
      }

      throw this.parseServerError(error) ?? error;
    }
  }

  /**
   * Unwraps the Apex REST error body (`SandboxManagerRestResource.writeError`
   * returns `{ error, type }`) into a clean SfError.
   *
   * jsforce's generic error parser only recognizes Salesforce's own
   * `{ message, errorCode }` shape (or an array of those). Our shape doesn't
   * match, so jsforce falls back to using the raw HTTP response body text as
   * the thrown error's `message` - without this, every claim/delete/etc.
   * failure would print that raw JSON blob instead of a readable message
   * whenever the command runs without --json.
   */
  private parseServerError(error: unknown): SfError | undefined {
    const rawMessage = error instanceof Error ? error.message : undefined;
    if (!rawMessage) {
      return undefined;
    }

    let parsed: { error?: unknown; type?: unknown };
    try {
      parsed = JSON.parse(rawMessage) as { error?: unknown; type?: unknown };
    } catch {
      return undefined;
    }

    if (typeof parsed.error !== 'string') {
      return undefined;
    }
    const name = typeof parsed.type === 'string' ? parsed.type : 'SandboxManagerServerError';
    return new SfError(parsed.error, name);
  }

  private async compatibleInstalledPackageOrUndefined(connection: Connection): Promise<PackageCheck> {
    try {
      const installedPackage = await this.findInstalledPackage(connection);
      if (installedPackage && this.isOlderThanRequired(installedPackage)) {
        throw new SfError(
          this.packageUpdateMessage(connection, installedPackage),
          'SandboxManagerPackageMissingOrOutdated'
        );
      }
      return { installedPackage, verified: true };
    } catch (error) {
      if (error instanceof SfError && error.name === 'SandboxManagerPackageMissingOrOutdated') {
        throw error;
      }
      // Some developer scratch orgs have the source deployed without an installed
      // subscriber package, and some low-privilege users cannot query installed
      // packages. In both cases the REST call itself is still the source of truth;
      // if it fails, the catch block below performs the detailed diagnosis.
      return { verified: false };
    }
  }

  private assertSourceDeployAllowedWhenNoPackage(
    connection: Connection,
    packageCheck: PackageCheck
  ): void {
    if (!packageCheck.verified || packageCheck.installedPackage || this.allowsSourceDeploy()) {
      return;
    }

    const orgLabel = this.targetOrg ?? connection.getUsername() ?? 'the target org';
    throw new SfError(
      [
        `The Sandbox Manager REST API is reachable in ${orgLabel}, but ${packageManifest.packageName} is not installed as a package.`,
        'This usually means the source was pushed directly to a scratch org.',
        'For development only, rerun with --dev.',
        'For shared CICD sandboxes, install or update the unlocked package instead.',
      ].join('\n'),
      'SandboxManagerSourceDeployNotExplicitlyAllowed'
    );
  }

  private looksLikeMissingPackageEndpoint(error: unknown): boolean {
    const details = JSON.stringify(error);
    return details.includes('404') ||
      details.includes('NOT_FOUND') ||
      details.includes('Could not find a match for URL') ||
      details.includes(`/services/apexrest/${packageManifest.namespace}/sandbox-manager/v1/`) ||
      details.includes('/services/apexrest/sandbox-manager/v1/');
  }

  private async packageInstallMessage(connection: Connection): Promise<string> {
    const orgLabel = this.targetOrg ?? connection.getUsername() ?? 'the target org';
    const installCommand = this.packageInstallCommand(orgLabel);

    try {
      const installedPackage = await this.findInstalledPackage(connection);
      if (!installedPackage) {
        const message = [
          `${packageManifest.packageName} is not installed in ${orgLabel}, or the connected user cannot see installed packages.`,
          'Install the unlocked package on the CICD sandbox and run the command again.',
        ];
        message.push(installCommand
          ? `Suggested install command: ${installCommand}`
          : 'No Sandbox Manager package version has been wired into this CLI build yet. Create a package version and update cli/src/packageManifest.ts first.');
        return message.join('\n');
      }

      const installedVersion = this.versionLabel(installedPackage);
      if (this.isOlderThanRequired(installedPackage)) {
        return this.packageUpdateMessage(connection, installedPackage);
      }

      return [
        `${packageManifest.packageName} ${installedVersion} appears to be installed in ${orgLabel}, but the Sandbox Manager REST API was not found.`,
        'Confirm that the package installation completed successfully and that the connected user has permission to access the package Apex REST service.',
      ].join('\n');
    } catch (diagnosticError) {
      const diagnosticDetails = diagnosticError instanceof Error ? diagnosticError.message : String(diagnosticError);
      return [
        `The Sandbox Manager REST API was not found in ${orgLabel}.`,
        'The CLI could not verify the installed package version automatically.',
        `Verification error: ${diagnosticDetails}`,
        installCommand
          ? `Install or update ${packageManifest.packageName} and run the command again: ${installCommand}`
          : `Install or update ${packageManifest.packageName} and run the command again.`,
      ].join('\n');
    }
  }

  private packageUpdateMessage(connection: Connection, installedPackage: InstalledPackageRecord): string {
    const orgLabel = this.targetOrg ?? connection.getUsername() ?? 'the target org';
    const installCommand = this.packageInstallCommand(orgLabel);

    const message = [
      `${packageManifest.packageName} is installed in ${orgLabel}, but version ${this.versionLabel(installedPackage)} is older than the CLI expects.`,
      `Update the unlocked package to ${this.requiredVersionLabel()} and run the command again.`,
    ];
    if (installCommand) {
      message.push(`Suggested update command: ${installCommand}`);
    }
    return message.join('\n');
  }

  private packageInstallCommand(orgLabel: string): string | undefined {
    if (packageManifest.subscriberPackageVersionId.startsWith('<')) {
      return undefined;
    }
    // Prefer the plugin's own install command: it pins the required version,
    // supplies the installation key, and is a safe no-op when the org is already
    // up to date, so it can live directly in a project's CI bootstrap.
    return `sf sandbox-manager install --target-org ${orgLabel}`;
  }

  private async findInstalledPackage(connection: Connection): Promise<InstalledPackageRecord | undefined> {
    const soql = [
      'SELECT SubscriberPackage.Name, SubscriberPackage.NamespacePrefix,',
      'SubscriberPackageVersion.MajorVersion, SubscriberPackageVersion.MinorVersion,',
      'SubscriberPackageVersion.PatchVersion, SubscriberPackageVersion.BuildNumber',
      'FROM InstalledSubscriberPackage',
    ].join(' ');

    const result = await connection.tooling.query(soql) as QueryResult<InstalledPackageRecord>;
    return result.records?.find((installedPackage) =>
      installedPackage.SubscriberPackage?.NamespacePrefix === packageManifest.namespace &&
      installedPackage.SubscriberPackage?.Name === packageManifest.packageName
    );
  }

  private isOlderThanRequired(installedPackage: InstalledPackageRecord): boolean {
    const installed = installedPackage.SubscriberPackageVersion;
    if (!installed) {
      return true;
    }

    return this.compareVersionParts(
      [
        installed.MajorVersion ?? 0,
        installed.MinorVersion ?? 0,
        installed.PatchVersion ?? 0,
        installed.BuildNumber ?? 0,
      ],
      [
        packageManifest.version.major,
        packageManifest.version.minor,
        packageManifest.version.patch,
        packageManifest.version.build,
      ]
    ) < 0;
  }

  private compareVersionParts(left: number[], right: number[]): number {
    for (let index = 0; index < right.length; index++) {
      const difference = (left[index] ?? 0) - right[index];
      if (difference !== 0) {
        return difference;
      }
    }
    return 0;
  }

  private versionLabel(installedPackage: InstalledPackageRecord): string {
    const version = installedPackage.SubscriberPackageVersion;
    if (!version) {
      return 'unknown';
    }
    return [
      version.MajorVersion ?? 0,
      version.MinorVersion ?? 0,
      version.PatchVersion ?? 0,
      version.BuildNumber ?? 0,
    ].join('.');
  }

  private requiredVersionLabel(): string {
    return [
      packageManifest.version.major,
      packageManifest.version.minor,
      packageManifest.version.patch,
      packageManifest.version.build,
    ].join('.');
  }

  private allowsSourceDeploy(): boolean {
    return this.options.allowSourceDeploy === true;
  }
}
