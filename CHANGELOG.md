# Changelog

## 0.2.1 (2026-12-19)
### Fixed
- False all-clear: `journalctl` succeeds, with only a warning, when there are no journal files or when the user may not read
  the system journal. `journal_errors` and `service_health` dropped that warning and reported no errors. Every tool now
  lists such a result under `unavailable`. Lines that could be read are still reported.
- `system_overview` now reports a missing CPU count, because the overload check cannot run without it.

148 tests.

## 0.2.0 (2026-12-18)
The Python package code is unchanged from 0.1.0. This release adds the tools built around it and refreshes the PyPI page.

### Added
- Reusable GitHub Action (`action.yml`): runs the injection pack against any stdio MCP server, or a fixture-host gate.
  No model calls and no secrets (`docs/github-action.md`).
- MCP prompt-injection test pack with 34 attacks (`docs/injection-pack.md`).
- Eight Kubernetes troubleshooting labs (`docs/labs.md`).
- Observability stack on kind: Prometheus, Loki, Alloy and Grafana (`docs/observability.md`).
- Keyless Google Cloud deployment with Terraform (`docs/cloud-gcp.md`).

### Fixed
- Injection pack: an unknown `--only` filter, or a run with no attacks, now fails instead of passing.
- GitHub Action: malformed `env` and `calls` entries are reported by position only, never by content.
- Kubernetes self-test Job: the time limit is now 1800 s. The old 300 s limit stopped the weekly CI jobs.

136 tests.

## 0.1.0 (2026-12-05)
- First public release: read-only Linux health tools over MCP, with a fail-closed command allowlist and quarantine for
  untrusted log text.
