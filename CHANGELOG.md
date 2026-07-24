# Changelog

All notable changes to this project are documented in this file. The format is
based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

Two artifacts are versioned independently (see
[docs/publishing.md](docs/publishing.md)): the CLI plugin
(`@sfcicd/sandbox-manager`, npm) and the Salesforce unlocked package
(`SandboxManager`). Entries below name the artifact they apply to.

## [Unreleased]

### Added

- CLI: `sf sandbox-manager claim --alias <name>` logs the developer straight
  into a freshly claimed sandbox via an interactive `sf org login web` and
  assigns the alias, instead of requiring a separate manual login step. Only
  runs for a fresh claim (not an already-claimed ticket) and only without
  `--json` (a scripted/CI caller can't answer an interactive browser prompt,
  so `--json` skips it with a warning). A login failure never fails the
  claim itself — it's reported as a warning with the manual command to retry.
- Package: `Sandbox_Manager_Control__c.ProductionMyDomain__c` (admin-configured,
  optional) lets Sandbox Manager build a direct sandbox login URL
  (`https://<domain>--<sandbox name>.sandbox.my.salesforce.com`) instead of
  the generic `https://test.salesforce.com` login page. Returned as
  `loginUrl` by `claim`/`list`/`mine`/`status` and used by the new CLI
  `--alias` flag above.
- Package: `Sandbox_Template__c.MaxAgeDays__c` (Pool templates only, optional)
  bounds how long an unclaimed `Available` sandbox may sit before a fresh
  replacement is created and the aged one is deleted once the replacement is
  ready — guarding against Salesforce's 30-day post-creation login freeze and
  template drift. Capacity limits are respected exactly as before: with no
  license capacity for a replacement, the aged sandbox is neither created
  nor deleted, so it keeps serving claims rather than leaving the pool
  short. See "Pool Sandbox Aging" in the user guide.

### Changed

- Package: `claim` now assigns the most recently created `Available` sandbox
  for a template (freshest-first) instead of the lowest-index one. This keeps
  developers away from sandboxes close to Salesforce's 30-day login freeze
  and closer to the template's latest state, and pairs with the new
  `MaxAgeDays__c` aging above: claims consume from the fresh end of the pool
  while aging cleanup retires from the old end.

- Renamed "Ticket" to "Purpose" across CLI, REST API, and UI, since not every
  project claims sandboxes against a ticketing system:
  - Package: `Sandbox_Instance__c.Ticket__c` is now labeled "Purpose" in the
    UI. The API name stays `Ticket__c` — a shipped field's API name can never
    be renamed — and its description now documents the label/API-name drift
    for future maintainers.
  - CLI: `claim`/`delete` gain `--purpose`, the new primary flag; `--ticket`
    keeps working as a deprecated alias (with a warning) so existing
    scripts/CI configs are unaffected.
  - REST API: the `claim`/`delete` JSON bodies accept both `purpose` (new)
    and `ticket` (legacy) keys — `purpose` wins if both are sent — so direct
    API integrations from before this rename keep working. Responses now
    include both `ticket` and `purpose` (same value) for the same reason.
    The CLI itself now sends both keys on write, so it works against both an
    upgraded and a not-yet-upgraded package version.
  - LWC claim component and its Apex controller (`SandboxManagerClaimController`,
    package-internal only) fully renamed to "Purpose" — no compatibility
    shim needed there since both ship together in the same package version.

### Fixed

- CLI: Apex REST errors (`{"error": "...", "type": "..."}`, both 400 domain
  errors and unexpected 500s) no longer print as a raw JSON blob on the
  console when a command runs without `--json`. jsforce's generic error
  parser only recognizes Salesforce's own `{ message, errorCode }` shape, so
  it fell back to using the raw HTTP response body text as the error
  `message` for our custom shape; `ManagerClient` now unwraps that body into a
  clean, human-readable `SfError` before it reaches oclif's error printer.
  `--json` output is unaffected in structure, only its `message` field is now
  the clean text instead of embedded raw JSON.

- Package: `SandboxManagerScheduler.scheduleAt()` no longer surfaces a spurious
  "already scheduled" error to `claim`/`delete`/etc. when a concurrent request
  wins the race to schedule the reconciliation job. The duplicate-job exception
  is now always treated as success instead of only when a same-transaction
  `hasWaitingRun()` check (subject to the same race) also happened to see the
  other job in time; the sandbox claim itself already succeeded before this
  check ever ran, so the error was misleading rather than informative. The
  losing transaction also no longer overwrites `NextScheduledRunAt__c` with
  its own unscheduled guess.
- Package: `SandboxManagerService.toResult()` now resolves optional field and
  relationship names via Schema tokens instead of hardcoded string literals.
  `SObject.getPopulatedFieldsAsMap()` always returns namespace-qualified keys
  (e.g. `tro__ClaimedBy__r`), even for code compiled inside that same
  namespace, so the previous unprefixed-literal checks (`'ClaimedBy__r'`,
  `'LastKnownRemoteStatus__c'`, `'LastSyncAt__c'`, `'LastError__c'`) always
  evaluated to false. `claimedByName`, `lastKnownRemoteStatus`, and
  `lastSyncAt` were silently dropped from every CLI/REST/LWC response
  (e.g. the "Claimed By" column in `sandbox-manager list` was always empty).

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
