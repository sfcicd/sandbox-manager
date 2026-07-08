# Changelog

All notable changes to this project are documented in this file. The format is
based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

Two artifacts are versioned independently (see
[docs/publishing.md](docs/publishing.md)): the CLI plugin
(`@sfcicd/sandbox-manager`, npm) and the Salesforce unlocked package
(`SandboxManager`). Entries below name the artifact they apply to.

## [CLI 0.1.3 / Package 0.1.1.1] — 2026-07-07

### Changed

- Package: every SOQL query and DML statement now declares its execution mode
  explicitly (`WITH SYSTEM_MODE` / `as system`). API version 67.0 changed the
  default execution mode of Apex SOQL and DML from system to user mode, which
  is why the previous release stayed on 66.0; with the mode explicit, all
  metadata now runs at API version 67.0. System mode is the intended semantics
  of this package: administrative authority comes from the
  `SandboxManagerAdmin` custom permission and the trigger guard, not from
  object CRUD/FLS, and developers are deliberately read-only while the service
  writes on their behalf.

### Security

- CLI: `packageManifest.ts` now pins the immutable SubscriberPackage id (033)
  in addition to the version id, and `sf sandbox-manager install` verifies on
  the target org — before installing — that the pinned version id really is a
  version of that one package. Package versions can only be created on the Dev
  Hub that owns the package and its globally unique `tro` namespace, so a
  swapped version id pointing at a foreign package now aborts the install
  (fail closed) instead of installing unknown code.

## [CLI 0.1.2 / Package 0.1.0.6] — 2026-07-02

The unlocked package version `0.1.0.6` (`04tJ50000004jxEIAQ`) is validated with
the full Apex test suite (83% coverage) and promoted; the CLI pins it via
`packageManifest.ts`.

### Added

- Package: `SandboxLicenseTypes` utility centralizes license-type
  normalization and Salesforce minimum refresh intervals.
- Repository: CONTRIBUTING, SECURITY policy, CI workflow.

### Changed

- Package: reconciliation now caps mutating production requests (create,
  refresh, activate, delete) per pass and defers the remainder to the next
  scheduled run, keeping large pools inside Apex governor limits.
- Package: production error classification uses locale-independent Salesforce
  error codes instead of localized message text.
- Package: claim limits are re-checked under a template row lock, closing a
  race in which two parallel claims by the same user could exceed the limit.
- Package: the Apex REST API returns 500 for unexpected server-side failures
  and reserves 400 for expected domain errors.
- Package: the org-specific External Client App metadata and the production
  integration permission set were removed from the package; production-side
  setup is created manually per the setup guide.
- Package: all metadata is unified at API version 66.0 (one file was still at
  64.0). API version 67.0 changes the default execution mode of Apex SOQL/DML
  to user mode, which this release's code did not yet declare explicitly;
  production Tooling API callouts use v67.0 independently of the Apex class
  version. (Superseded by the next release, which is fully explicit and runs
  at 67.0.)

## [CLI 0.1.1 / Package 0.1.0.x] — initial development releases

- Sandbox pools with claim/delete lifecycle, per-user limits, and capacity
  guard.
- Scheduled refresh of managed singleton sandboxes with adoption and
  auto-activation.
- Self-rescheduling reconciliation with failure alerting.
- CLI commands: `install`, `list`, `mine`, `claim`, `delete`, `status`, `wait`.
- Lightning claim component.
