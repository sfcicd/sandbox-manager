# Sandbox Manager User Guide

## Audience

This guide is for project admins and developers who use Sandbox Manager in a Salesforce project.

Sandbox Manager is installed on a dedicated CICD sandbox. Developers claim and delete pooled sandbox clones through the CICD sandbox. They do not need production access.

## Package Namespace

The unlocked package name is:

```text
SandboxManager
```

The Lightning app and documentation use the readable label `Sandbox Manager`.

The package namespace is:

```text
tro
```

In Salesforce setup screens and API names, packaged custom objects and fields can appear with the namespace prefix, for example:

```text
tro__Sandbox_Template__c
tro__Sandbox_Instance__c
```

The documentation usually shows object names without the namespace for readability.

## Production Authentication

Sandbox Manager reaches production through a Named Credential named
`Sandbox_Manager_Production` that authenticates a least-privilege integration
user with the OAuth 2.0 JWT Bearer flow. The complete, step-by-step setup —
integration user, JWT certificate, External Client App, External Credential,
Named Credential, and credential permission set — is in the
**[Setup Guide](setup.md)**. Complete it before configuring templates, and use
the connection test in step B7 to confirm it works.

See also the [Security & Threat Model](security.md) for hardening the
integration user and the CICD sandbox.

## Installation Overview

1. Install the unlocked package on the CICD sandbox.
2. Assign `Sandbox Manager Admin` to admins who configure and operate the pool.
3. Assign `Sandbox Manager Developer` to developers who claim and delete sandboxes.
4. Create the production authentication setup:
   - production integration user
   - External Client App in production
   - External Credential in the CICD sandbox
   - local CICD permission set for External Credential Principal Access
   - Named Credential named `Sandbox_Manager_Production`
5. Open the `Sandbox Manager` Lightning app.
6. Create one `Sandbox Template` record for each source sandbox.
7. Start or schedule reconciliation.

## Template Configuration

Create a `Sandbox Template` for each source sandbox that Sandbox Manager should maintain. A template can run in one of two management modes:

- `Pool`: keep a configurable number of claimable clones available for developers.
- `Scheduled Refresh`: manage exactly one named sandbox and refresh it automatically every configured number of days.

### Pool Templates

Important fields:

- `Template Name`: friendly template key used by admins and the CLI
- `Management Mode`: `Pool`
- `Source Sandbox Name`: existing source sandbox name, maximum 10 characters
- `Clone Name Prefix`: prefix for generated clones, maximum 7 characters
- `Desired Available Count`: number of available or already-creating sandboxes to keep ready
- `Default Max Claims Per User`: default number of claimed sandboxes one user may have for this template
- `Release Channel`: `Salesforce Default`, `Preview`, or `Non-Preview`
- `Sandbox License Type`: read-only value synchronized from production `SandboxInfo.LicenseType`
- `Active`: whether reconciliation should maintain the pool

Example:

```text
Template Name: dev4x1
Source Sandbox Name: dev4x1
Clone Name Prefix: dev4x1x
Desired Available Count: 10
Default Max Claims Per User: 1
Release Channel: Salesforce Default
Active: true
```

Generated clone names use a three-digit index:

```text
dev4x1x001
dev4x1x002
dev4x1x003
```

Because Salesforce sandbox names are limited to 10 characters, the prefix is limited to 7 characters.

### Scheduled Refresh Templates

Use `Scheduled Refresh` for sandboxes that are not claimed by developers, but must be recreated or refreshed regularly from a source sandbox, for example a CI/CD build or beta-data sandbox.

Important fields:

- `Template Name`: friendly template key used by admins and CI/CD commands
- `Management Mode`: `Scheduled Refresh`
- `Source Sandbox Name`: existing source sandbox name, maximum 10 characters
- `Managed Sandbox Name`: the exact sandbox name managed by this template, maximum 10 characters
- `Refresh Every Days`: positive number of days between refresh requests
- `Auto Activate Refresh`: whether Salesforce should auto-activate the refresh when possible
- `Release Channel`: used when the managed sandbox must be created initially
- `Active`: whether reconciliation should create, adopt, or refresh the managed sandbox

Example:

```text
Template Name: beta-dataset
Management Mode: Scheduled Refresh
Source Sandbox Name: beta-src
Managed Sandbox Name: beta
Refresh Every Days: 7
Auto Activate Refresh: true
Release Channel: Salesforce Default
Active: true
```

If the managed sandbox already exists in production, the next reconciliation run adopts it by creating one `Sandbox Instance` record with status `Available`. If it does not exist, Sandbox Manager creates it from the configured source sandbox. After a create or refresh completes, Sandbox Manager writes `Last Refresh Completed At` and calculates `Next Refresh At`.

`Managed Sandbox Name` must be unique across active scheduled refresh templates. `Clone Name Prefix` must be unique across active pool templates. These uniqueness checks prevent two active templates from trying to manage the same production sandbox name space.

Scheduled refresh state is stored on `Sandbox_Instance__c` like every other sandbox lifecycle. During refresh, the instance moves through statuses such as `RefreshRequested`, `Refreshing`, and, if Salesforce reports it, `ActivationPending`. When `Auto Activate Refresh` is enabled and Salesforce still leaves a refresh in Pending Activation, Sandbox Manager explicitly sends the Tooling API activation action. Because Salesforce localizes some display status values, Sandbox Manager resolves process state through language-neutral Tooling API filters instead of relying only on returned display text.

## License Capacity Configuration

Salesforce limits how many sandboxes of each license type a production org can have. The app discovers the `LicenseType` of each template source sandbox from production, but the maximum licensed capacity is configured by admins because org-specific add-ons are not reliably discoverable through the Tooling API.

Capacity is configured on the singleton `Sandbox Manager Control` record. These values are the org-wide production entitlements, not the number of sandboxes reserved for one Sandbox Manager pool. The four supported Salesforce sandbox license families have fixed fields:

Important fields:

- `Developer Sandbox Capacity`
- `Developer Pro Sandbox Capacity`
- `Partial Copy Sandbox Capacity`
- `Full Sandbox Capacity`

Example:

```text
Developer Sandbox Capacity: 25
Developer Pro Sandbox Capacity: 10
Partial Copy Sandbox Capacity: 1
Full Sandbox Capacity: blank
```

Leave a capacity field blank to skip capacity enforcement for that license type. This is useful while the production entitlement is still unknown or while a project intentionally wants to start without blocking claims.

When capacity is configured, Sandbox Manager subtracts both currently existing production sandboxes of the same license type and local create reservations such as `WaitingForCapacity`, `CreateRequested`, and `Creating`. Those local reservations do not consume Salesforce licenses yet, but they represent pool names that the manager has promised to create as soon as production capacity is available.

Normal claims protect the reserved pool. If claiming a sandbox would require a replacement clone and production has no configured capacity left for that license type, the claim is denied with a message that explains the capacity issue.

Users can intentionally consume reserved capacity with force:

```bash
sf sandbox-manager claim --target-org project-cicd --template dev4x1 --purpose ABC-123 --force
```

The GUI claim component also includes a `Force claim` checkbox. Capacity is checked synchronously before the claim is committed, so `--force` can be required even though clone creation itself is asynchronous. After a successful claim that requires replenishment, Sandbox Manager advances its next one-time scheduler run to a few seconds after commit. Forced claims still write warnings, and normal scheduler runs keep retrying clone creation while production capacity is unavailable.

## Pool Sandbox Aging (Optional)

Unclaimed pool sandboxes can sit idle for a long time, which causes two problems: Salesforce freezes any user who hasn't logged into a sandbox within 30 days of its creation, and the sandbox may drift out of sync as the source template evolves. Set `Max Age Days` on a Pool template (blank disables aging) to bound how long an unclaimed `Available` sandbox may serve before it is replaced.

Reconciliation treats an aged `Available` sandbox as if it doesn't count toward `Desired Available Count` for the purpose of deciding whether to create more capacity — so a fresh replacement is requested exactly as if the pool were short — while the aged sandbox keeps serving claims normally in the meantime. Only once the fresh replacement actually completes (bringing total available capacity above the desired count) is the aged sandbox deleted, using the same oldest-first cleanup that already trims excess capacity when `Desired Available Count` is reduced. This means:

- The pool never has fewer immediately-claimable sandboxes than desired just because one aged out.
- If production license capacity is exhausted, no replacement is created and the aged sandbox is never deleted either — an aged sandbox is always better than none.

Claims are assigned the most recently created `Available` sandbox for the template (not the lowest index), so a developer is never handed a sandbox that is close to aging out; claims consume from the "fresh" end of the pool while aging cleanup retires from the "old" end.

## Sandbox Login URL (Optional)

Set `Production My Domain` on the singleton `Sandbox Manager Control` record (e.g. `my-domain`, for `https://my-domain.my.salesforce.com`) to let Sandbox Manager build a direct login URL for each managed sandbox (`https://my-domain--<sandbox name>.sandbox.my.salesforce.com`). A pasted full URL is normalized automatically. This URL is returned by `claim`, `list`, `mine`, and `status`, and is what `sf sandbox-manager claim --alias` (below) uses to log in. Leave it blank to fall back to the generic `https://test.salesforce.com` sandbox login page.

## Preview and Non-Preview Clones

The `Release Channel` setting controls how the app sends `SandboxInfo.IsNonPreview` to the production Tooling API.

| Release Channel | Tooling API behavior |
| --- | --- |
| Salesforce Default | omit `IsNonPreview`; Salesforce chooses the release channel |
| Preview | send `IsNonPreview = false` |
| Non-Preview | send `IsNonPreview = true` |

All three use one current Tooling API version (`v67.0`). **Preview and
Non-Preview require the preview sandbox feature**, which Salesforce enables per
org. If a template requests `Preview`/`Non-Preview` on an org where the feature is
off, the create fails with a clear error asking you to enable the feature (via
Salesforce support) or switch the template to `Salesforce Default`. `Salesforce
Default` always works.

## Developer CLI Usage

Developers authenticate only to the CICD sandbox.

Developers should not edit `Sandbox Instance` records directly. Claiming and deleting must go through the CLI, Apex REST API, or package-provided app actions so the app can enforce user limits, update lifecycle state, and replenish the pool.

## GUI Claim Usage

The package includes a Lightning Web Component named `Sandbox Manager Claim`.

Admins can add this component to a Lightning App Page, Home Page, Record Page, or standalone Lightning Tab. Consultants and other users who do not use the CLI can claim a sandbox from this component.

The package also includes a `Sandbox Instance Record Page` Lightning record page that places the claim component next to the sandbox record details.

The component requires:

- Template
- Purpose
- Optional description
- Optional force flag when the user intentionally wants to claim even though the pool cannot currently be replenished

When the user clicks `Claim`, the component calls the same Apex service used by the CLI. Claim limits, capacity protection, and prompt asynchronous pool replenishment therefore run exactly the same way.

To make the component available manually:

1. Open Lightning App Builder.
2. Open or activate the packaged `Sandbox Instance Record Page`, or add the `Sandbox Manager Claim` component to another desired page.
3. Activate the page for the relevant app or users.
4. Assign users the `Sandbox Manager Developer` permission set.

During local development, link the plugin from the repository:

```bash
sf plugins link ./cli
```

After packaging and publishing the CLI plugin, install it with the project-specific distribution command.

Authenticate to the CICD sandbox if it is not already authorized:

```bash
sf org login web --alias project-cicd --instance-url https://test.salesforce.com
```

Claim a sandbox:

```bash
sf sandbox-manager claim --target-org project-cicd --template dev4x1 --purpose ABC-123 --description "Payment refactor"
```

> **Renamed from `--ticket`:** `--purpose` replaces `--ticket` because not every
> project claims sandboxes against a ticketing system. `--ticket` still works
> as a deprecated alias (with a warning) for existing scripts and CI configs,
> and the REST API still accepts a `ticket` JSON key too. The underlying field
> is still API-named `Ticket__c` — a shipped field's API name can't be renamed
> — only its label changed to "Purpose".

Claim a sandbox and log in to it immediately with an alias, instead of authenticating manually afterward:

```bash
sf sandbox-manager claim --target-org project-cicd --template dev4x1 --purpose ABC-123 --alias my-sandbox
```

This opens the same interactive `sf org login web` browser flow as authenticating manually, so the developer still enters their own credentials. It runs only for a freshly claimed sandbox (not when the purpose already had a claim), and only without `--json` (an interactive browser prompt can't be answered by a scripted/CI caller, so `--json` skips it with a warning instead). If the login doesn't complete, the claim itself still succeeds; a warning explains how to log in manually. See [Sandbox Login URL](#sandbox-login-url-optional) for how the login destination is chosen.

List pool availability:

```bash
sf sandbox-manager list --target-org project-cicd
```

List your claimed sandboxes:

```bash
sf sandbox-manager mine --target-org project-cicd
```

Request deletion of a claimed sandbox:

```bash
sf sandbox-manager delete --target-org project-cicd --sandbox dev4x1x001
```

You can also delete by purpose when exactly one currently claimed sandbox for
that purpose belongs to your user:

```bash
sf sandbox-manager delete --target-org project-cicd --purpose ABC-123
```

Both variants prompt for confirmation and show the concrete sandbox name before
the delete request is sent. For non-interactive automation, pass `--no-prompt`:

```bash
sf sandbox-manager delete --target-org project-cicd --sandbox dev4x1x001 --no-prompt
```

The command is intentionally named `delete`. A used sandbox is not returned to the free pool, because it may no longer match the source template state.

For development scratch orgs where source has been pushed directly instead of installed as an unlocked package, add the explicit development bypass:

```bash
sf sandbox-manager list --target-org sandbox-manager-dev --dev
```

Do not use `--dev` for shared CICD sandboxes; those should run the installed unlocked package version expected by the CLI.

Check the aggregate status for a template:

```bash
sf sandbox-manager status --target-org project-cicd --template beta-dataset
```

For a template, `status` reports how many managed sandboxes are Available,
Claimed, Planned, Creating, Refreshing, Deleting, Failed, and Unknown. Historical
`Deleted` and `FinalFailed` records are intentionally excluded from aggregate
readiness. The command is considered ready when at least one managed sandbox for
the template is Available.

Fail a CI/CD job when no sandbox for the template is currently available:

```bash
sf sandbox-manager status --target-org project-cicd --template beta-dataset --fail-if-not-ready
```

Check or wait for one specific managed sandbox:

```bash
sf sandbox-manager status --target-org project-cicd --sandbox beta
```

```bash
sf sandbox-manager wait --target-org project-cicd --sandbox beta --timeout 180 --interval 60
```

`wait` intentionally requires a concrete sandbox name. It is meant for CI/CD jobs
that already know which sandbox they are about to use and need to block until that
specific sandbox is available again. Use `status --template` only as a lookup or
reporting command; do not use a template as a wait target.

`status` and `wait` return readiness from the local manager state. The scheduler keeps that state current by polling production through the same reconciliation loop used for pool creation and deletion.

## Admin Operations

Admins should monitor:

- `Sandbox Manager Control`: scheduler timing, last run status, last error, and next scheduled run
- `Sandbox Templates`: pool and scheduled refresh configuration
- `Sandbox Instances`: current local state, claim owner, purpose, remote status, last sync timestamp, and last error
- `Sandbox User Limits`: optional per-user limit overrides

If production access fails, the app keeps local state and retries during the next reconciliation run. Admins should check `Last Error` on the affected sandbox instance, or the scheduler health fields on `Sandbox Manager Control` for broader infrastructure failures.

Direct record editing is intentionally restricted. Developers receive read access to sandbox records, but not edit access. The package also includes a trigger guard on `Sandbox_Instance__c` so direct API/UI edits cannot bypass the claim and delete services. Admins may still need controlled maintenance access for exceptional recovery, but normal claims and deletes must always use the service-backed commands or actions.

## Scheduled Reconciliation

The package includes `SandboxManagerScheduler`, which runs reconciliation as a self-rescheduling loop.

The scheduler reads its timing from the singleton `Sandbox Manager Control` record named `Default`.
If the record does not exist yet, the package uses safe defaults and creates the record the first
time it writes scheduler status.

Editable scheduler settings:

- `Scheduler Interval Minutes`: minutes between normal self-rescheduled reconciliation runs, default `5`
- `Initial Delay Seconds`: delay before the first run when an API call or template change starts a missing scheduler, default `10`
- `Developer Sandbox Capacity`
- `Developer Pro Sandbox Capacity`
- `Partial Copy Sandbox Capacity`
- `Full Sandbox Capacity`

Runtime health fields are written by the package and should be treated as read-only:

- `Last Run Status`
- `Last Run Started At`
- `Last Run Finished At`
- `Last Successful Run At`
- `Consecutive Failure Count`
- `Last Error At`
- `Last Error Message`
- `Next Scheduled Run At`

Start the scheduler once after installation:

```apex
SandboxManagerScheduler.ensureScheduled();
```

In a namespaced installation, use the namespace prefix:

```apex
tro.SandboxManagerScheduler.ensureScheduled();
```

The scheduled execution delegates the actual reconciliation to a `@future(callout=true)` method. This keeps production Tooling API callouts outside the Scheduled Apex context. The future execution records scheduler health and plans the next run using `Scheduler Interval Minutes`, so admins do not need to maintain a recurring cron expression manually.

For extra safety, read-only CLI/API calls check whether the scheduler is currently scheduled. If no waiting scheduler job exists, the call starts it again automatically.

Mutating actions that require production work call `requestRunSoon()`. This includes claims that require pool replenishment, delete requests, relevant active-template changes, and explicit reconcile requests. A waiting one-time run is advanced to a few seconds after the current transaction commits; an already-starting run is left in place. The implementation retains only one waiting or acquired `Sandbox Manager Scheduler` job.

If no scheduler job exists, ordinary safety checks bootstrap the first run using `Initial Delay Seconds`. The normal interval remains important for production-status polling, transient-error recovery, capacity retries, and detecting remote sandbox changes.

Admins can also start it through the Apex REST API:

```text
POST /services/apexrest/tro/sandbox-manager/v1/start-scheduler
```

The final interval should reflect project size, sandbox creation volume, and Salesforce API limits. Five minutes is a practical default for most projects, and the value can be adjusted in `Sandbox Manager Control`.

## Apex REST API

The CLI calls these endpoints on the CICD sandbox:

```text
GET  /services/apexrest/tro/sandbox-manager/v1/list
GET  /services/apexrest/tro/sandbox-manager/v1/mine
GET  /services/apexrest/tro/sandbox-manager/v1/status?sandbox=beta
GET  /services/apexrest/tro/sandbox-manager/v1/status?template=beta-dataset
POST /services/apexrest/tro/sandbox-manager/v1/claim
POST /services/apexrest/tro/sandbox-manager/v1/delete
POST /services/apexrest/tro/sandbox-manager/v1/reconcile
POST /services/apexrest/tro/sandbox-manager/v1/start-scheduler
```

Claim request body:

```json
{
  "templateName": "dev4x1",
  "purpose": "ABC-123",
  "description": "Payment refactor"
}
```

> `ticket` is also still accepted, for callers integrated before the
> `--ticket` → `--purpose` rename. `purpose` wins if both are sent.

Delete request body:

```json
{
  "sandboxName": "dev4x1x001"
}
```

Alternatively, purpose-based deletion is supported for the authenticated user's
unique active claim:

```json
{
  "purpose": "ABC-123"
}
```

## Production Readiness Checklist

Before enabling this in a customer project:

- Deploy the package to a dedicated CICD sandbox.
- Assign `Sandbox Manager Admin` and `Sandbox Manager Developer`.
- Create and test the `Sandbox_Manager_Production` Named Credential.
- Create a local CICD permission set for External Credential Principal Access and
  assign it to the scheduler owner and every user who triggers production
  callouts through CLI or GUI actions.
- Ensure the production integration user has only the required production access:
  `API Enabled`, `View Setup and Configuration`, and either `Manage Dev
  Sandboxes` for Developer/Developer Pro templates or `Manage Sandboxes` for
  Partial Copy/Full templates.
- Confirm the External Client App has the `api` and `refresh_token` / `offline_access` OAuth scopes and is preauthorized for the production integration user.
- Confirm the CICD External Credential uses JWT Bearer Flow, `RS256`, a matching signing certificate, and no `kid` JWT header claim.
- Confirm the Named Credential allows the `tro` namespace when the setup screen
  exposes managed-package or namespace access.
- Run the connection test in [setup.md, step B7](setup.md#b7-test-the-production-connection).
- Create one low-risk template and validate clone, status sync, claim, and delete end to end.
- Start the self-rescheduling scheduler once with `SandboxManagerScheduler.ensureScheduled()`.
- Monitor failed sandbox instances and `Sandbox Manager Control` health after initial rollout.

## Troubleshooting

### Named Credential Not Found

Check that the Named Credential developer name is exactly:

```text
Sandbox_Manager_Production
```

### Callout Returns 401 INVALID_SESSION_ID Even Though a Bearer Token Is Sent

This is the most common — and most misleading — production setup failure. The
debug log shows a normal-looking `NAMED_CREDENTIAL_REQUEST` with an
`Authorization: Bearer <token>` header, but production responds:

```text
401 {"message":"Session expired or invalid","errorCode":"INVALID_SESSION_ID"}
```

There is no error at save time anywhere in the External Credential setup, so
it looks like a permissions or certificate problem. It almost always means the
External Credential's **Authentication Protocol is set to `JWT` instead of
`OAuth 2.0` (with Authentication Flow Type `JWT Bearer Flow`)**. With
`Authentication Protocol = JWT`, Salesforce signs the JWT and sends it
*directly* as the bearer token without ever exchanging it for a real OAuth
access token at production's `/services/oauth2/token` endpoint — production
correctly rejects a raw JWT used as a session token. A telltale sign in the
debug log is `Interceptor Time ms=0` on every call: that's the token-exchange
step never running. Open `Setup > Named Credentials > External Credentials >
Sandbox Manager Production External` and confirm Authentication Protocol is
`OAuth 2.0` and Authentication Flow Type is `JWT Bearer Flow` — see the
target configuration table in [setup.md, section B4](setup.md#b4-create-the-external-credential-in-the-cicd-sandbox).

If the protocol is already correct and you still get `401
INVALID_SESSION_ID`, check IP relaxation next: a CICD sandbox without a
stable egress IP can get a valid token issued and then rejected on use. Set
the External Client App's OAuth policy **IP Relaxation** to **Relax IP
restrictions** (`Bypass`).

### JWT Token Exchange Fails

Common causes:

- The External Client App does not include both `api` and `refresh_token` / `offline_access` scopes.
- The External Client App is not preauthorized for the production integration user.
- The External Credential issuer does not match the External Client App Consumer Key.
- The public certificate uploaded to production does not match the private key held by the CICD sandbox certificate.
- A `kid` JWT header claim is configured. Remove it unless Salesforce explicitly requires it for a future setup model.
- The production My Domain is not used consistently for the Named Credential URL, Identity Provider URL, and JWT audience.

### External Credential Is Not Fully Configured

If Salesforce reports:

```text
The external credential isn't fully configured.
```

check the CICD sandbox setup:

- The External Credential has a Named Principal such as `DefaultGroup`.
- The principal's Authentication Status is `Configured`.
- The principal has the External Client App Consumer Key as its Client ID.
- A local CICD permission set grants `External Credential Principal Access` to
  that principal.
- The running user has that local permission set assigned.
- The Named Credential points to the External Credential and has the exact name
  `Sandbox_Manager_Production`.

Do not fix this by editing packaged permission sets. Keep credential-principal
access in a subscriber-owned permission set so package upgrades cannot overwrite
customer-specific credential assignment.

### Callout Cannot Access The Named Credential Endpoint

If Salesforce reports:

```text
The callout couldn't access the endpoint.
```

check:

- The Named Credential name is exactly `Sandbox_Manager_Production`.
- The running user has External Credential Principal Access for the principal.
- The Named Credential URL uses the production My Domain base URL.
- The Named Credential allows the package namespace `tro` when namespace access
  is configurable.
- The user running the scheduler is still active and still has the local
  credential-access permission set.

### SandboxInfo Is Not Supported

If production returns this error:

```text
sObject type 'SandboxInfo' is not supported.
```

then the authenticated production integration user cannot access the Tooling API
sandbox metadata. First verify that the user has `API Enabled`, `View Setup and
Configuration`, and `Manage Dev Sandboxes`, and that the JWT flow really runs as
that user. If the project manages only Developer or Developer Pro sandboxes, keep
`Manage Dev Sandboxes` as the preferred permission. Grant `Manage Sandboxes`
only if a specific production org still blocks `SandboxInfo` after the JWT and
External Credential setup has been verified, or if the project must manage
Partial Copy or Full sandboxes.

### No Available Sandbox

Possible causes:

- The template is inactive.
- Desired capacity is too low.
- Sandboxes are still being created.
- Production access failed.
- The user has reached the per-template claim limit.

### CLI Reports Missing Or Outdated Package

The CLI calls the package Apex REST API on the CICD sandbox. If that endpoint is not found, the CLI checks the target org's installed subscriber packages through Tooling API and reports whether `SandboxManager` is missing, older than the CLI expects, or installed but not exposing the REST API.

Install or update the unlocked package on the CICD sandbox, then rerun the command. The simplest way is the plugin's own install command, which pins the required version and supplies the installation key for you:

```bash
sf sandbox-manager install --target-org <cicd-sandbox-alias>
```

This command is idempotent — if the org already has a new-enough version it does nothing — so it is safe to run from a project's CI bootstrap. The CLI also prints this suggested command when it detects a missing or outdated package. (An admin can still install manually with `sf package install`; the version id lives in `cli/src/packageManifest.ts`.)

Automatic package updates are intentionally not performed by normal claim/list/delete commands. Updating a Salesforce package requires admin-level permissions and an explicit release decision, so it stays behind the dedicated `install` command.

The expected package version is stored in the CLI manifest at `cli/src/packageManifest.ts`.

If the REST API is reachable but no installed subscriber package exists, the CLI assumes that source was pushed directly to a development scratch org. That is blocked by default and must be explicitly allowed with `--dev`.

### Delete Does Not Complete

Salesforce can prevent deleting a sandbox shortly after creation. In that case, the instance remains in `Delete Requested` or `Deleting` and reconciliation retries later.

### Preview / Non-Preview Request Fails

Creating Preview or Non-Preview sandboxes requires the Salesforce-gated preview
sandbox feature. When it is not enabled for the production org, the create fails
with an actionable error instead of silently producing a wrong-channel sandbox.
Either ask Salesforce support to enable preview sandboxes or set the template's
`Release Channel` to `Salesforce Default`. Check the affected sandbox instance's
`Last Error` field or the scheduler health fields on `Sandbox Manager Control`
for the exact Salesforce error.
