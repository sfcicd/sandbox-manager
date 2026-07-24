# Sandbox Manager — Setup Guide

This guide takes you from an empty CICD sandbox to a working Sandbox Manager that
can create, refresh, and delete sandboxes in your production org.

Most rollout problems happen in **Part B (production authentication)**, so that
part is intentionally explicit. Do it carefully once and the rest is easy.

---

## Overview

Sandbox Manager runs entirely inside one **CICD sandbox**. That sandbox is the
only component that can reach production, and it does so through a **Named
Credential** that authenticates as a tightly scoped **production integration
user** using the **OAuth 2.0 JWT Bearer flow** (no stored passwords, no
interactive login).

```text
 Developers / CI              CICD sandbox                      Production
 ---------------              ------------                      ----------

                              +-------------------+             +-------------+
  sf CLI  --+                 |  Sandbox Manager  |             | Tooling API |
  LWC     --+--- Apex REST -->|  package (ns:tro) |--JWT/HTTPS->| SandboxInfo |
  Apex    --+                 +-------------------+             +-------------+
                              via Named Credential
                              Sandbox_Manager_Production
```

Setup has three parts:

- **Part A — Install** the unlocked package in the CICD sandbox.
- **Part B — Production authentication** (the careful part).
- **Part C — Configure** templates and start reconciliation.

### Checklist

```
[ ] A1  Install the unlocked package on the CICD sandbox
[ ] A2  Assign the Sandbox Manager Admin / Developer permission sets
[ ] B1  Create the production integration user (least privilege)
[ ] B2  Create the JWT signing certificate in the CICD sandbox
[ ] B3  Create the External Client App in production (JWT Bearer + cert)
[ ] B4  Create the External Credential in the CICD sandbox
[ ] B5  Create the Named Credential 'Sandbox_Manager_Production'
[ ] B6  Create a CICD permission set for External Credential principal access
[ ] B7  Test the production connection
[ ] C1  Create one or more Sandbox Template records
[ ] C2  Configure license capacity (optional but recommended)
[ ] C3  Configure failure alerts (optional)
[ ] C4  Configure sandbox login URL (optional)
[ ] C5  Start reconciliation
```

---

## Package facts you will need

| Item | Value |
| --- | --- |
| Unlocked package name | `SandboxManager` |
| Namespace | `tro` (objects appear as `tro__Sandbox_Template__c`, etc.) |
| Required Named Credential name | `Sandbox_Manager_Production` |
| Tooling API version used | `v67.0` for all calls |
| Apex callout endpoint | `callout:Sandbox_Manager_Production/services/data/v67.0/tooling/...` |

> **Tooling API version.** Every production call uses one current version
> (`v67.0`), set in a single Apex constant. Preview / Non-Preview clones require
> the Salesforce-gated **preview sandbox feature** to be enabled for the
> production org; if it is not, those creates are rejected with an actionable
> error. `Salesforce Default` clones always work.

---

## Part A — Install the package

### A1. Install the unlocked package on the CICD sandbox

Install the `SandboxManager` package version this CLI requires on the sandbox
you have chosen as your CICD sandbox. The plugin ships an install command that
pins the correct version and supplies the installation key, so this is the
recommended path (it is idempotent and safe to re-run from CI):

```bash
sf sandbox-manager install --target-org <cicd-sandbox-alias>
```

If you already have a new-enough version, it exits without reinstalling. Use
`--wait <minutes>` to change the timeout (default 30).

<details>
<summary>Manual alternative</summary>

You can install the package directly with the core CLI. The required version id
and installation key are recorded in `cli/src/packageManifest.ts`:

```bash
sf package install \
  --package <SubscriberPackageVersionId> \
  --target-org <cicd-sandbox-alias> \
  --wait 30 \
  --security-type AdminsOnly \
  --installation-key <install-key>
```

</details>

### A2. Assign the package permission sets

- **Sandbox Manager Admin** — admins who configure templates, tune control
  settings, and monitor health. This permission set also grants the
  **`SandboxManagerAdmin` custom permission**, which authorizes the two
  administrative powers in the package: exceptional manual maintenance of
  protected pool records, and deleting a sandbox claimed by another user.
- **Sandbox Manager Developer** — users who claim, list, wait for, and delete
  their own sandboxes.

```bash
sf org assign permset --name Sandbox_Manager_Admin --target-org <cicd-sandbox-alias>
sf org assign permset --name Sandbox_Manager_Developer --target-org <cicd-sandbox-alias>
```

> Administrative authority comes **only** from the `SandboxManagerAdmin` custom
> permission, not from object CRUD. A user with broad object access but without
> that custom permission cannot bypass the pool lifecycle guard.

---

## Part B — Production authentication (JWT Bearer flow)

Pick one consistent production **My Domain** URL and use it everywhere below. The
examples use `https://my-domain.my.salesforce.com` — replace it with yours.

### B1. Create the production integration user (least privilege)

In **production**, create or select one dedicated integration user. This user is
the JWT subject and the production identity that creates, monitors, refreshes,
activates, and deletes sandboxes.

Create a production permission set, e.g. `Sandbox Manager Production Integration`,
and grant only the permissions below. The package intentionally ships no
permission set for the production side — the integration user's rights are a
production security decision that stays in your hands:

- **API Enabled**
- **View Setup and Configuration** (required to view sandbox metadata)
- **Manage Dev Sandboxes** — for Developer and Developer Pro templates
- **Manage Sandboxes** — *only* if you must manage Partial Copy or Full
  sandboxes (these can contain production data)

Validated: on a real production org, creating Developer sandboxes via the Tooling
API works with **Manage Dev Sandboxes + View Setup and Configuration + API
Enabled**, without Manage Sandboxes.

Keep the user otherwise minimal:

- Set the user's **language to English**. Salesforce localizes API error
  *messages* into the integration user's language; error classification uses
  locale-independent error codes wherever Salesforce provides them, but some
  friendly-error detection (for example the preview-feature hint) inspects
  message text.
- No **View All Data** / **Modify All Data**.
- No user, profile, permission-set, or connected-app administration.
- No business-object access the integration does not need.
- Do **not** use **Use Any API Client** as a shortcut — it bypasses the External
  Client App authorization boundary.

### B2. Create the JWT signing certificate in the CICD sandbox

Create the signing certificate **in the CICD sandbox** so the private key never
leaves Salesforce.

`Setup > Certificate and Key Management > Create Self-Signed Certificate`

- Label: `Sandbox Manager JWT`
- Unique Name: `Sandbox_Manager_JWT`
- Key Size: `2048` or higher
- Exportable Private Key: **disabled**

Save, then **Download Certificate** (this is the public certificate; the private
key stays in the sandbox).

### B3. Create the External Client App in production

In **production**: `Setup > External Client Apps > New External Client App`
(older orgs: create a **Connected App** instead — the requirement is a JWT Bearer
OAuth client with a digital signature).

OAuth settings:

- Callback URL: `https://login.salesforce.com/services/oauth2/success`
- **JWT Bearer Flow: enabled**
- **Digital signatures: enabled** — upload the certificate from step B2
- OAuth scopes:
  - `Access and manage your data (api)`
  - `Perform requests at any time (refresh_token, offline_access)` — required by
    Salesforce for the JWT token exchange even though the package never uses a
    refresh token
- Permitted Users: **Admin approved users are pre-authorized**
- IP Relaxation: if the CICD sandbox does not have a stable, allow-listed
  egress IP, set this to **Relax IP restrictions** (`Bypass`). With the
  default **Enforce**, production can issue a valid access token and then
  reject its use with `401 INVALID_SESSION_ID` because the calling IP isn't
  trusted — which looks identical to a broken JWT and is easy to misdiagnose.

Save, then copy the **Consumer Key** (used as the JWT issuer below).

Authorize the app for the integration user via a production permission set, e.g.
`Sandbox Manager External Client App Access`, and assign it to the integration
user.

> External Client App policy changes can take a few minutes to take effect. If
> the first connection test fails immediately after a policy change, wait and
> retry before changing anything else.

### B4. Create the External Credential in the CICD sandbox

`Setup > Named Credentials > External Credentials > New`

> **Critical gotcha (validated):** External Credentials are NOT reachable from
> `Setup > External Credentials` directly in every org — go through
> `Setup > Named Credentials`, then open the **External Credentials** tab.
> The **Authentication Protocol** field is exactly what this section gets
> wrong by default: the dropdown's first JWT-shaped option is plainly called
> **JWT** — picking it is the natural mistake. **Do not select it.** With
> `Authentication Protocol = JWT`, Salesforce signs the JWT and sends it
> *directly* as the `Authorization: Bearer` header, without ever calling
> production's token endpoint. Production then rejects every call with `401
> {"message":"Session expired or invalid","errorCode":"INVALID_SESSION_ID"}` —
> there is no error at save time, and the debug log's
> `NAMED_CREDENTIAL_REQUEST`/`RESPONSE` entries show a Bearer credential being
> sent with `Interceptor Time ms=0` on every call, because no token exchange
> ever happens. This is the most common failure mode of the whole production
> setup and is easy to mistake for a certificate or permission problem.

Instead, configure it as a real **OAuth 2.0 JWT Bearer flow**, which exchanges
the JWT for an access token before every callout. The finished External
Credential must look exactly like this:

| Field | Value |
| --- | --- |
| Label | `Sandbox Manager Production` |
| Name | `Sandbox_Manager_Production_External` |
| **Authentication Protocol** | **`OAuth 2.0`** — not `JWT` |
| **Authentication Flow Type** | **`JWT Bearer Flow`** — this option only appears after Authentication Protocol is set to `OAuth 2.0` |
| Identity Provider URL | `https://my-domain.my.salesforce.com/services/oauth2/token` |
| Issuer (`iss`) | the External Client App **Consumer Key** |
| Subject (`sub`) | the production integration **username** |
| Audience (`aud`) | `https://my-domain.my.salesforce.com` |
| Signing Certificate | `Sandbox_Manager_JWT` |
| Signing Algorithm | `RS256` |
| JWT Expiration | `120` seconds |
| Scope | leave empty |

> **Layout gotcha:** the Identity Provider URL field sits directly under
> **Scope**; on this Setup page tabbing or clicking imprecisely can land your
> cursor in the Scope field instead, leaving Identity Provider URL empty.
> Double-check both fields before saving.

> **Gotcha (validated):** do **not** add a `kid` JWT header claim. A `kid`
> value caused Salesforce to reject an otherwise valid JWT with
> `invalid_client`.

Create a **Named Principal** (e.g. `DefaultGroup`, sequence `1`) with Client ID =
the Consumer Key. Its Authentication Status must become **Configured**. If it is
not configured, production calls fail with *"The external credential isn't fully
configured."*

### B5. Create the Named Credential

`Setup > Named Credentials > New`

- Label: `Sandbox Manager Production`
- **Name: `Sandbox_Manager_Production`** (must match exactly)
- URL: `https://my-domain.my.salesforce.com`
- Identity Type: **Named Principal**
- Authentication: **External Credential** → `Sandbox_Manager_Production_External`
- Generate Authorization Header: enabled
- If the screen offers **Allowed Namespaces / Managed Package Access**, add `tro`
  so the namespaced package Apex may use this Named Credential.

### B6. Create a CICD permission set for credential access

Do **not** edit the packaged permission sets for credential principal access.
Create a subscriber-owned permission set in the CICD sandbox, e.g.
`Sandbox Manager Production Credential Access`:

1. `Setup > Permission Sets > New`.
2. Open **External Credential Principal Access > Edit**.
3. Enable the `Sandbox_Manager_Production_External` principal (e.g. `DefaultGroup`).
4. Save.

Assign it to every CICD-sandbox user whose actions can trigger production
callouts:

- the user who owns the self-rescheduling scheduler,
- admins who test the connection,
- CLI/GUI users who claim or delete (those flows can perform capacity/lifecycle
  callouts).

Treat this permission set as sensitive: it lets package code in the CICD sandbox
use the production credential.

### B7. Test the production connection

> **Gotcha (validated):** `tro.SandboxToolingApiClient` is `public`, not
> `global`. Outside the `tro` namespace — which includes Anonymous Apex run in
> the CICD sandbox after installing the package — only `global` members are
> visible. Calling `new tro.SandboxToolingApiClient()` directly fails with
> `Type is not visible: tro.SandboxToolingApiClient`. Drive the test through
> the `global` REST resource instead, the same way the CLI and LWC do.

Run Anonymous Apex in the CICD sandbox to trigger an immediate reconciliation
run, which exercises the production Tooling API callout:

```apex
RestRequest req = new RestRequest();
req.requestURI = '/services/apexrest/tro/sandbox-manager/v1/reconcile';
req.httpMethod = 'POST';
req.requestBody = Blob.valueOf('{}');
RestContext.request = req;
RestContext.response = new RestResponse();
tro.SandboxManagerRestResource.doPost();
System.debug(RestContext.response.responseBody.toString());
```

This schedules the reconciliation job asynchronously (`{"status":"Scheduled"}`)
rather than calling out synchronously. After a few seconds, check the result on
the singleton control record:

```apex
tro__Sandbox_Manager_Control__c control = [
    SELECT tro__LastRunStatus__c, tro__LastErrorMessage__c, tro__ConsecutiveFailureCount__c
    FROM tro__Sandbox_Manager_Control__c
    LIMIT 1
];
System.debug(control);
```

`tro__LastRunStatus__c = 'Success'` and a blank `tro__LastErrorMessage__c`
confirm the JWT Bearer flow is working end to end. If it fails, see
**Troubleshooting** in the user guide before creating templates.

Salesforce references:

- [Configure a JWT Bearer Flow](https://help.salesforce.com/s/articleView?id=sf.configure_oauth_jwt_flow_external_client_apps.htm&type=5)
- [Enable External Credential Principals](https://help.salesforce.com/s/articleView?id=sf.nc_enable_ext_cred_principal.htm&type=5)
- [Preauthorize User App Access Through External Client App Policies](https://help.salesforce.com/s/articleView?id=xcloud.preauth_user_app_access_through_eca.htm&type=5)

---

## Part C — Configure and run

### C1. Create Sandbox Template records

Open the **Sandbox Manager** Lightning app and create one `Sandbox Template` per
source sandbox. See [user-guide.md](user-guide.md#template-configuration) for the
full field reference. Two modes exist:

- **Pool** — keep N claimable clones ready (`Desired Available Count`).
- **Scheduled Refresh** — manage exactly one named sandbox and refresh it every
  `Refresh Every Days`.

### C2. Configure license capacity (recommended)

On the **Sandbox Manager Control** record, set the capacity fields
(`Developer`, `Developer Pro`, `Partial Copy`, `Full`) to your org's purchased
sandbox entitlements. The package then refuses to over-create against a license
type and parks new clones as `WaitingForCapacity` until room is free.

### C3. Configure failure alerts (optional)

On the **Sandbox Manager Control** record:

- **Alert Email Recipients** — comma-separated addresses (blank disables alerts).
- **Failure Alert Threshold** — consecutive failed reconciliation runs before an
  alert is sent (default 3).

You are emailed once per failure streak and again only after a run succeeds and a
new streak forms. Make sure org email deliverability is enabled.

### C4. Configure sandbox login URL (optional)

On the **Sandbox Manager Control** record, set **Production My Domain** to the
same My Domain name used for the `Sandbox_Manager_Production` Named Credential
URL in B5 (e.g. `my-domain`, without `https://` or `.my.salesforce.com` — both
are stripped automatically if pasted). This lets `claim`/`list`/`mine`/`status`
return a direct sandbox login URL, and lets
`sf sandbox-manager claim --alias <name>` log the developer straight into the
sandbox it just claimed. Leave blank to fall back to the generic
`https://test.salesforce.com` sandbox login page.

### C5. Start reconciliation

Reconciliation self-schedules. Any read-only CLI/API call (e.g.
`sf sandbox-manager list`) ensures the scheduler is running, or an admin can call
the `start-scheduler` endpoint. From then on it reschedules itself every few
minutes and is pulled forward automatically after claims, deletes, and template
changes.

---

## What "done" looks like

- `sf sandbox-manager list` returns without a credential error.
- A pool template shows clones moving `Creating → Available`.
- Claiming returns a sandbox name; deleting moves it to `DeleteRequested` and the
  sandbox disappears from production within a day (Salesforce blocks delete and
  refresh until a sandbox's license refresh interval has elapsed — the package
  retries automatically).
