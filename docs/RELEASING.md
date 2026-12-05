# Releasing

A release goes to two places: **PyPI** (the package, published by `.github/workflows/release.yml` via Trusted
Publishing, so no API token exists anywhere) and the **official MCP Registry** (the `server.json` listing, published
with `mcp-publisher`). The registry only points at the PyPI package, so PyPI goes first.

Sources (checked 2026-12-05):
- PyPI Trusted Publishing, pending publisher: https://docs.pypi.org/trusted-publishers/creating-a-project-through-oidc/
- Publish action (attestations on by default): https://github.com/pypa/gh-action-pypi-publish
- MCP Registry quickstart and PyPI ownership rule:
  https://github.com/modelcontextprotocol/registry/tree/main/docs/modelcontextprotocol-io (the registry is in preview;
  breaking changes or data resets may happen before general availability)

## One-time setup (done once, before v0.1.0)
1. PyPI account with 2FA. Under Account > Publishing, add a **pending publisher** (GitHub): owner `afsarctg`,
   repository `linux-health-mcp`, workflow `release.yml`, environment `pypi`, project name `linux-health-mcp`.
   A pending publisher does not reserve the name; if someone else registers it first, it is invalidated.
2. GitHub repo > Settings > Environments > `pypi`: add yourself as a required reviewer (manual approval before each
   upload) and limit deployments to tags `v*`.
3. `mcp-publisher` binary, user-local (no sudo), from the registry's GitHub releases:
   `mcp-publisher_linux_amd64.tar.gz` (a `.sigstore.json` signature sits beside it). Unpack into `~/.local/bin`.

## Every release
1. Bump the version in **three** places, all identical: `pyproject.toml` `version`, `server.json` `version`, and
   `server.json` `packages[0].version`. Then `uv lock`.
2. Local proof:
   ```bash
   ./gate.sh                          # tests + sandbox + mutation checks + agent evals vs baseline
   uv build && uvx twine check --strict dist/*
   uvx check-jsonschema --schemafile <downloaded $schema URL from server.json> server.json
   ```
   Also update the test count in README if it changed. Move old files out of `dist/` first so only the new version is there.
3. Commit, push `main`, wait for CI green.
4. Tag and push the tag: `git tag -a vX.Y.Z -m "vX.Y.Z" && git push origin vX.Y.Z`.
   The workflow refuses to build if the tag is not `v` + the pyproject version, or if `server.json` differs.
5. Approve the `pypi` environment deployment in the Actions run. Check https://pypi.org/p/linux-health-mcp shows
   the new version, and `uvx linux-health-mcp@X.Y.Z` starts (Ctrl-C to stop).
6. MCP Registry (from the repo root, after PyPI shows the version; the registry checks the
   `mcp-name: io.github.afsarctg/linux-health-mcp` line in the README, which PyPI shows as the package description):
   ```bash
   mcp-publisher login github         # GitHub device code; the account must be afsarctg (namespace io.github.afsarctg/)
   mcp-publisher publish
   curl "https://registry.modelcontextprotocol.io/v0.1/servers?search=io.github.afsarctg/linux-health-mcp"
   ```
7. Create the GitHub release from the tag with short notes.

## If something goes wrong
- PyPI never lets you re-upload the same version, even after deleting it. Fix forward with a new patch version.
- Ownership check fails at the registry: the `mcp-name` line must be in the README of the version on PyPI and match
  `server.json` `name` exactly.
- Never add a PyPI API token to the repo or to GitHub secrets; Trusted Publishing replaces it.
