# Sandbox Manager — Architecture & Design

This document describes how Sandbox Manager is built: the data model, the
lifecycle rules, and the reconciliation engine. For what the product does and
why, see the [README](../README.md). For installation, see the
[Setup Guide](setup.md).

## Terms

- **CICD sandbox**: The central sandbox where the unlocked package is installed.
- **Production org**: The org where sandboxes are managed through the Tooling API.
- **Template**: An existing sandbox used as a clone source, for example `dev4x1` or `dev4x2`.
- **Pool template**: A template that maintains a claimable set of clone sandboxes.
- **Scheduled refresh template**: A template that manages exactly one named sandbox and refreshes it every configured number of days.
- **Pooled sandbox**: A clone created and managed by this app.
- **Managed singleton sandbox**: The one sandbox owned by a scheduled refresh template.
- **Available sandbox**: A pooled sandbox that can be claimed.
- **Claimed sandbox**: A pooled sandbox assigned to a developer for a stated purpose (a ticket, project, task, etc.).
- **Delete requested sandbox**: A sandbox that a developer marked for deletion, but that Salesforce may not allow to be deleted yet.

## Design Principles

1. Developers interact only with the CICD sandbox.
2. The app is the only component with production access.
3. A claimed sandbox is deleted after use. It is not silently returned to the free pool.
4. The CLI command is intentionally named `delete` so the outcome is clear.
5. Pool configuration is based on templates.
6. Scheduled refresh configuration is also based on templates, so pool and singleton management share one reconciliation engine.
7. Local state is tracked precisely and regularly verified against production.

## Package Scope

The unlocked package contains:

- Custom objects for templates, sandbox instances, user limits, and pool control
- Configured sandbox license capacity fields on the singleton control record
- Apex services for claim, delete, and reconciliation flows
- An Apex adapter for the production Tooling API
- Self-rescheduling Scheduled Apex for regular synchronization
- Lightning admin UI
- Permission sets for admins and developers
- A `SandboxManagerAdmin` custom permission that grants administrative authority (manual maintenance of protected records and deleting another user's claim). Authority comes from this custom permission, not from object CRUD.

The production API adapter is part of the unlocked package. It encapsulates all
REST calls to the production org's Tooling API and expects a Named Credential
with the developer name `Sandbox_Manager_Production`.

The package namespace is `tro`. Packaged metadata can therefore appear with
names such as `tro__Sandbox_Template__c` after installation. The unlocked
package name is `SandboxManager`; the user-facing app and documentation use the
readable label `Sandbox Manager`.

The production integration user follows least privilege. For projects that only
manage Developer and Developer Pro sandboxes, `Manage Dev Sandboxes` is the
preferred production permission. `Manage Sandboxes` is required only when the
package must manage Partial Copy or Full sandboxes, or when a specific
production org still hides the Tooling API sandbox objects from a user with
`Manage Dev Sandboxes`. See the [Security & Threat Model](security.md).

## Data Model

### Sandbox_Template__c

Configuration for one clone source.

- `ManagementMode__c`
- `SourceSandboxName__c`
- `CloneNamePrefix__c`
- `DesiredAvailableCount__c`
- `DefaultMaxClaimsPerUser__c`
- `ManagedSandboxName__c`
- `RefreshEveryDays__c`
- `NextRefreshAt__c`
- `LastRefreshStartedAt__c`
- `LastRefreshCompletedAt__c`
- `AutoActivateRefresh__c`
- `AdoptExistingSandbox__c`
- `ReleaseChannel__c`
- `SandboxLicenseType__c`
- `Active__c`
- `Description__c`

Example:

- Template: `dev4x1`
- Source sandbox: `dev4x1`
- Clone prefix: `dev4x1x`
- Desired available count: `10`
- Release channel: `SalesforceDefault`, `Preview`, or `NonPreview`
- Sandbox license type: synchronized from production, for example `DEVELOPER`

`SandboxLicenseType__c` is read-only operational state. The app synchronizes it
from production `SandboxInfo.LicenseType` for the template source sandbox.
Manual values are rejected because a wrong license type would make capacity
checks protect the wrong Salesforce sandbox license pool.

For pool templates, `CloneNamePrefix__c` and `DesiredAvailableCount__c` define
the maintained free pool. For scheduled refresh templates,
`ManagedSandboxName__c`, `RefreshEveryDays__c`, and `AutoActivateRefresh__c`
define the singleton sandbox lifecycle. Existing production sandboxes can be
adopted by a scheduled refresh template when the names match and
`AdoptExistingSandbox__c` is enabled.

### Sandbox_Manager_Control__c

Singleton control and health record for the pool.

- Scheduler interval fields
- Last scheduler run status and error fields
- Developer, Developer Pro, Partial Copy, and Full sandbox capacity fields
- Failure-alert fields: `AlertEmailRecipients__c`, `FailureAlertThreshold__c`, and the package-maintained `FailureAlertSent__c`. When reconciliation fails for the configured number of consecutive runs, the package emails the recipients once per failure streak and resets after the next successful run.

### Sandbox_Instance__c

Local representation of one app-managed sandbox.

- `Template__c`
- `SandboxName__c`
- `Index__c`
- `Status__c`
- `SalesforceSandboxId__c`
- `LastKnownRemoteStatus__c`
- `ClaimedBy__c`
- `ClaimedAt__c`
- `Ticket__c` (labeled "Purpose" in the UI; the API name is frozen post-release)
- `ClaimDescription__c`
- `DeleteRequestedAt__c`
- `LastSyncAt__c`
- `LastError__c`

Local statuses:

- `Planned`
- `WaitingForCapacity`
- `CreateRequested`
- `Creating`
- `Available`
- `Claimed`
- `RefreshRequested`
- `Refreshing`
- `ActivationPending`
- `DeleteRequested`
- `Deleting`
- `Deleted`
- `Failed`
- `FinalFailed`
- `Unknown`

### Sandbox_User_Limit__c

Optional per-user claim limit overrides.

- `Developer__c`
- `Template__c`
- `MaxClaims__c`

If no override exists, `Sandbox_Template__c.DefaultMaxClaimsPerUser__c` applies.

`Sandbox_Instance__c` is the single source of truth for per-sandbox lifecycle
state. A separate operation log is intentionally not part of the core
model because `Status__c`, `LastKnownRemoteStatus__c`, `LastError__c`,
and `LastSyncAt__c` are enough to drive reconciliation.

## Pool Rule

For each active template:

```text
effectiveAvailable =
  count(Status = Available)
  + count(Status in (WaitingForCapacity, CreateRequested, Creating))
```

If `effectiveAvailable < DesiredAvailableCount__c`, the app creates more sandboxes until the target count is reached.

`WaitingForCapacity` counts because the app has already reserved a sandbox name
and index and will start the clone as soon as production capacity is available.
`Claimed`, `DeleteRequested`, `Deleting`, `Deleted`, `Failed`, `FinalFailed`,
and `Unknown` do not count as free capacity.

`FinalFailed` is a historical terminal state. It is used when a local record
should be kept for audit/history but must stop reserving its sandbox name and
index, for example after a duplicate-name failure that cannot be recovered by
polling the existing Salesforce sandbox process.

Inactive pool templates no longer create replacement capacity. Any unclaimed capacity for an inactive pool template is marked for deletion so the production license can be reused. Claimed sandboxes are never deleted merely because a template was deactivated; the owning user still deletes them explicitly.

## Scheduled Refresh Rule

For each active scheduled refresh template, Sandbox Manager maintains one local `Sandbox_Instance__c` record with `Index__c = 0` and `SandboxName__c = ManagedSandboxName__c`.

During reconciliation:

1. If no local instance exists and production already has the named sandbox, the app adopts it (when `AdoptExistingSandbox__c` allows that).
2. If no local instance exists and production does not have the named sandbox, the app creates it from `SourceSandboxName__c`.
3. If the instance is `Available` and `NextRefreshAt__c` is due, the app requests a production sandbox refresh.
4. While create or refresh is in progress, the instance remains in a polling status such as `Creating` or `Refreshing`.
5. Once production reports completion, the app marks the instance `Available`, writes `LastRefreshCompletedAt__c`, and calculates the next due time.

`AutoActivateRefresh__c` is sent to Salesforce during the refresh request. Keeping it enabled is the simplest operating mode for CI/CD sandboxes because the manager can then treat the completed process as ready without a manual activation step. If Salesforce still reports Pending Activation, the reconciler sends the explicit Tooling API activation action and keeps polling until the refreshed sandbox is available.

## Naming

Sandbox names are built from:

```text
CloneNamePrefix__c + smallest reusable index
```

Example:

```text
dev4x1x001
dev4x1x002
dev4x1x003
```

An index can be reused only when both local state and production state confirm that the old sandbox was deleted or no longer exists. `DeleteRequested` and `Deleting` still reserve the index.

Salesforce sandbox names are limited to 10 characters. Therefore:

- `SourceSandboxName__c` is limited to 10 characters.
- `CloneNamePrefix__c` is limited to 7 characters.
- Pool indices are formatted as three digits from `001` to `999`.
- A template can support up to 999 managed clone names with this naming scheme.

## Preview and Non-Preview Clones

Each template can define the desired Salesforce release channel for new clones:

- `SalesforceDefault`: do not send `SandboxInfo.IsNonPreview`; Salesforce decides the release channel.
- `Preview`: send `IsNonPreview = false`.
- `NonPreview`: send `IsNonPreview = true`.

The production API adapter uses one current Tooling API version (`v67.0`) for
every call, set in a single Apex constant.

Creating Preview or Non-Preview sandboxes depends on the **preview sandbox
feature**, which Salesforce enables per org. When that feature is not enabled, the
adapter rejects the create with an actionable error (enable the feature or use
`SalesforceDefault`) rather than silently producing a wrong-channel sandbox. See
[tooling-api-notes.md](tooling-api-notes.md) for the validated API behavior.

## Claim Flow

CLI:

```bash
sf sandbox-manager claim --template dev4x1 --purpose ABC-123 --description "Payment refactor"
```

Flow:

1. The developer calls the claim command against the CICD sandbox.
2. The app checks permissions and the user's claim limit for the template.
3. If the claim would require replenishing the pool, the app checks production sandbox license capacity for the template's synchronized LicenseType.
4. If capacity is exhausted, a normal claim is denied. A forced claim is still allowed and returns a warning.
5. The app locks the template row, re-checks the claim limit, and finds the most recently created `Available` sandbox for that template (freshest first, not lowest-index — see [Pool Sandbox Aging](user-guide.md#pool-sandbox-aging-optional)).
6. The app atomically marks the sandbox as `Claimed`.
7. The app stores the user, purpose, and description.
8. If the claim requires a replacement clone, the app advances the existing one-time scheduler run to a few seconds after the claim transaction commits.
9. The CLI returns the sandbox name and relevant org information.

Direct record edits are not a supported claim mechanism. Developers have read-only access to `Sandbox_Instance__c`, and a trigger guard prevents direct DML changes from bypassing claim limits, lifecycle updates, and pool replenishment. GUI users claim through the `Sandbox Manager Claim` Lightning Web Component, which calls the same service as the CLI.

## Delete Flow

CLI:

```bash
sf sandbox-manager delete --sandbox dev4x1x003
sf sandbox-manager delete --purpose ABC-123
```

Flow:

1. The developer calls `delete` for a sandbox they claimed, either by sandbox name or by a purpose that resolves to exactly one of their current claims.
2. The CLI asks the user to confirm the concrete sandbox name unless `--no-prompt` is supplied.
3. The app marks the instance as `DeleteRequested`.
4. The app advances the existing one-time scheduler run so the production delete is attempted shortly after the request transaction commits.
5. If Salesforce does not allow deletion yet, the instance remains queued for deletion.
6. Scheduled reconciliation retries deletion later.
7. Once production confirms that the sandbox is deleted or no longer exists, the app sets status `Deleted`.
8. The index can then be reused.

Returning a sandbox to the free pool is deliberately not part of the flow: a
used sandbox may no longer match the source template state.

## Reconciliation

Reconciliation is the central background process.

It runs:

- regularly through self-rescheduling Scheduled Apex
- after relevant app events, such as claim or delete

The scheduler is started once and then schedules its next normal run five minutes after each execution. Mutating events that require production work, such as pool replenishment, delete requests, template capacity changes, and explicit reconcile requests, advance that same one-time run to a few seconds after the initiating transaction commits. Read-only CLI/API calls also verify that the scheduler is present and start it when no waiting run exists.

Responsibilities:

1. Read remote status for sandbox creations in progress.
2. Read remote status for sandboxes marked for deletion.
3. Correct local status when Salesforce reports a different state.
4. Adopt, create, and refresh scheduled singleton sandboxes.
5. Calculate missing free capacity per pool template.
6. Plan and run new clone creations.
7. Surface errors to admins.

Each reconciliation pass loads the production sandbox inventory once and works
from that snapshot, so the number of Tooling API calls stays small and
predictable. Mutating production requests (create, refresh, activate, delete)
are capped per pass; work beyond the cap stays in a queued status (for example
`WaitingForCapacity` or `DeleteRequested`) and continues on the next scheduled
run. This keeps one pass safely inside Apex governor limits even when an admin
requests a large pool or deactivates a large template in one step.

## CLI Plugin

```bash
sf sandbox-manager install
sf sandbox-manager list
sf sandbox-manager claim --template dev4x1 --purpose ABC-123 --description "..."
sf sandbox-manager mine
sf sandbox-manager delete --sandbox dev4x1x003
sf sandbox-manager delete --purpose ABC-123
sf sandbox-manager status --template beta-dataset
sf sandbox-manager status --sandbox beta
sf sandbox-manager wait --sandbox beta --timeout 180 --interval 60
```

`install` installs or upgrades the unlocked package on the CICD sandbox to the
version the CLI requires. It pins the version and installation key, and is a safe
no-op when the org is already current, so projects can run it from CI bootstrap.

`status --template` returns aggregate template counts, for example how many
managed sandboxes are currently Available, Claimed, Creating, Refreshing, or
Failed. `status --sandbox` and `wait --sandbox` are used when a pipeline needs to
check one concrete sandbox.

The plugin talks to the CICD sandbox. It does not need production permissions.
