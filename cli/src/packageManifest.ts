/**
 * Package compatibility contract expected by this CLI release.
 *
 * Keep this file as the single place where a new package build is wired to the
 * plugin. Release automation can update this manifest after creating a new
 * Subscriber Package Version, and the runtime client can use it for diagnostics
 * without hard-coding package ids inside the REST client implementation.
 */
export const packageManifest = {
  packageName: 'SandboxManager',
  namespace: 'tro',
  /**
   * SubscriberPackage id (033) of the one and only package this CLI may ever
   * install. Package versions can only be created on the Dev Hub that owns
   * this package and its globally unique namespace. `sf sandbox-manager
   * install` verifies before installing that `subscriberPackageVersionId`
   * really is a version of THIS package, so swapping in a 04t id of some
   * other (potentially malicious) package — whether by a careless release or
   * a hostile pull request — aborts instead of installing foreign code.
   */
  subscriberPackageId: '033J50000004KuNIAU',
  subscriberPackageVersionId: '04tQy000000XDw9IAG',
  /**
   * Installation key for the unlocked package version above.
   *
   * This is intentionally NOT a secret. `sf sandbox-manager install` ships it so
   * consuming projects can install the package without hunting the key down, and
   * anyone who has this npm package already has the key regardless — there is no
   * way to distribute the installer without also distributing what it types. The
   * key only guards against accidentally installing the wrong package version; it
   * is not an authentication credential and grants no access to any org on its
   * own (installing still requires an authenticated admin session on the target).
   *
   * Set this to the empty string if the published package version has no
   * installation key. Release automation should update it together with
   * `subscriberPackageVersionId` when wiring a new build.
   */
  installationKey: 'KmDABS7xV5BWWmKWbzuke9vV0xcDkYDB',
  version: {
    major: 0,
    minor: 1,
    patch: 2,
    build: 3,
  },
} as const;

export type PackageManifest = typeof packageManifest;
