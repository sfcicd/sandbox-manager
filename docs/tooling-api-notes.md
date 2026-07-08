# Tooling API Notes (validated)

These notes record how the production **Tooling API** actually behaves for sandbox
management, verified against a real production org. They explain why the adapter
(`SandboxToolingApiClient`) and reconciler are shaped the way they are.

## API version

- **All calls use one current Tooling API version (`v67.0`).** It is a single
  constant (`SandboxToolingApiClient.DEFAULT_API_VERSION`); bump it to adopt a
  newer version. `v67.0` is the floor across current Salesforce orgs.
- `SandboxInfo.IsNonPreview` is exposed as a creatable field, so Preview and
  Non-Preview clones are created with a single request — **but** the ability to
  create preview sandboxes is a Salesforce-gated org feature (see below).

## SandboxInfo

Fields used: `Id, SandboxName, SourceId, LicenseType, IsNonPreview, Description`.
All are creatable on `v67.0`.

### Create (clone)

`POST /tooling/sobjects/SandboxInfo` with:

```json
{ "SandboxName": "<=10 chars", "SourceId": "<source SandboxInfo Id>",
  "Description": "...", "IsNonPreview": false }
```

- `LicenseType` is **omitted** when cloning from a `SourceId` (clone-from-source
  inherits the source's license).
- `IsNonPreview` is included only for `Preview` (false) / `Non-Preview` (true);
  omitted for `Salesforce Default`.

> **Preview sandboxes are a gated org feature.** Creating Preview / Non-Preview
> sandboxes requires Salesforce to have enabled preview sandboxes for the
> production org. On an org without it, the create is rejected. The adapter
> detects this and raises an actionable error telling the admin to enable the
> feature or use `Salesforce Default`. `Salesforce Default` always works because
> it omits `IsNonPreview` entirely.

### Refresh

`PATCH /tooling/sobjects/SandboxInfo/<id>` **requires a source or license type**:

```json
{ "SourceId": "<source SandboxInfo Id>", "AutoActivate": true }
```

> **Validated gotcha:** a refresh PATCH with only `{"AutoActivate": true}` is
> rejected with `REQUIRED_FIELD_MISSING: "Specify a LicenseType value or a
> SourceId value."` The adapter always includes `SourceId`. (This was a real bug
> caught by live testing.)

### Delete

`DELETE /tooling/sobjects/SandboxInfo/<id>`.

### License refresh interval (delete & refresh)

A freshly created/refreshed sandbox **cannot be deleted or refreshed** until its
license-type refresh interval has elapsed. Observed response:

```
HTTP 400 DEPENDENCY_EXISTS
"You can refresh or delete sandboxes only after the refresh interval for their
 license type has elapsed."
```

Minimum intervals the package assumes: Developer/Developer Pro = 1 day,
Partial Copy = 5 days, Full = 29 days. This is **why** delete is modeled as
`DeleteRequested` and retried every reconciliation pass instead of being assumed
immediate.

## SandboxProcess

Fields: `Id, SandboxInfoId, SandboxName, SandboxOrganization, Status, StartDate,
EndDate`.

- **Selecting** `Status` returns a localized label (e.g. `Completed`, `Deleted`,
  and translated values like `Angehalten`).
- **Filtering** `Status` must use the database codes, not labels:
  `WHERE Status = '1'` returns Completed rows; `WHERE Status = 'Completed'`
  returns nothing.

Canonical status mapping used by the reconciler:

| DB code(s) | Canonical |
| --- | --- |
| `1` | Completed |
| `3`, `G` | Failed |
| `4` | ActivationPending |
| `D` | Deleted |
| `E`, `L` | Deleting |
| anything else | InProgress |

## Integration user permissions (validated)

Creating Developer sandboxes via the Tooling API works with **Manage Dev
Sandboxes + View Setup and Configuration + API Enabled**, without **Manage
Sandboxes**. Use `Manage Sandboxes` only for Partial Copy / Full sandboxes.

## Pagination

Tooling `query` returns `nextRecordsUrl` when results span pages; the adapter
follows it so reconciliation always sees the full production inventory.
