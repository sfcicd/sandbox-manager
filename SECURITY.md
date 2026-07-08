# Security Policy

Sandbox Manager controls creation and **deletion of production sandboxes**
through a production credential held in a CICD sandbox. Security reports are
taken seriously.

## Reporting a vulnerability

Please do **not** open a public GitHub issue for security problems.

Report vulnerabilities privately via
[GitHub Security Advisories](https://github.com/sfcicd/sandbox-manager/security/advisories/new)
("Report a vulnerability").

Include what you found, the affected component (package Apex, CLI, or
documentation/setup guidance), and reproduction steps if possible. You should
receive an initial response within a week.

## Scope

In scope:

- Privilege escalation inside the package (bypassing the trigger guard, the
  `SandboxManagerAdmin` custom permission model, or claim ownership checks)
- Injection into production Tooling API calls
- The CLI acting on the wrong org or leaking credentials

Out of scope:

- Compromise of a CICD sandbox itself (documented residual risk — see the
  [threat model](docs/security.md))
- Salesforce platform vulnerabilities (report those to Salesforce)

## Hardening guidance

The threat model and the recommended mitigations for operating Sandbox Manager
are documented in [docs/security.md](docs/security.md).
