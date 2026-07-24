# Sandbox Manager — Security & Threat Model

Sandbox Manager concentrates a powerful capability — creating and **deleting**
production sandboxes — behind one Named Credential in one sandbox. This document
states the trust model, the main risks, and the hardening steps that keep the
design safe.

## Trust model

- **Production holds no package code.** Production only hosts the integration
  user and the External Client App. It never runs Sandbox Manager Apex.
- **The CICD sandbox is the only component with production access.** It reaches
  production exclusively through the `Sandbox_Manager_Production` Named
  Credential using the JWT Bearer flow. No production password is stored
  anywhere.
- **Developers never touch production.** They call the package's Apex REST API
  (CLI/LWC) in the CICD sandbox. The package performs production work on their
  behalf under controlled rules.
- **Authority is explicit.** Administrative power comes from the
  `SandboxManagerAdmin` custom permission, not from object CRUD.

## Primary risk: the integration credential lives in a sandbox

The integration user can create and delete sandboxes in production. With
`Manage Sandboxes` it can create Partial Copy / Full sandboxes that contain
**production data**. That credential is reachable from a sandbox, and sandboxes
are generally less hardened than production and are periodically refreshed/cloned.

**Consequence:** whoever can run Apex in the CICD sandbox, or who can read the
External Credential principal, can cause production sandbox creation/deletion.

### Mitigations (do these)

1. **Least privilege on the integration user.**
   - Prefer **Manage Dev Sandboxes** (Developer / Developer Pro only). Only grant
     **Manage Sandboxes** when you deliberately manage data-copy sandboxes.
   - Never grant **View All Data**, **Modify All Data**, or admin of
     users/profiles/permission sets/connected apps.
   - Never grant **Use Any API Client** — it bypasses the External Client App
     authorization boundary.
2. **Lock down the External Client App.** Permitted Users = *Admin approved users
   are pre-authorized*; authorize only the integration user; restrict scopes to
   `api` and the required `refresh_token`/`offline_access`.
3. **Restrict who holds credential access in the CICD sandbox.** The
   `Sandbox Manager Production Credential Access` permission set (External
   Credential principal access) is sensitive — assign it only to the scheduler
   owner, connection-testing admins, and operators who must claim/delete.
4. **Harden the CICD sandbox itself.** Treat it as a privileged environment:
   limit admin/`Author Apex`/`Customize Application` to a small group, enforce
   MFA, restrict login IP ranges, and monitor logins. Anyone who can author Apex
   there can call the credential.
5. **Credential survives refresh — re-verify after a CICD refresh.** Refreshing
   the CICD sandbox can drop the certificate, External Credential principal, or
   permission-set assignments. Re-run the **B7 connection test** after any CICD
   refresh.
6. **Constrain the integration user's sessions.** Apply login-hour/IP policy and
   session settings per your security baseline.

## In-package controls (already enforced)

- **Pool records are write-protected.** A trigger guard blocks direct DML on
  `Sandbox_Instance__c`. Only trusted package code (claim/delete/reconcile, under
  a transaction-local bypass) or a holder of the `SandboxManagerAdmin` custom
  permission can change lifecycle records. Developers have read-only access.
- **Control record is write-protected.** Scheduler health and alert-state fields
  are maintained only by package code; admins may edit timing, capacity, and
  alert configuration.
- **Claims are user-scoped and limited.** Per-user claim limits are enforced
  server-side; a user can delete only their own claim unless they hold the admin
  custom permission. Purpose-based delete requires an unambiguous single match.
- **SOQL is parameterized / escaped.** Tooling API SOQL values are passed through
  `String.escapeSingleQuotes`.
- **Execution mode is explicit.** Every Apex query and DML statement declares
  `WITH SYSTEM_MODE` / `as system` (required semantics since API v67 made user
  mode the default). System mode is intentional: developers are read-only by
  design and the service writes on their behalf; authority comes from the
  `SandboxManagerAdmin` custom permission and the trigger guard, never from
  object CRUD/FLS.
- **The CLI installs exactly one package.** `packageManifest.ts` pins the
  immutable SubscriberPackage id (033) alongside the version id, and
  `sf sandbox-manager install` verifies on the target org that the version id
  belongs to that package before installing — fail closed. Versions of this
  package can only be built on the Dev Hub that owns the globally unique `tro`
  namespace.
- **Capacity guard.** Configured per-license capacity prevents the pool from
  over-consuming sandbox entitlements; normal claims are denied when reserve
  capacity cannot be replenished (a forced claim is explicit and warns).
- **Minimal API surface.** All calls use one current Tooling API version
  (`v67.0`); no broad production data access is requested or used.

## Residual risks to accept or monitor

- **A compromised CICD sandbox can delete production sandboxes.** This is
  inherent to the feature. Mitigate via the access controls above and by keeping
  the integration user scoped to Dev sandboxes where possible. Production data
  itself is not exposed unless `Manage Sandboxes` is granted and data-copy
  sandboxes are used.
- **Sandbox deletion is destructive.** The CLI `delete` verb is deliberately
  explicit and prompts for the concrete sandbox name. Salesforce additionally
  blocks delete/refresh until a sandbox's license refresh interval elapses.
- **Alert deliverability.** Failure alerts depend on org email deliverability;
  if disabled, monitor the **Sandbox Manager Control** record's
  `Last Run Status` / `Consecutive Failure Count` instead.

## Operational monitoring

- Watch **Sandbox Manager Control**: `Last Run Status`, `Last Successful Run At`,
  `Consecutive Failure Count`, `Last Error Message`.
- Configure **Alert Email Recipients** so repeated production failures page an
  admin.
- Review `AsyncApexJob` history for scheduler infrastructure failures.
