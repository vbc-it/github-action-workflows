# Changelog

All notable changes to the reusable workflows in this repository are documented here.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the
project uses [Semantic Versioning](https://semver.org/). Pull requests and issues are
referenced as `#N` in this repository.

Callers pin a release by its `v*` tag; release tags are immutable, and Dependabot
proposes new releases:

```yaml
uses: vbc-it/github-action-workflows/.github/workflows/ansible-collection.yml@v2.2.0
```

`@main` is not supported for callers.

## [Unreleased]

## [v2.2.0] - 2026-12-10

Fixes for rolling `container-image` out to the image repositories: the image scan stops
reporting files every image ships, private base images can be pulled with a read-only
account, and allowlists are taken from the base commit in the merge queue too (#73). New
reusable workflow `dependabot-auto-merge` (#72). No migration: callers only move their pin;
`pull_registry_username` is optional. Callers now pin by tag (`@v2.2.0`).

### Added

- `dependabot-auto-merge`: new reusable workflow that turns on auto-merge (or merge queue
  entry) for Dependabot pull requests of the listed update types, patch and minor by default.
- `container-image`: `target` input (default `''`) to build one stage of a multi-stage
  Dockerfile, like `docker build --target`.
- `container-image`: `pull_registry_username` input and `pull_registry_password` secret
  for a read-only robot account that `build` uses to pull private base images from
  `registry` (e.g. `FROM quay.vbc.ac.at/it/nginx`), which failed with `401 UNAUTHORIZED`.
  It is kept in a docker config of its own and removed at the end of the job.

### Changed

- `container-image`: the image scan no longer reports files that packages install in
  every image (`usr/share/{doc,man,info,licenses}/`, `doc/` and `docs/` below `usr/`,
  `usr/share/misc/magic.mgc`, `etc/ssl/private/ssl-cert-snakeoil.key`) and leaves out the
  rule `generic-credential-uri` like the other `generic-*` rules. Repositories can drop
  such entries from their `.betterleaks.toml`; its own allowlists still apply.
- README: the caller example also runs on `merge_group` and pushes only on `push`; the
  Dependabot example checks this repository daily, without cooldown, in one group.
- Actions updated: `actions/checkout` 7.0.1, `ansible/ansible-lint` 26.11.1,
  `astral-sh/setup-uv` 10.4.2, `sigstore/cosign-installer` 4.1.4 (#71).
- README: callers pin a release by its immutable `v*` tag (`@v2.2.0`) instead of the
  commit SHA of the tag, and Dependabot rolls out new releases. Existing SHA pins keep
  working and Dependabot keeps bumping them as SHAs; change a pin to `@vX.Y.Z` once by
  hand to switch to the tag form (#77).

### Fixed

- `container-image`: the image scan no longer fails with `mv: cannot stat` on an image that
  lists the same layer digest more than once; such a layer is scanned once.
- `container-image`: on `merge_group`, the secret scans read the allowlists from the base
  commit of the merge group, so a pull request cannot allowlist its own leak in the merge
  queue either.

## [v2.1.0] - 2026-11-30

`container-image` no longer fails callers on example credentials in their base image (#60)
and links the AAP job it launches, optionally with its output (#62). No migration:
callers only move their pin.

### Added

- `container-image`: the `deploy` job prints the AAP job ID and the link to its output
  to the log and as a notice right after the launch, and returns them as the new
  workflow outputs `aap_job_id` and `aap_job_url`. The new input `aap_job_output`
  (default `false`) prints the job's output to the log while it runs; it can expose
  internal host names and values a task does not hide with `no_log` (#62).
- `container-image`: `image_scan_base_layers` input (default `false`) to scan the layers
  of the base image too (#60).

### Fixed

- `container-image`: the image scan no longer fails callers on example credentials in
  their base image's layers, such as documentation and test suites of an application
  base image (#60). It now leaves out the leading layers of the built image that equal
  all layers (by `rootfs.diff_ids`) of an image BuildKit pulled for the build. Layers the
  build creates stay scanned, also those copied from a builder stage (`COPY --from`) or
  of a final stage `FROM` a builder stage, and so do the image config and the SBOM. When
  the base image cannot be determined, every layer is scanned as before. Not a breaking
  change: no caller has to change its workflow, and allowlists for base image paths can
  be removed.
- README: the first pull request that adds `.betterleaks.toml` fails its own scan by
  design, because pull requests read the allowlist from their base commit; a maintainer
  merges it, and later pull requests use it (#60).

## [v2.0.0] - 2026-11-30

First release since v1.1.0. It hardens `ansible-collection` (#12, #13, #19, #20, #31 to
#34, #36, #40 to #43, #47, #50, #53) and is the first release of `container-image`
(#21, #41, #46, #48, #52).

### Breaking changes and migration

Pin the release first (see above), then work through the list for each workflow
you call.

#### `ansible-collection`

- [ ] Commit a `uv.lock` that matches `pyproject.toml` (`uv lock --check` passes).
  Dependencies are installed with `uv sync --locked`, which fails instead of
  re-resolving (#13).
- [ ] Make sure a `[tool.uv] required-version` in `pyproject.toml` allows uv 0.13.9:
  the workflow installs that version whatever the caller pins (#19).
- [ ] Set `permissions:` on the calling job (see the table below): `contents: read`,
  plus `pull-requests: read` in internal and private repositories. The workflow
  requests no permissions of its own and every job reduces the token further (#13, #31).
- [ ] If you pass `op_service_account_token` or `galaxy_server_token`: Molecule secrets
  are now opt-in (#37, #44, #50). With the new defaults (`molecule_secret_scenarios:
  '[]'`, `galaxy_token_servers: published`) no scenario receives them, the `op` CLI is
  not installed and `discover` warns. List the scenarios that need them in
  `molecule_secret_scenarios`, and the servers the Galaxy token belongs to in
  `galaxy_token_servers`. To keep the old behaviour unchanged, set
  `molecule_secret_scenarios: '["*"]'` and
  `galaxy_token_servers: 'published rh_certified community staging'`.
- [ ] If you use `molecule_lock_scenarios`: grant `contents: write` (instead of
  `contents: read`) **and** `actions: read` on the calling job, and let `GITHUB_TOKEN`
  create and delete `molecule-lock/*` branches in your branch rules. The lock jobs run on
  GitHub-hosted `ubuntu-latest` runners. Use "Re-run all jobs", not "Re-run failed
  jobs", for a run with locks (#36, #39, #43).
- [ ] Secret scanning is on by default (`secret_scan: true`) (#51, #53). The new
  `secret-scan` job scans the commits new in each pull request or push and fails `check`
  on a finding.
  - Allowlist existing false positives on the base branch first: for pull requests and
    merge groups, `.betterleaks.toml`/`.gitleaks.toml` and
    `.betterleaksignore`/`.gitleaksignore` are read from the base commit, so a pull
    request cannot allowlist its own findings.
  - Inline `betterleaks:allow` and `gitleaks:allow` comments are ignored; use the
    ignore file or a config filter.
  - The collection tarball and the sanity and Molecule JUnit reports are always scanned
    before upload or publishing; a finding blocks the upload. `secret_scan: false` only
    turns off the commit scan.
  - With `test_reports` (default), the Molecule runners (`platform`) need `curl`, `tar`,
    `sha256sum` and access to `github.com` to download betterleaks.
- [ ] If you publish with `test_all_roles_on_tag: false` (and `force_all_roles: false`):
  `validate-release` now refuses the tag run, because it could publish without any
  Molecule run. Remove `test_all_roles_on_tag: false` or set
  `allow_untested_publish: true` (#38, #40).
- [ ] If you publish (`publish_to_automationhub: true`) (#20):
  - Create the environment `automationhub` (or the one named in `publish_environment`)
    in the calling repository, with required reviewers and a deployment tag rule such
    as `v*`. GitHub creates a missing environment without any protection on first use.
  - Store the token there as the environment secret `AUTOMATIONHUB_TOKEN` and keep
    passing `automationhub_token: ${{ secrets.AUTOMATIONHUB_TOKEN }}`.
  - Point `publish_runner` (default `self-hosted`) at dedicated release runners that
    can reach Automation Hub, GitHub (artifact download) and the uv Python and PyPI
    downloads (`ansible-core` 2.20.11).
  - Tag only commits on the default branch; other tags are refused.
- [ ] Check `sanity_ansible_versions`: every entry must look like `stable-2.X` and have
  a release on PyPI that installs on Python 3.12 (see Known issues) (#13).
- [ ] Expect `discover` to fail where it used to pass silently: when `molecule list`
  fails (other than `glob failed` with no `molecule.yml`), or when a `molecule/`
  directory yields no parsable scenario. Fix the scenario instead of ignoring the
  failure (#28, #31, #42).
- [ ] With `test_reports` (default), Molecule runners upload JUnit artifacts; set
  `test_reports: false` if they cannot reach GitHub's artifact storage (#34).
- [ ] Optional: drop `force_all_roles: ${{ github.ref_type == 'tag' }}`;
  `test_all_roles_on_tag` defaults to `true` (#32).
- [ ] Optional: required status checks can stay on `check`. New jobs (`changes`,
  `secret-scan`, `build`, `molecule-lock`, `molecule-locked`, `molecule-unlock`) report
  their own checks, and `check` needs all of them.

#### `container-image`

`container-image` was never part of a release. These items apply to callers that used
it from `@main` before #48.

- [ ] Create the environments `registry` (`push_environment`) and `aap`
  (`deploy_environment`) in the calling repository with required reviewers and branch
  and tag rules, and move the credentials there as environment secrets
  (`REGISTRY_PASSWORD`, `COSIGN_PRIVATE_KEY`, `COSIGN_PASSWORD` in `registry`;
  `AAP_USERNAME`, `AAP_PASSWORD` in `aap`). GitHub creates a missing environment without
  any protection on first use (#25, #48).
- [ ] Pushing moved from `build` to a new `push` job, which reports its own status check;
  update required status checks that relied on `build` pushing (#48).
- [ ] Set `tags` explicitly when (#48):
  - the branch name is not a valid image tag (e.g. contains `/`, such as `feature/x`);
  - the branch is named like a release or moving tag (`latest`, `stable`, a leading
    digit, or `v` followed by a digit);
  - `ref` is set and `push: true` (#46 added `ref`).
- [ ] Make `aap_launch` a JSON object (its `extra_vars`, if set, a JSON object or a
  string holding one). `deploy` adds the pushed image by digest as
  `extra_vars.container_image_ref`, overriding a caller value: use it in the playbook,
  let the job template accept variables on launch, or set `aap_image_var: ''` to send
  `aap_launch` unchanged (#25, #48).
- [ ] `sign: true` now signs with a cosign key: create one with
  `cosign generate-key-pair`, pass `cosign_private_key` and `cosign_password` (as
  environment secrets of `registry`) and publish `cosign.pub`. Keyless signing is not
  supported, and a missing key fails `push` (#26, #48).
- [ ] `provenance: true` needs `id-token: write` and `attestations: write` on the calling
  job; `push` fails before pushing without `id-token: write` (#26, #48).
- [ ] Secret scanning is on by default (`secret_scan: true`) and fails `build` on a
  finding in the commits of the build or in the built image (#51, #52). Allowlist
  existing false positives on the base branch first: pull requests read the config and
  ignore files from the base commit, and inline allow comments are ignored.
- [ ] Runner tools:
  - `platform`: `docker` with BuildKit and `skopeo`; with `secret_scan` (default) also
    `git`, `curl`, `tar`, `sha256sum`, `jq` and access to `github.com`; with `sbom` also
    `curl`, `tar`, `sha256sum`, `jq` and access to `github.com`.
  - `push_runner` (default: `platform`): `skopeo` with `--digestfile`,
    `--preserve-digests` and the `docker-daemon:` transport by image ID (tested with
    skopeo 1.25.2), `curl` and `jq`; with `sign` access
    to `github.com`, with `provenance` access to the GitHub API and Sigstore (#23, #48).

#### Caller permissions per feature

| Workflow | Feature | `permissions:` on the calling job |
|---|---|---|
| `ansible-collection` | default, public repository | `contents: read` |
| `ansible-collection` | default, internal or private repository | `contents: read`, `pull-requests: read` |
| `ansible-collection` | `molecule_lock_scenarios` | `contents: write` (instead of `read`), `actions: read` |
| `ansible-collection` | `publish_to_automationhub`, `secret_scan`, `test_reports`, `build_collection` | nothing extra (no `checks: write`) |
| `container-image` | default (build, push, deploy) | `contents: read` |
| `container-image` | `sign` | `contents: read` (the key comes from a secret) |
| `container-image` | `provenance` | `contents: read`, `id-token: write`, `attestations: write` |

Environments need no token permission.

### Added

- `container-image` reusable workflow (#21): builds one image with `docker build --pull`
  and labels it with the source repository and commit.
  - Three jobs (#25, #48): `build` (`contents: read`, no credentials except
    `build_secrets`) exports the image by its ID to an OCI archive artifact (kept one
    day); `push` runs in `push_environment` on `push_runner`, checks the archive's digest
    before any credential is used and pushes with `skopeo copy --preserve-digests`;
    `deploy` runs in `deploy_environment` and launches an AAP job template with the
    pushed image by digest in `extra_vars` (`aap_image_var`).
  - Outputs `digest` and `image_ref` (`<registry>/<namespace>/<image>@<digest>`) (#23).
  - `ref` input to build another branch, tag or commit of the calling repository (#46).
  - `build_secrets` secret (`ID=VALUE` per line) for `docker build --secret` (#26).
  - `sbom` input: an SPDX JSON SBOM from syft 1.57.0 (checksum-pinned), uploaded as an
    artifact (#26).
  - `sign` input: cosign v3.1.4 signs the pushed digest with the key in
    `cosign_private_key`/`cosign_password`, without Fulcio, timestamp authority or Rekor;
    with `sbom`, the SBOM is attached as a signed attestation; both are verified after
    signing (#26, #48).
  - `provenance` input: a GitHub artifact attestation (SLSA build provenance) for the
    pushed digest with `actions/attest-build-provenance`, also pushed to the registry
    next to the image, verifiable with `gh attestation verify --signer-workflow` (#26,
    #48).
  - `secret_scan` input (default `true`) and `secret_scan_rules` output: betterleaks
    scans the commits of the build before the build, and the image layers, config and
    SBOM before anything is uploaded (#51, #52).
  - `push_runner`, `push_environment`, `deploy_environment`, `aap_image_var` inputs.
- `ansible-collection`: Jenkins parity with `testAnsibleCollection` (#18):
  - `INSTANCE_ID` exported per Molecule job, unique per run attempt, role and scenario,
    so parallel jobs on one host don't collide (#31).
  - `molecule_scenarios` input to select scenarios per role, like the Jenkins
    `roleConfigs` (#32).
  - `test_all_roles_on_tag` input (default `true`): tag runs test all roles (#32).
  - `molecule_max_parallel` input to limit parallel Molecule jobs (#32).
  - Optional secrets `op_service_account_token` (also installs the 1Password CLI) and
    `galaxy_server_token`, exported only in the Molecule step of the scenarios listed in
    `molecule_secret_scenarios`, for the servers in `galaxy_token_servers` (#33, #37,
    #43, #50).
  - `molecule_base_config` and `ansible_config` inputs (#33).
  - `molecule_lock_scenarios` input: listed scenarios never run at the same time across
    runs of the repository (#33, #36, #43). `molecule-lock` takes a queueing mutex per
    scenario (a `molecule-lock/<role>/<scenario>` branch, taken in name order),
    `molecule-locked` runs the scenarios with `contents: read` after checking that the
    run still holds its locks, and `molecule-unlock` releases them with `always()`. A
    lock is removed as stale only when its holder run has completed.
  - `build_collection` input (default `true`): a `build` job ("Build collection") builds
    the tarball on every run with a fixed `ansible-core` and uploads it as an artifact;
    `check` needs it (#34).
  - `test_reports` input (default `true`): JUnit reports of the testinfra verifier and of
    `ansible-test sanity --junit`, uploaded as artifacts and summarised in the job
    summary (#34).
- `ansible-collection`: `publish_runner` (default `self-hosted`) and
  `publish_environment` (default `automationhub`) inputs (#20).
- `ansible-collection`: `allow_untested_publish` input (default `false`) (#38, #40).
- `ansible-collection`: `secret_scan` input (default `true`) and a `secret-scan` job that
  scans the commits new in the event with betterleaks 1.10.1 (checksum-pinned), on
  `ubuntu-latest` with `contents: read` and no secrets (#51, #53).
- `discover` writes the selected roles, scenarios, untested roles and skipped
  directories to its job summary (#28, #42).
- Self-tests for discovery (`tests/discover`), the scenario lock and Molecule planning
  (`tests/lock`) and the secret scans (`tests/secret_scan`).
- This repository: Dependabot for actions and fixture lockfiles (#14), CODEOWNERS (#17),
  and a betterleaks pre-commit hook (#53).

### Changed

- Dependencies are installed with `uv sync --locked` (#13), and uv is pinned to 0.13.9,
  verified against the checksum built into `setup-uv` (#19).
- Sanity runs `ansible-test sanity --docker default` directly, without
  `ansible-community/ansible-test-gh-action`, against the newest PyPI release of each
  branch, installed into a Python 3.12 environment (#13). `sanity_ansible_versions`
  entries must look like `stable-2.X`.
- Publishing is split into `build-collection`, which builds the tarball on a
  GitHub-hosted runner without secrets and refuses tags that are not on the default
  branch or do not match the tarball version, and `publish-automationhub`, which only
  downloads that artifact and uploads it from `publish_runner` in the
  `publish_environment` environment of the calling repository (#20). `ansible-galaxy`
  comes from a fixed `ansible-core` 2.20.11, not from the caller's `uv.lock`, and runs in
  a clean environment with the token passed through the environment.
- A missing `automationhub_token` is reported by the publish job, after the tests,
  instead of by `validate-release` (#20).
- Discovery is split into `changes` and `discover` (#45, #47). `changes` keeps the
  caller's token for `dorny/paths-filter` and runs no repository code; `discover` runs
  `uv sync` and `molecule list` with `contents: read` and without checkout credentials.
- Every job declares its own token permissions (`contents: read` or none). Only
  `changes`, `molecule-lock` and `molecule-unlock` use the token as the caller grants it,
  and none of them runs repository code (#13, #31, #39, #43, #47).
- Molecule runs in two matrix jobs, `molecule` (unlocked scenarios) and
  `molecule-locked` (`molecule_lock_scenarios`), both with `contents: read` (#39, #43).
- Discovery runs `molecule list` without colours and strips ANSI codes (#31). It fails
  when `molecule list` fails, except for `glob failed` when there really is no
  `molecule.yml` (then the role is skipped with a warning), and when a `molecule/`
  directory yields no parsable scenario (#28, #31, #42). Role names that are not
  `^[A-Za-z0-9_]+$` are skipped with a warning; invalid scenario names fail discovery
  (#13).
- `merge_group` runs test all roles; native scenarios whose folder is no role run
  whenever all roles are tested; a changeset of 3,000 files or more selects all roles
  (#28, #42).
- `container-image` (#41, #48): pushing builds use `--no-cache`; further tags are copied
  by digest in the registry and the push fails if a tag ends up with another digest;
  tags must be valid image tags, and release-like branch names or a set `ref` require
  explicit `tags`.
- All actions, including `actions/*`, are pinned to commit SHAs (#12, #13).

### Fixed

- Discovery no longer passes with no scenarios when `molecule list` prints coloured
  output (e.g. `PY_COLORS=1` or a colour `TERM` on self-hosted runners) (#31), or when
  `molecule list` fails for another reason than a missing `molecule.yml` (#28, #42).
- `validate-release` no longer matches an indented `version:` key elsewhere in
  `galaxy.yml` (#13).
- A tag run with `test_all_roles_on_tag: false` can no longer publish without any
  Molecule run (#38, #40).
- `container-image`: the image is exported and pushed by its image ID instead of a local
  tag that another job on a shared daemon could retag (#23, #41); a refused AAP launch, a launch
  without a job ID and a failed status poll fail the job right away with the AAP
  response (#24, #41, #46).

### Security

- Inputs reach shell steps through environment variables instead of inline
  expressions; all checkouts use `persist-credentials: false` except in `changes` (#13,
  #47).
- The Automation Hub token is only exposed to an artifact-only publish job with no
  repository token and no checkout, in a caller-side environment (#20).
- Molecule secrets reach only the Molecule step of the listed scenarios, never
  `GITHUB_ENV` or a command line (#37, #43, #50).
- `container-image`: registry, signing and AAP credentials are only available to `push`
  and `deploy`, which run in caller-side environments and run no repository code; AAP
  credentials reach curl through a config on a pipe, never its arguments (#24, #25, #41,
  #48).
- Secret scanning with betterleaks before every artifact upload and publish (commits,
  collection tarball, JUnit reports, image layers, config and SBOM), with `--redact`,
  without live validation and with allowlists read from the base commit of pull
  requests (#51, #52, #53).
- `zizmor` runs in pre-commit and pre-commit hook revisions are pinned to SHAs (#13).

### Known issues

- Sanity installs every branch into Python 3.12, so `stable-2.15` (ansible-test needs
  Python 3.9 to 3.11) and `stable-2.22` (ansible-core needs Python 3.13 or newer) fail.
  Drop them from `sanity_ansible_versions` until this is fixed.
- On `pull_request`, the calling workflow comes from the pull request itself, so a pull
  request can set `secret_scan: false` for its own run; the scan of the push after the
  merge still catches the leak.
- `container-image` uploads the image archive as a workflow artifact for one day; anyone
  with read access to the calling repository can download it in that time.
- The self-test does not cover publishing, pushing, signing, provenance or the AAP
  launch.

## [v1.1.0] - 2026-11-26

### Added

- `molecule_all_roles_paths` input: changes to shared files (default `plugins/*`,
  `requirements.yml`, `tests/requirements.yml`, `pyproject.toml`, `uv.lock`) run all
  roles; changed files under `roles/<role>/` and `extensions/molecule/<role>/` select
  that role (#11).
- `sanity_ansible_versions` and `molecule_timeout_minutes` inputs, and timeouts on all
  jobs (#11).

### Changed

- `discover` and `sanity` start right after `validate-release`, in parallel with lint,
  so Molecule no longer waits for lint and sanity; `check` aggregates all jobs (#11).
- Third-party actions are pinned to release SHAs (#11).

## [v1.0.0] - 2026-06-24

### Added

- `ansible-collection` reusable workflow: pre-commit, ansible-lint, sanity, Molecule
  scenario discovery for legacy (`roles/<role>/molecule`) and native
  (`extensions/molecule`) layouts, and a `check` job for branch protection (#2, #7).
- `platform`, `collection-path`, `force_all_roles` (#3) and `molecule_env_file` (#8)
  inputs.
- Publishing to a private Automation Hub on tag runs, with tag and `galaxy.yml` version
  validation (#10).

[Unreleased]: https://github.com/vbc-it/github-action-workflows/compare/v2.2.0...HEAD
[v2.2.0]: https://github.com/vbc-it/github-action-workflows/compare/v2.1.0...v2.2.0
[v2.1.0]: https://github.com/vbc-it/github-action-workflows/compare/v2.0.0...v2.1.0
[v2.0.0]: https://github.com/vbc-it/github-action-workflows/compare/v1.1.0...v2.0.0
[v1.1.0]: https://github.com/vbc-it/github-action-workflows/compare/v1.0.0...v1.1.0
[v1.0.0]: https://github.com/vbc-it/github-action-workflows/releases/tag/v1.0.0
