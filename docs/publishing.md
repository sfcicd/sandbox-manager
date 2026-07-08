# Publishing Guide

How Sandbox Manager releases are built and published. The project is open
source (Apache-2.0) and lives at:

```text
https://github.com/sfcicd/sandbox-manager
```

## Artifacts

| Artifact | Name | Registry |
| --- | --- | --- |
| CLI plugin | `@sfcicd/sandbox-manager` | npmjs (public) |
| Unlocked package | `SandboxManager` (namespace `tro`) | Salesforce (subscriber package versions) |

The npm scope `@sfcicd` must be owned by the publishing npm account or
organization.

## License

The project is licensed under **Apache License 2.0** (`LICENSE`, with `NOTICE`).
Both `package.json` files declare `"license": "Apache-2.0"`. Apache-2.0 is
permissive and adds an explicit patent grant, which suits a Salesforce package
distributed publicly via npm.

Keep the `LICENSE`, `NOTICE`, and the `"license"` fields consistent if you ever
change the license.

## Versioning

Two version numbers exist and are **independent** on purpose:

| Artifact | Version | Where |
| --- | --- | --- |
| CLI plugin (npm) | e.g. `0.1.1` | `cli/package.json` `version` |
| Unlocked package (Salesforce) | e.g. `0.1.0.4` | `sfdx-project.json` `packageAliases` |

The bridge between them is `cli/src/packageManifest.ts`: it records the
`subscriberPackageVersionId` and the minimum package `version` a given CLI build
requires. `sf sandbox-manager install` and the runtime compatibility check both
read it, so a CLI release is always tied to a specific package build.

Rules of thumb:

- Bump the **npm version** for any CLI change (new flag, bug fix, doc-in-help).
- Bump the **package version** for any metadata/Apex change.
- When a CLI release requires a new package build, update `packageManifest.ts`
  (id + `version`) in the same change so the two never drift.
- Publish only a **promoted, validation-enabled** package version for production;
  skip-validation builds are for scratch-org iteration only.
- Record user-facing changes in `CHANGELOG.md`.

## Building a package version

```bash
sf package version create \
  --package SandboxManager \
  --installation-key <key> \
  --wait 60 \
  --code-coverage
```

Validation-enabled builds run the Apex tests. After a successful build:

1. Promote the version for production use:
   `sf package version promote --package <04t...>`
2. Update `cli/src/packageManifest.ts` with the new `subscriberPackageVersionId`
   and `version`.
3. Commit both together with the `sfdx-project.json` alias Salesforce added.

> **Note on promoted versions:** once a version is promoted, the next build
> must raise `major.minor.patch` in `sfdx-project.json` (`versionNumber`) —
> Salesforce rejects new builds under an already-released `major.minor.patch`.

**Never change `subscriberPackageId` (033) in `packageManifest.ts`.** It pins
the one package this CLI may install; `sf sandbox-manager install` verifies on
the target org that the version id belongs to it and refuses foreign packages.
A pull request touching that value is a red flag. New version ids (04t) must
always come from this package on the owning Dev Hub — the verification fails
otherwise.

> The installation key is intentionally **not** a secret — it ships inside the
> CLI so `sf sandbox-manager install` works without hunting the key down (see
> the comment in `packageManifest.ts`). It only guards against accidentally
> installing the wrong package version.

## Pre-publish checklist

Before publishing the CLI package:

- Run `npm run build`.
- Run `npm test`.
- Run `npm --workspace cli pack --dry-run` and review the file list.
- Confirm `npm whoami`.
- Confirm the target registry with `npm config get registry`.
- Confirm there are no org-specific artifacts in the package tarball.
- Confirm `LICENSE` and `NOTICE` ship with the tarball.
- Confirm `packageManifest.ts` points to the promoted package version.
- Update `CHANGELOG.md`.

## Publishing the CLI to npm

```bash
cd cli
npm publish --access public
```

Consumers install it with:

```bash
sf plugins install @sfcicd/sandbox-manager
```

## Repository hygiene

- Never commit org-specific authentication metadata (External Client Apps,
  External/Named Credentials, certificates). `.gitignore` and `.forceignore`
  exclude these; keep it that way.
- GitHub releases should reference the CLI version and the package version it
  pins.
