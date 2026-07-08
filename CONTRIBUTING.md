# Contributing to Sandbox Manager

Thanks for your interest in improving Sandbox Manager!

## Reporting bugs and requesting features

Open a [GitHub issue](https://github.com/sfcicd/sandbox-manager/issues). For
bugs, include:

- what you ran (command or UI action) and what you expected,
- the CLI version (`sf plugins`) and installed package version,
- relevant output — please **redact org ids, usernames, My Domain URLs, and
  consumer keys** before posting.

For suspected security issues, do **not** open a public issue — see
[SECURITY.md](SECURITY.md).

## Development setup

The repository contains two artifacts:

- `force-app/` — the Salesforce unlocked package (namespace `tro`)
- `cli/` — the `sf` CLI plugin (TypeScript)

CLI plugin:

```bash
npm install
npm run build
npm test
npm run lint
```

Link the plugin into your local `sf` CLI:

```bash
sf plugins link ./cli
```

Package development happens against a scratch org or developer sandbox. Push
the source and run commands with the `--dev` flag so the CLI accepts a
source-deployed org:

```bash
sf project deploy start --target-org <dev-org>
sf sandbox-manager list --target-org <dev-org> --dev
```

Run the Apex tests:

```bash
sf apex run test --target-org <dev-org> --wait 20 --code-coverage
```

## Pull requests

- Keep changes focused; separate refactoring from behavior changes.
- All Apex changes need test coverage; the package build runs the full test
  suite with coverage enforcement.
- `npm run build`, `npm test`, and `npm run lint` must pass.
- Follow the existing code style (ApexDoc on classes and methods, service-layer
  rules in `SandboxManagerService`, no direct DML on guarded objects outside
  the bypass).
- Never commit org-specific metadata (External Client Apps, credentials,
  certificates) — `.gitignore`/`.forceignore` block the known types; think
  twice before adding new metadata folders.
- Update `CHANGELOG.md` for user-facing changes.

## Release process

Releases are made by the maintainers; see [docs/publishing.md](docs/publishing.md).
