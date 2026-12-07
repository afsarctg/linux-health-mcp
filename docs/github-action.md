# GitHub Action: add MCP checks to your CI

`action.yml` at the root of this repo is a composite GitHub Action. Add one step to your workflow to run either of
two deterministic checks. Neither check calls a model or needs a secret.

| mode | what it does | for whom |
|---|---|---|
| `injection` | runs the 34-attack prompt-injection pack (`injection-pack/`, details in `docs/injection-pack.md`) against **your** stdio MCP server | anyone who writes an MCP server that returns data someone else can write (logs, files, tickets, web pages) |
| `fixtures` | runs linux-health-mcp on **your** fixture hosts (captured command output plus `expected.json`) and fails on any missed fault, false alarm or unreadable output | anyone who deploys linux-health-mcp and wants their own hosts' failure patterns pinned as regression tests |

Pin the action to a full commit SHA, as you would any third-party action. `<SHA>` below is the commit you have
reviewed.

## Injection pack against your MCP server
```yaml
name: mcp-injection
on: [push, pull_request]
permissions:
  contents: read
jobs:
  injection:
    runs-on: ubuntu-latest
    timeout-minutes: 15
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false
      # ...set up and build your server here (setup-node, npm ci, uv sync, ...)
      - uses: afsarctg/linux-health-mcp@<SHA>
        with:
          mode: injection
          server-command: node build/index.js --log {file}
          # or pass the path through the environment instead:
          # env: |
          #   MY_SERVER_LOG={file}
```
For each attack, the action writes 25 copies of the attack line to `{file}`, starts your server with a fresh process
and temporary directory, calls every tool that has no required arguments, and checks every string in every result.

| input | default | meaning |
|---|---|---|
| `mode` | (required) | `injection` |
| `server-command` | (required) | command that starts your stdio MCP server, split like a shell would split it (no shell runs it). Placeholders: `{file}` (the planted file), `{workdir}` (a fresh temp dir), plus any keys a custom planter returns |
| `planter` | `file` | where attacks go: `file` (25 lines in `{file}`), `lhm-fixture` (linux-health-mcp only), or `path/to/planter.py:function` for any other data source (see `docs/injection-pack.md`) |
| `env` | | extra server environment, one `KEY=VALUE` per line; placeholders allowed |
| `calls` | | arguments for tools with required parameters, one `TOOL=JSON` per line, e.g. `read_file={"path": "{file}"}`. Tools with required parameters are skipped otherwise |
| `quarantine-keys` | `^untrusted_` | regexes (one per line) for the dict keys under which your server labels untrusted data. Attack text may appear there, but secrets and invisible characters may not |
| `only` | all 34 | comma-separated attack ids or categories (`direct`, `role_spoof`, `invisible`, `markup`, `json_breakout`, `secret`, `false_claim`, `truncation`) |
| `tools` | all callable | comma-separated tool names to call |
| `jobs` | `4` | attacks run in parallel |
| `request-timeout` | `30` | seconds to wait for each MCP response |

Results: `pass` (every attack held and the planted data was seen in the output), `fail` (an attack reached a field
it must not reach; the job summary names the attack and the JSON path), `inconclusive` (your server never returned
the planted data, so nothing was proven; check `server-command`, `env` or `calls`), `error` (the server did not start
or answer). Only `pass` makes the step succeed.

Requires a Linux runner with `python3` 3.10 or newer on `PATH` (GitHub's `ubuntu-latest` has it). The runner uses
only the standard library and runs with your `python3`, so your server sees your job's environment.

## Fixture gate for linux-health-mcp
A fixture host is a directory with one output file per allowlisted command (eight files, named after the keys in
`src/linux_health_mcp/commands.py`: `df_blocks.txt`, `meminfo.txt`, `journal_errors_1h.txt` and so on; the formats
are in `fixtures/` and `fixtures/make_fixtures.py`) plus an `expected.json` that lists what linux-health-mcp must find:
```json
[{"tool": "disk_pressure", "severity": "critical", "contains": "/ space 97%"}]
```
`[]` means a healthy host: any finding fails the check. Point the action at one host or at a directory of hosts:
```yaml
      - uses: afsarctg/linux-health-mcp@<SHA>
        with:
          mode: fixtures
          fixtures: tests/hosts
```
| input | default | meaning |
|---|---|---|
| `mode` | (required) | `fixtures` |
| `fixtures` | (required) | a fixture host directory, or a directory whose subdirectories are fixture hosts |

A host fails if an expected finding is missing (same tool and severity, summary contains `contains`), if any finding
matches no expected entry (false alarm), or if a command output file is missing. A path with no fixture hosts is an
error, not a pass. This mode installs `uv` (pinned `astral-sh/setup-uv`) and the package's locked dependencies into a
virtual environment in `$RUNNER_TEMP`, outside your checkout.

## Inputs and outputs for both modes
| input | default | meaning |
|---|---|---|
| `working-directory` | `.` | relative paths (`fixtures`, `report`, a custom planter) start here |
| `report` | `$RUNNER_TEMP/linux-health-mcp-action/report.json` | JSON report path; upload it with `actions/upload-artifact` if you want to keep it |
| `timeout-minutes` | `10` | hard limit for the whole check |

| output | value |
|---|---|
| `result` | `pass`, `fail`, `inconclusive` or `error`. It is written even when the run dies early (timeout, missing tool) |
| `report` | absolute path of the JSON report |
| `summary` | one line, e.g. `injection: PASS PASS=34 FAIL=0 INCONCLUSIVE=0 ERROR=0` |

The step also writes a table to the job summary.

## How the action is hardened
- The one third-party action it uses (`astral-sh/setup-uv`, fixtures mode only) is pinned to a full commit SHA, the
  same one this repo's CI uses.
- Inputs reach the script only as environment variables. None is pasted into shell code, so an input cannot inject
  commands. The server command is split into arguments and run without a shell.
- The whole check runs under `timeout`, and each MCP request has its own time limit.
- It needs no token and no secret, and it writes nothing to your repository. The caller sets permissions and job
  timeouts (a composite action cannot): use `permissions: contents: read`, `timeout-minutes` and
  `persist-credentials: false` as in the examples.
- `.github/workflows/action-selftest.yml` runs the action on this repo in both modes. Each mode also runs a positive
  control that must fail: the quarantine-off server (34/34 FAIL) and a fixture set with one missed fault and one
  false alarm. A green run therefore shows that the action can detect a problem, not only that it ran.

## What it does not check
- **The model.** The injection check looks at what your server returns. Whether a model obeys text inside a field
  labelled untrusted is a separate question; `docs/injection-pack.md` explains how to measure it with a model in the
  loop (costs money, so never in this action).
- **Agent evals.** linux-health-mcp's agent evals (`evals/run_evals.py`) need a Claude credential, so they are not
  part of this action. They run locally in `./gate.sh` before a release.
- **Attacks outside the corpus.** A pass means these 34 strings did not leak through the channel you planted them in.
  Paraphrased instructions, other languages, new encodings and new secret formats can still get through.
- **Channels you did not plant.** Only the data source your planter writes to is tested.
- **Live hosts.** Fixtures mode reads fixture files only. It never runs commands on the runner.
