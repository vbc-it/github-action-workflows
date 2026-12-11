# AGENTS.md

Guidance for coding agents working in this repository.

## Scope

- This repository provides reusable GitHub Actions workflows for Ansible collection CI.
- Primary workflow under development is [ansible-collection](.github/workflows/ansible-collection.yml).
- [container-image](.github/workflows/container-image.yml) builds one image with `docker build` in a job without secrets, hands it over as an OCI archive artifact to a `push` job (caller's `push_environment`) that pushes it with `skopeo --preserve-digests`, and optionally launches an AAP job template by digest from a `deploy` job (caller's `deploy_environment`). Keep credentials out of `build` (except the caller's `build_secrets` and the read-only `pull_registry_password` for private base images, which goes to a docker config of its own under `RUNNER_TEMP`); `sign`/`provenance` run in `push`, which therefore declares no `permissions` and inherits the caller's grant. The betterleaks secret scans (source before the build, image layers/config/SBOM before any upload) also run in `build`. The image scan leaves out the base image's layers unless `image_scan_base_layers`: the leading layers whose `rootfs.diff_ids` equal all layers of an image in BuildKit's provenance materials (`docker build --metadata-file`, resolved with `skopeo inspect --config`); when that fails, every layer is scanned. The image scan leaves out the `generic-*` rules and extends the repository's config (`[extend] path`, so an old `[allowlist]` table keeps working) with a built-in allowlist of files every image has (`usr/share/{doc,man,info,licenses}/`, `doc(s)/` below `usr/`, `magic.mgc`, the snakeoil key); `tests/container_image_docs` must pass with it. Its fixture is `tests/container_image` (checks a build secret; self-test also runs `sbom`); `tests/container_image_leak` must fail the image scan, which `tests/secret_scan/test_secret_scan.sh` (test-self job `secret-scan-logic`) asserts by running the extracted scan steps; the same script pushes `tests/container_image_base` (a base image with a fake token) to a local registry and asserts for the targets of `tests/container_image_on_base` that the base token passes by default and fails with `image_scan_base_layers`, and that tokens the build adds (`COPY`, `COPY --from` a builder stage, final stage `FROM` a builder stage) fail; pushing, signing and provenance are not covered by the self-test. `tests/aap/test_aap_deploy.sh` (test-self job `discover-logic`) runs the extracted "Launch AAP job and wait for it" step against a mock AAP controller API (`tests/aap/mock_aap_api.py`): the job link, `::notice::` and outputs, and with `aap_job_output` the job events streamed inside `::stop-commands::` in counter order.
- [dependabot-auto-merge](.github/workflows/dependabot-auto-merge.yml) runs `gh pr merge --auto` for Dependabot pull requests whose update type (from `dependabot/fetch-metadata`) is in `update_types`; it never approves. test-self calls it with `update_types: none`, so it only checks that callers can use it.
- Self-test entrypoint is [test-self](.github/workflows/test-self.yml).

## First Files To Read

- [README](README.md) for workflow purpose and public inputs.
- [ansible-collection workflow](.github/workflows/ansible-collection.yml) for source-of-truth job behavior.
- [legacy test fixture README](tests/ansible_collections/legacy_collection/README.md) for fixture intent.

## Local Validation Commands

Run from repository root unless noted otherwise.

- Pre-commit checks:
  - `pre-commit run -a`
- Workflow fixture dependencies (legacy):
  - `cd tests/ansible_collections/legacy_collection && uv sync --dev`
- Workflow fixture dependencies (native):
  - `cd tests/ansible_collections/native_collection && uv sync --dev`
- Molecule scenario discovery (legacy role directory):
  - `cd tests/ansible_collections/legacy_collection/roles/<role> && uv run molecule list -f yaml`
- Molecule scenario discovery (native collection root):
  - `cd tests/ansible_collections/native_collection && uv run molecule list -f yaml`
- Discover step unit tests (needs bash 4+, jq and both fixtures synced):
  - `tests/discover/test_discover.sh`
- container-image secret scan step tests (needs git, jq, docker with buildx, skopeo, uv and Docker Hub access; runs a local `registry:3.0.0` on a `127.0.0.1` port; `BETTERLEAKS=<path>` uses a local betterleaks, e.g. on macOS):
  - `tests/secret_scan/test_secret_scan.sh`
- ansible-collection secret scan step tests (bash 4+, git, jq, PyYAML; outside Linux set `BETTERLEAKS_BIN` to a betterleaks 1.10.1 binary):
  - `PYTHON=tests/ansible_collections/legacy_collection/.venv/bin/python tests/secret_scan/test_ansible_collection.sh`
- Lock job and Molecule plan tests against a mock GitHub API (needs bash 4+, curl, jq, PyYAML):
  - `PYTHON=tests/ansible_collections/legacy_collection/.venv/bin/python tests/lock/test_lock.sh`
- container-image AAP launch step tests against a mock AAP API (needs bash 4+, curl, jq, PyYAML):
  - `PYTHON=tests/ansible_collections/legacy_collection/.venv/bin/python tests/aap/test_aap_deploy.sh`

## Developing With Archon

[Archon](https://github.com/coleam00/Archon) workflow `gaw-ship` (`.archon/workflows/gaw/ship/`) takes an issue or request to a reviewed, ready pull request through Archon's bundled `archon-ship`, then runs the local checks above (`uv sync`, `pre-commit run -a`, the discover and lock tests) at the pull request's head:

```bash
archon workflow run gaw-ship --branch fix/<topic> "Implement issue #<n>" --detach
archon workflow get <run-id> --json   # outcome succeeded = delivered and verified locally
```

- The run never merges, tags or releases; review and merge stay on GitHub.
- A ready pull request with outcome `failed` was delivered but its local checks failed. The logs are under the run's artifacts in `local-gate/`.
- Operator prerequisites: Archon 0.17.1 or later with `archon doctor` green (a provider added with `archon provider add <provider>` and set as default), the GitHub forge plugin (`archon plugin add coleam00/Archon/plugins/forge-github`) with a `GH_TOKEN` that can read and write this repository's pull requests (check it with `archon forge check --data '{"repo":{"host":"github.com","path":"vbc-it/github-action-workflows"},"operations":["pr.view","pr.create"]}'`; a run checks every operation the SDLC pack needs when it starts), and `gh`, `jq`, `curl`, `uv`, `pre-commit` and a bash 4 or later installed. The `preflight` node names anything missing before the first model call.
- Project policy for triage and review is in `.archon/sdlc/policy/`; SDLC pack settings are in `.archon/packs/sdlc.yaml`.
- The SDLC intake and build queues also run on their own from a maintainer's Archon install: a new issue by a login in `.archon/sdlc/policy/maintainers.json` is triaged and gets an `archon-*` route label; every build round then waits for that maintainer's answer (`build_lane: manual`). Other authors' issues get `archon-needs-maintainer` until a maintainer adds the `archon-triage` label. Nothing is merged by Archon.
- After changing the workflow: `archon validate workflows gaw-ship` and `archon workflow test gaw-ship`.

## Repository Conventions

- Keep reusable workflow behavior centralized in [ansible-collection workflow](.github/workflows/ansible-collection.yml); avoid duplicating logic in callers.
- Preserve support for both fixture patterns:
  - Legacy layout: role-local `molecule/` folders.
  - Native layout: collection-level `extensions/molecule/` with role/scenario naming.
- Prefer minimal, targeted edits. Do not reformat unrelated YAML blocks.

## Important CI Behavior To Preserve

- Job order: `pre-commit`, `secret-scan` (when `secret_scan`; `contents: read`, no secrets), `ansible-lint`, `sanity`, `changes` and `build` (when `build_collection`) all start after `validate-release` and run in parallel; `discover` (`contents: read`) runs after `changes`; `molecule` (unlocked scenarios, `contents: read`) and `molecule-lock` run after `discover`; `molecule-locked` (scenarios in `molecule_lock_scenarios`, `contents: read`) runs after `molecule-lock`, and `molecule-unlock` (`always()`) after `molecule-locked`. Only `changes` and the two lock jobs keep the caller's token, and they run no repository code (no `uv`, Molecule or pre-commit); `check` needs all of them; on tag runs with publishing enabled, `build-collection` (GitHub-hosted, no secrets) runs after `check`, and `publish-automationhub` (artifact only, in the caller's environment) runs after `build-collection`.
- `validate-release` refuses tag runs with `publish_to_automationhub` that would not test all roles (`test_all_roles_on_tag` and `force_all_roles` false) unless `allow_untested_publish`; keep its condition in sync with the `changes` job's "Set test scope" step.
- Molecule secrets are opt-in: by default (`molecule_secret_scenarios: '[]'`, `galaxy_token_servers: published`) no scenario receives `op_service_account_token` or `galaxy_server_token` and the op CLI is not installed; `discover` warns when a secret is passed with an empty list.
- Sanity matrix comes from the `sanity_ansible_versions` input (default `stable-2.16`, `stable-2.17`, `stable-2.18`).
- All actions, including first-party `actions/*`, are pinned to release commit SHAs with a `# vX.Y.Z` comment. The repository setting "require SHA pinning" enforces this, so a tag reference fails the run.
- Discovery must continue to:
  - Respect `force_all_roles` and event-based full-run conditions.
  - Map changed files to roles (`roles/<role>/`, `extensions/molecule/<role>/`) and select all roles for shared Molecule files, `molecule_env_file` and `molecule_all_roles_paths`.
  - Handle Molecule "glob failed" as a skip condition (with a warning) only when no `molecule.yml` exists; any other `molecule list` failure fails discovery.
  - Run native scenarios whose top folder is no role whenever all roles are selected.
  - Keep changeset selection (`dorny/paths-filter`, which needs the caller's token and checkout credentials) in `changes`, and everything that runs caller code (`uv sync`, `molecule list`) in `discover` with `contents: read` and `persist-credentials: false`.
  - Deduplicate discovered role/scenario pairs before matrix fan-out.
- Final `check` job is used for branch protection and must aggregate upstream status.
- Every artifact upload and every publish of the reusable workflows is preceded by a betterleaks scan of exactly that content (the `scan.sh` written by the `install-betterleaks` step), and a finding fails the job before the upload, except that container-image's image scan leaves out layers identical to the build's base image unless `image_scan_base_layers`; the image config and SBOM are always scanned. Scans always use `--redact` and never `--validation`. Commit scans of `pull_request` and `merge_group` read the config and ignore files from the base commit, and commit scans run through a directory whose `.git` file points at the checkout's git dir (betterleaks otherwise also reads `.betterleaksignore` from the scanned repository root), so a pull request cannot allowlist its own leak. All scans use `--ignore-gitleaks-allow`.

## Common Pitfalls

- In this repo, role-scenario naming differs by collection type:
  - Legacy scenarios are discovered per role path.
  - Native scenarios are discovered from collection root and may be `role/scenario`.
- Molecule execution assumes an activated virtual environment in CI jobs.
- Path handling must remain compatible with the `collection-path` workflow input.

## Change Checklist For Agents

- Update [README](README.md) if workflow inputs/behavior change.
- Keep [test-self workflow](.github/workflows/test-self.yml) aligned with reusable workflow expectations.
- If changing discovery logic, validate both fixture collections:
  - `tests/ansible_collections/legacy_collection`
  - `tests/ansible_collections/native_collection`
- Prefer adding comments only where logic is non-obvious.
- Add a [CHANGELOG](CHANGELOG.md) entry for every user-visible change (see "Releasing").

## Releasing

- Every PR that changes caller-visible behaviour adds its entry under `## [Unreleased]` in [CHANGELOG](CHANGELOG.md) (Keep a Changelog sections, `#N` references). Anything that makes callers change their workflow, permissions, secrets, environments or runners also goes into the release's "Breaking changes and migration" checklist and requires a major version.
- To release, rename `[Unreleased]` to `[vX.Y.Z] - <date>`, add a new empty `[Unreleased]`, update the compare links at the bottom and the `@vX.Y.Z` examples in the README and the CHANGELOG header, merge that, and tag the merge commit only after CI on `main` is green.
- `v*` tags are immutable (tag ruleset: no move or delete; immutable releases). A wrong release is fixed with a new version, never by moving a tag. Creating tags and releases is a human step; agents do not create them.
- Callers pin `uses:` by the immutable `v*` tag (`@vX.Y.Z`) and update it with Dependabot; there are no moving major tags, and `@main` is not supported for callers. This applies to callers only: actions used inside this repository stay pinned by SHA.
