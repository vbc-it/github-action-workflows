# github-action-workflows

Reusable GitHub Actions workflows for Ansible collection CI and container image builds.

## Supported reusable workflows

### `.github/workflows/ansible-collection.yml`

Runs:

- `pre-commit` and `ansible-lint`
- Ansible `sanity` tests (default: stable `2.16`, `2.17`, `2.18`; set `sanity_ansible_versions`), run with `ansible-test sanity --docker default` against the newest PyPI release of each `ansible-core` branch
- Molecule tests for discovered role/scenario combinations
- `build`: `ansible-galaxy collection build` on every run (`build_collection`), uploaded as the artifact `collection-<namespace>-<name>-<version>`
- `secret-scan`: a betterleaks scan of the commits new in the pull request or push (`secret_scan`); the collection tarball and the test reports are scanned before they are uploaded or published (see "Secret scanning")

`pre-commit`, `secret-scan`, `ansible-lint`, `sanity` and `changes` start in parallel once `validate-release` passes; `discover` follows `changes`, so Molecule doesn't wait for lint and sanity. `changes` finds the changeset and selects the roles; `discover` runs `molecule list` for them and plans the Molecule jobs. The `check` job aggregates all of them and gates publishing.

Molecule runs the scenarios of the roles touched by the changeset:

- Files under `roles/<role>/` or `extensions/molecule/<role>/` select that role.
- Other files under `extensions/molecule/` (shared `config.yml`, inventory, `default` scenario), the `molecule_env_file`, and files matching `molecule_all_roles_paths` select all roles.
- A changeset of 3,000 files or more selects all roles: the GitHub API lists at most 3,000 files of a pull request, so the list may be incomplete.
- `schedule`, `workflow_dispatch`, `merge_group` and tag runs, and `force_all_roles: true`, test all roles. Tag runs test everything so a release is never published on an empty changeset; set `test_all_roles_on_tag: false` to test only the changeset on tags. Merge queue runs have no usable changeset (the base is the queue head itself).
- Native scenarios whose first path element is not a role under `roles/` (e.g. `extensions/molecule/integration/`) run whenever all roles are tested; a change to their files selects all roles.
- Role directory names must be plain names (`^[A-Za-z0-9_]+$`); other role directories are skipped with a warning. Scenario names must match `^[A-Za-z0-9_][A-Za-z0-9_.-]*`, optionally as `<role>/<scenario>`; discovery fails on anything else.
- Discovery runs `molecule list` with colours off (`NO_COLOR=1`, `PY_COLORS=0`, `FORCE_COLOR`, `CLICOLOR_FORCE` and `ANSIBLE_FORCE_COLOR` unset) and strips ANSI codes before parsing. It fails when a selected role has a `molecule/` directory (or `extensions/molecule/` exists) and `molecule list` succeeds but no scenario can be parsed, instead of passing with no tests run. When `molecule list` fails, discovery fails too, except for Molecule's `glob failed` error when there really is no `molecule.yml` (`roles/<role>/molecule/*/molecule.yml`, or anywhere under `extensions/molecule/`): that role or the native scenarios are skipped with a warning. A run that selects no role still skips Molecule. Selected roles without any scenario and skipped directories are listed in a notice and in the job summary of `discover`.
- `changes` checks out with credentials, because `dorny/paths-filter` runs `git fetch` on push events, and runs no code of the calling repository: it only reads file names and lists `roles/`. `discover`, which runs `uv sync` and `molecule list` on the branch under test, gets `contents: read` only and checks out without credentials.
- Each Molecule job exports `INSTANCE_ID`, the first 16 hex characters of the SHA-1 of `<run_id>-<run_attempt>-<role>-<scenario>`. Use it in `molecule.yml` (e.g. `name: instance-${INSTANCE_ID:-local}`) or for external names so parallel jobs on one host don't collide. It is set before `molecule_env_file` is sourced, so that file can override it.

Requirements for calling repositories:

- Grant the minimum token permissions listed below.
- The collection must have a committed `uv.lock` that matches `pyproject.toml`: dependencies are installed with `uv sync --locked`, which fails instead of re-resolving.
- uv is pinned to `0.13.9` (the newest release whose checksum is built into the pinned `setup-uv`), which takes precedence over a `[tool.uv] required-version` in the caller's `pyproject.toml`.

Minimum caller permissions:

| Caller repository | `permissions:` on the calling job |
|---|---|
| public | `contents: read` |
| internal or private | `contents: read` and `pull-requests: read` |
| any, with `molecule_lock_scenarios` | also `contents: write` instead of `contents: read`, and `actions: read` |

- `pull-requests: read` is needed because `changes` reads the changed files of a pull request through the GitHub API (`dorny/paths-filter`). Without it, `changes` fails on `pull_request` events with "Resource not accessible by integration".
- The reusable workflow requests no permissions of its own: a called workflow can never get more than its caller grants, and a job that asked for more would stop the whole run from starting. GitHub checks this when the run starts, before any `if:`, so it also applies to jobs that would be skipped. Every job except `changes`, `molecule-lock` and `molecule-unlock` reduces the token further to what it needs (`contents: read` or nothing); in particular `discover` and both Molecule jobs, which run the code under test, always get `contents: read` only. `changes` uses the token as the caller grants it (see `pull-requests: read` above) and runs no code from the repository. `molecule-lock` and `molecule-unlock` also use it as granted, so that only callers that use `molecule_lock_scenarios` need to grant `contents: write` and `actions: read`; they run on a GitHub-hosted runner, check out nothing and run no code from the repository.
- Grant `contents: write` only on the calling job that sets `molecule_lock_scenarios`. Only `changes`, `molecule-lock` and `molecule-unlock` hold it, and none of them runs code from the repository.
- If the caller sets no `permissions:`, the repository or organisation default for `GITHUB_TOKEN` applies. Declare them explicitly so the run does not depend on that setting.

Inputs:

- `platform` (string, default: `ubuntu-latest`): runner for Molecule jobs (`self-hosted` is supported for your self-hosted runners)
- `collection-path` (string, default: `.`): path to collection root
- `force_all_roles` (boolean, default: `false`): test all roles instead of changed roles only
- `molecule_env_file` (string, default: `''`): optional environment file sourced before Molecule runs
- `publish_to_automationhub` (boolean, default: `false`): when `true`, build and publish collection artifact on tag runs
- `automationhub_url` (string, default: `https://tower.vbc.ac.at/api/galaxy/`): private Automation Hub API endpoint passed to `ansible-galaxy collection publish --server`
- `publish_runner` (string, default: `self-hosted`): runner label for the publish job; Automation Hub is only reachable from internal runners, so use a label that only dedicated release runners carry
- `publish_environment` (string, default: `automationhub`): GitHub environment of the publish job in the calling repository
- `sanity_ansible_versions` (string, default: `'["stable-2.16", "stable-2.17", "stable-2.18"]'`): JSON list of ansible-core branches for the sanity matrix; match it to `requires_ansible` in `meta/runtime.yml`
- `molecule_all_roles_paths` (string, default: `plugins/*`, `requirements.yml`, `tests/requirements.yml`, `pyproject.toml`, `uv.lock`): newline-separated shell patterns, relative to `collection-path`, whose changes run the scenarios of all roles (`*` also matches `/`)
- `molecule_timeout_minutes` (number, default: `120`): timeout for each Molecule scenario job
- `molecule_scenarios` (string, default: `''`): JSON object that selects scenarios per role, like the `roleConfigs` of the Jenkins pipeline, e.g. `'{"ssh": ["default", "hostbased"], "certificate": []}'`. A listed role runs only the listed scenarios and `[]` excludes the role. Unlike Jenkins, a role that is not listed still runs all its scenarios. Discovery fails when the JSON is invalid, a key is not a role under `roles/`, or a listed scenario of a selected role was not discovered. For native layouts a scenario can be given as Molecule names it (`role2/scenario1`) or without the role prefix (`scenario1`). Empty (the default) runs every discovered scenario
- `molecule_max_parallel` (number, default: `0`): maximum number of Molecule scenario jobs that run at the same time (the matrix `max-parallel`); `0` means no limit. Scenarios in `molecule_lock_scenarios` run in a second matrix job (`molecule-locked`) with its own limit, so up to twice this many can run at once
- `molecule_lock_scenarios` (string, default: `'[]'`): JSON list of scenarios that must never run at the same time, across all runs of the repository, e.g. `'["certificate/create"]'`. Use `<role>/<scenario>` for legacy layouts and the Molecule scenario name (as printed by `discover`) for native layouts. Listed scenarios run in the `molecule-locked` matrix job instead of `molecule`, between two jobs that hold the write token and run no repository code:
  - `molecule-lock` takes a mutex for each listed scenario of the run: it creates the branch `molecule-lock/<role>/<scenario>` (`/` in native names becomes `__`) through the GitHub API, which fails while another run holds it. It takes the locks one by one in name order, so two runs never wait for each other's locks. Waiting runs poll every 15 to 30 seconds and are never cancelled; the order among several waiters is not guaranteed. Waiting counts towards `molecule_timeout_minutes` (the timeout of `molecule-lock`).
  - `molecule-locked` runs the listed scenarios with `contents: read`. Its first step checks that the run still holds the lock and fails otherwise: use "Re-run all jobs" for a run with locks, since "Re-run failed jobs" does not take the locks again.
  - `molecule-unlock` deletes the branches after `molecule-locked`, also when it fails or the run is cancelled. All locks of a run are held from `molecule-lock` until `molecule-unlock`, including while `molecule-locked` waits for a runner.
  - A lock whose holder run has completed without releasing it is removed by the next waiter (it reads the run's status, hence `actions: read`); a lock of a run that is still in progress is never removed. Delete the branch by hand to free a lock sooner. Branches not created by this workflow are never removed.
  - Needs `contents: write` and `actions: read` (see above), GitHub-hosted `ubuntu-latest` runners for the two lock jobs (they use runner minutes while waiting), and branch rules that let `GITHUB_TOKEN` create and delete `molecule-lock/*` branches. Branches created with `GITHUB_TOKEN` do not trigger workflows. Other scenarios, including other scenarios of the same role, take no lock and do not wait. Prefer deriving shared external names from `INSTANCE_ID` where possible
- `molecule_secret_scenarios` (string, default: `'[]'`): JSON list of scenarios (same names as `molecule_lock_scenarios`) whose Molecule step receives `op_service_account_token` and `galaxy_server_token`; `"*"` means every scenario. The jobs of other scenarios get neither secret (the op CLI is not installed either). With the default no scenario receives them, and `discover` warns when either secret is passed; list only the scenarios that need the secrets (see "Secrets in Molecule jobs")
- `galaxy_token_servers` (string, default: `published`): space-separated Galaxy server names (as in `[galaxy] server_list`) whose `ANSIBLE_GALAXY_SERVER_<NAME>_TOKEN` is set to `galaxy_server_token`. List only servers that point to the server the token belongs to
- `molecule_base_config` (string, default: `''`): repository-relative path of a Molecule base config, passed as `molecule --base-config` to `molecule dependency` and `molecule test`. It replaces Molecule's default base config (`.config/molecule/config.yml`, or `extensions/molecule/config.yml` in native layouts), so include that content if you need it
- `ansible_config` (string, default: `''`): repository-relative path of an `ansible.cfg`, exported as `ANSIBLE_CONFIG` before `molecule_env_file` is sourced. It applies to `molecule dependency` (`ansible-galaxy`, e.g. private Galaxy or Automation Hub servers) and to commands outside Molecule's provisioner; the playbooks Molecule runs use the `ansible.cfg` Molecule generates, so use `provisioner.config_options` in `molecule.yml` or the base config for those
- `build_collection` (boolean, default: `true`): build the collection tarball on every run with a fixed `ansible-core` release (no code from the repository runs) and upload it as an artifact; `check` needs this job, so a broken `galaxy.yml` or `build_ignore` fails CI. Set `false` to skip it
- `test_reports` (boolean, default: `true`): each Molecule job sets `PYTEST_ADDOPTS=--junit-xml=...` (appended after `molecule_env_file`, so the testinfra verifier writes a report; other verifiers ignore it), uploads the report as `junit-molecule-<role>-<scenario>-...` even when the job fails, and adds a short table to the job summary. Each sanity job uploads `tests/output/junit/` from `ansible-test sanity --junit` as `junit-sanity-<namespace>-<name>-<branch>-...`. Nothing is published as a check run, so no `checks: write` is needed. If a scenario's verifier sets its own `--junit-xml`, the flag that pytest reads last wins
- `test_all_roles_on_tag` (boolean, default: `true`): tag runs test all roles, like `force_all_roles`. With `false`, tag runs select roles from the changeset like branch pushes, so a release can be published with no Molecule scenario run. Because of that, a tag run with `publish_to_automationhub: true` and `test_all_roles_on_tag: false` (and `force_all_roles: false`, not `workflow_dispatch`) fails in `validate-release` unless `allow_untested_publish` is `true`
- `allow_untested_publish` (boolean, default: `false`): accept publishing on tag runs that do not test all roles (see `test_all_roles_on_tag`). `validate-release` then emits a warning and a job summary note instead of failing
- `secret_scan` (boolean, default: `true`): run the `secret-scan` job, which scans the commits new in the event for secrets (see "Secret scanning"). With `false` the job is skipped and `check` still passes. The scans of the collection tarball and the test reports always run

Secrets:

- `automationhub_token` (optional): required only when `publish_to_automationhub=true` on a tag run
- `op_service_account_token` (optional): 1Password service account token, exported as `OP_SERVICE_ACCOUNT_TOKEN` in the Molecule step of the `molecule_secret_scenarios` only, and only when set (for the `community.general.onepassword` lookups). When it is set, the Molecule job installs the 1Password CLI `op` 2.35.0 with `1password/install-cli-action`, which downloads it into the runner's tool cache (no root needed), checks its GPG signature and puts it on `PATH`; the runner needs `gpg` and `unzip`
- `galaxy_server_token` (optional): exported as `ANSIBLE_GALAXY_SERVER_<NAME>_TOKEN` for each name in `galaxy_token_servers` (by default `PUBLISHED` only) in the Molecule step of the `molecule_secret_scenarios` only, and only when set. The server list and URLs come from `ansible_config` or `molecule_env_file`
- Secrets are exported before `molecule_env_file` is sourced, so that file can override them. Pass them explicitly (or with `secrets: inherit`). GitHub does not pass secrets to `pull_request` runs from forks; do not work around that, since a fork's code would then receive them. Only pass them to runners you trust with them

Secrets in Molecule jobs:

- Molecule runs code from the branch under test: playbooks, `molecule.yml`, `molecule_env_file`, `ansible.cfg` and the build backends `uv sync` runs. Anyone who can push a branch to the calling repository can read every secret the Molecule step receives, and on persistent self-hosted runners code can outlive the job. Treat the secrets as readable by all of them.
- Use a 1Password service account with read access to a dedicated test-only vault, never one that can read production vaults.
- Use a read-only Galaxy or Automation Hub token for `galaxy_server_token`, never the token used for `automationhub_token` or any other token that can publish collections.
- The token is sent to every server named in `galaxy_token_servers` whose URL the Ansible config sets. If your config maps one of those names to a public server (e.g. `community` to `https://galaxy.ansible.com/`), the token goes there: set `galaxy_token_servers` to the internal servers only.
- Set `molecule_secret_scenarios` to the scenarios that need the secrets, and pass the secrets only on the events that need them (e.g. `${{ github.event_name != 'pull_request' && secrets.OP_SERVICE_ACCOUNT_TOKEN || '' }}`).
- Secrets are only in the environment of the Molecule step, never in `GITHUB_ENV` or on a command line.

Migrating to the new secret defaults (breaking change in v2.0.0):

- Earlier versions gave every scenario both secrets (`molecule_secret_scenarios: '["*"]'`) and set the Galaxy token for `published rh_certified community staging`. Now no scenario receives them unless it is listed, and the token is set for `published` only. A caller that passes the secrets without setting the inputs sees a warning from `discover`, and its scenarios run without the secrets (onepassword lookups and private Galaxy downloads then fail).
- List the scenarios that need the secrets in `molecule_secret_scenarios`, and the servers the token belongs to in `galaxy_token_servers`.
- To keep the old behaviour unchanged, set `molecule_secret_scenarios: '["*"]'` and `galaxy_token_servers: 'published rh_certified community staging'`.

Secret scanning:

- [betterleaks](https://github.com/betterleaks/betterleaks) 1.10.1 is downloaded from its GitHub release and checked against SHA-256 checksums pinned in the workflow (Linux x64 and arm64). Every scan uses `--redact`, so the log, the annotations and the job summary never contain the secret; findings are not validated against live APIs.
- `secret-scan` runs on `ubuntu-latest` with `contents: read`, without secrets and without running code from the repository. It checks out the full history and scans the commits new in the event:
  - `pull_request`: `base..head` of the pull request; `merge_group`: `base_sha..head_sha`.
  - `push`: `before..after`. For a new branch or tag (`before` is all zeros), or a force push whose old commit is gone, the commits of `after` that are on no other branch; a new tag on a commit of a branch scans nothing.
  - Other events (`workflow_dispatch`, `schedule`): the files of the checked-out commit.
- A secret that was committed and removed again in the same range is found: rotate it, then remove it from the history if needed.
- Before anything leaves the run, the content is scanned and a finding fails the job, so the upload or publish does not happen:
  - `build` and `build-collection` unpack the collection tarball and scan it before the artifact upload (and so before `publish-automationhub`).
  - The Molecule jobs scan their JUnit report before uploading it: it can hold values a scenario fetched at runtime (`op read`, Galaxy tokens), which GitHub does not mask. betterleaks is installed after the Molecule step, so the code under test cannot replace it. These jobs run on `platform`, so with `test_reports` that runner needs `curl`, `tar`, `sha256sum` and access to `github.com`.
  - The sanity jobs scan their JUnit reports before uploading them.
- Each finding is listed as an error annotation and in the job summary with rule, file, line, commit (for commit scans) and fingerprint.
- These scans catch secrets leaked by mistake; code under test that wants to leak a secret can always do so in other ways (see "Secrets in Molecule jobs").

Configuration in the calling repository, at the repository root. Commit scans of `pull_request` and `merge_group` events read it from the base commit, so a pull request cannot allowlist its own leak: changes to these files take effect after the merge, and the first pull request that adds one fails its own scan by design and is merged by a maintainer. All other scans read it from the checked-out commit:

- `.betterleaks.toml`, or `.gitleaks.toml` when there is none, replaces the built-in rules. Start it with `[extend]` and `useDefault = true` to keep them, and add filters for false positives (see the [betterleaks config docs](https://github.com/betterleaks/betterleaks/blob/v1.10.1/docs/config.md)). The workflow passes the file with `--config`; `BETTERLEAKS_CONFIG` and similar variables from the environment are ignored.
- `.betterleaksignore`, or `.gitleaksignore`: one fingerprint per line to ignore a single finding. Copy it from the job summary; commit scans give `<commit>:<file>:<rule>:<line>`, the tarball and report scans `<file>:<rule>:<line>` relative to the unpacked collection or the report directory.
- Inline `betterleaks:allow` and `gitleaks:allow` comments are not honoured in any scan (`--ignore-gitleaks-allow`): a pull request could hide its own leak with one. Use the ignore file or a config filter instead.
- These files can hide findings, so treat changes to them like code changes (e.g. with `CODEOWNERS`). `secret-scan` warns when the scanned commits change one of them.

Publishing:

- On tag runs with `publish_to_automationhub: true`, after `check` passes, `build-collection` builds the tarball on a fresh GitHub-hosted runner without any secrets, using a fixed `ansible-core` release; no code from the repository runs. It refuses tags that do not point to a commit on the default branch or whose version differs from the built tarball.
- `publish-automationhub` runs on `publish_runner` in the `publish_environment` environment. It does not check out or install the repository: it downloads the tarball by artifact ID and uploads it with the same fixed `ansible-galaxy`, in a clean environment (temporary `HOME`, minimal `PATH`, empty Ansible config, freshly downloaded Python). The token is passed through `ansible-galaxy`'s server configuration in the environment, never on the command line.
- The environment is the real release gate. In the calling repository, give it required reviewers and a deployment tag rule (e.g. `v*`), and store the token there as an environment secret named `AUTOMATIONHUB_TOKEN`: inside the publish job it takes precedence over a repository or organisation secret passed by the caller, and other branches cannot read it.
- Point `publish_runner` at dedicated, ideally ephemeral, release runners: a runner that also executes test jobs can be tampered with by code from any branch.

Tag validation:

- When `publish_to_automationhub=true` and the workflow runs on a tag, CI validates that the tag version matches `galaxy.yml` `version` (supports tag names like `1.2.3` and `v1.2.3`).
- If the versions do not match, the workflow fails before test jobs continue.
- It also fails when Molecule would not test all roles (`test_all_roles_on_tag: false` without `force_all_roles`), unless `allow_untested_publish: true`.

Caching:

- `setup-uv` caches uv downloads in the GitHub Actions cache on GitHub-hosted runners. On self-hosted runners uv's cache in `~/.cache/uv` and Galaxy content in `~/.ansible` stay on the runner between jobs, so no GitHub Actions cache is used there.

### `.github/workflows/container-image.yml`

Builds one container image from a Dockerfile with `docker build --pull`, pushes it with `skopeo` and can launch an AAP job template afterwards. Three jobs keep the code of the calling repository away from the credentials:

- `build` runs on `platform` with `contents: read` and no secrets except `build_secrets` and the read-only `pull_registry_password`. With `secret_scan` (default) it scans the source for leaked secrets before the build and the built image before anything is uploaded (see below). It builds the image and, when `push: true`, exports it by the image ID that `docker build --iidfile` wrote (not by its local tag, which another job on the same daemon could retag) to an OCI archive and uploads it as a workflow artifact (`container-image-<run>-<attempt>-<hash>`, kept for one day). The manifest digest is fixed at this point and passed on as a job output.
- `push` runs on `push_runner` in the `push_environment` environment, only when `push: true`. It checks out nothing and runs no code from the repository: it downloads the archive by artifact ID, checks that its manifest digest is the one `build` reported, logs in and copies it with `skopeo copy --preserve-digests`. The first tag is pushed from the archive and every further tag is copied from that manifest digest in the registry; the job fails if a tag ends up with another digest. The digest is written to the job summary and returned as the `digest` and `image_ref` outputs. With `sign` and `provenance` it then signs and attests that digest (see below).
- `deploy` runs on `push_runner` in the `deploy_environment` environment, only after a push and only when `aap_job_template` is set. It launches the template with `aap_launch` as request body, with the pushed image by digest added to `extra_vars` (see `aap_image_var`), and fails unless the AAP job ends as `successful`. Right after the launch it prints the job ID and the link to its output to the log and as a notice, and returns them as the `aap_job_id` and `aap_job_url` outputs; with `aap_job_output: true` it also prints the job's output to the log while the job runs. curl reads the AAP credentials as a config from a pipe, so they never appear in process arguments on the runner host.

Other behaviour:

- The image is labelled with `org.opencontainers.image.source` (the calling repository) and `org.opencontainers.image.revision` (the commit).
- `push: false` (the default) only builds; `push` and `deploy` are skipped. The caller decides when to push, for example `push: ${{ github.event_name == 'push' }}`. Do not write `github.event_name != 'pull_request'`: a merge queue run (`merge_group`) would then push and attest an image of a commit that is not on the branch yet.
- The pushed reference is `<registry>/<namespace>/<image>:<tag>` for every tag in `tags`. Without `tags`, the branch or tag name of the run is the tag. A branch whose name looks like a release or moving tag (`latest`, `stable`, or starting with a digit or `v` and a digit, e.g. `v2.0.0`) is refused: set `tags` explicitly to push such a branch. Every tag must be a valid image tag (`[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}`), so a branch like `feature/x` needs explicit `tags`.
- A build that pushes uses `--no-cache`, so it cannot reuse layers that another job on a shared docker daemon put in the build cache. `push: false` builds keep the cache.
- A repository with several images calls the workflow once per image, for example from a matrix.

Build secrets and base images:

- Build arguments (`build_args`) are stored in the image history and metadata; anyone who can pull the image can read them. Never pass credentials as build arguments.
- Pass credentials the build needs (e.g. a package index token) in the `build_secrets` secret, one `ID=VALUE` per line (single-line values; the ID may contain letters, digits, `_`, `.` and `-`). Each value is written to a file readable only by the runner user under `$RUNNER_TEMP`, passed as `docker build --secret id=<ID>,src=<file>` (BuildKit) and removed after the build; it is masked in the log. In the Dockerfile, mount it only into the step that needs it, e.g. `RUN --mount=type=secret,id=pip_token,required=true PIP_INDEX_URL="https://__token__:$(cat /run/secrets/pip_token)@pypi.example/simple" pip install ...`. The secret is not stored in a layer or in the history, unless the step itself writes it into the image. The code of the calling repository's Dockerfile can read these secrets, so pass only what the build needs.
- Pin base images by digest, e.g. `FROM python:3.13-slim@sha256:...`, so a moved tag cannot change the image you build. Dependabot updates both the tag and the digest with the `docker` ecosystem in `.github/dependabot.yml`:

  ```yaml
  version: 2
  updates:
      - package-ecosystem: docker
        directory: /   # the directory of the Dockerfile
        schedule:
            interval: weekly
  ```

  Base images from a private registry need a `registries` entry with credentials in the same file.
- A base image from a private repository of `registry` (e.g. `FROM quay.vbc.ac.at/it/nginx@sha256:...`) needs `pull_registry_username` and the `pull_registry_password` secret: a robot account with **read** access only, never the push account. `build` logs in with it into a docker config of its own under `$RUNNER_TEMP` (the runner's `~/.docker` stays untouched), uses it for `docker build --pull` and for reading the base image's layers in the image scan, and removes it at the end of the job. It is the only registry credential of `build`; the Dockerfile cannot read it, but a build that runs the calling repository's code on the same daemon could pull what this account can read, so grant it only the base image repositories.

Secret scan (`secret_scan`, on by default):

- `build` scans for leaked secrets with [betterleaks](https://github.com/betterleaks/betterleaks) (`1.10.1`, downloaded from its GitHub release and checked against pinned SHA-256 checksums from the release's `checksums.txt`, whose Sigstore signature by the betterleaks release workflow was verified when they were pinned). A finding fails `build`, so nothing is uploaded, pushed, signed or deployed. Every scan uses `--redact` and no live validation of found tokens; the job summary lists the rule, file, line and commit of each finding, never the value.
- Source: before the build, so before any build secret is written (build secret files live under `$RUNNER_TEMP`, outside the checkout). It scans the commits that the build adds: on `pull_request` the commits of the pull request (the second parent of the merge commit, excluding the base branch), on a branch `push` the pushed commits. On `merge_group`, it scans the files of the merge group's commit and fetches the full history, so that the allowlists can come from the base commit of the group. For this, `build` fetches only those commits plus one (`fetch-depth`) instead of the default single commit; on `pull_request` this includes the base commit, the first parent of the merge commit. Other builds (tags, `workflow_dispatch`, `schedule`, `pull_request_target`, or any run with `ref`) scan the files of the checked-out commit instead. The full history is not scanned: it is slow and would fail every build for a secret that was already removed and rotated. Merge commits are not scanned on their own (the commits they merge are).
- Image: after the build, the image is exported as an OCI archive (also with `push: false`, so pull requests scan the same bytes a push would upload). The layers the build adds are scanned as tarballs, without unpacking them on the runner, so files that a later layer deletes are still found (they are still in the pushed image). The layers of the base image are left out, so that example credentials in third-party base images (documentation, test suites) do not fail the build: `build` records the images BuildKit pulled in its provenance (`docker build --metadata-file`), reads their layer digests (`rootfs.diff_ids`) with `skopeo inspect`, and skips the longest run of leading layers of the built image that equals all layers of one of them. A layer the build creates (`RUN`, `COPY`, also `COPY --from` a builder stage or a final stage `FROM` a builder stage) is therefore only skipped when it is byte-identical to a layer of a pulled image. The job summary names the base image and the number of layers left out, and report paths keep the layer's position in the image (`layer-3.tar.gz!...`). With `image_scan_base_layers: true` every layer is scanned. When the base image cannot be determined (a docker CLI without buildx, no provenance, or skopeo cannot read the image from its registry), every layer is scanned and the job shows a notice or warning. The image config (environment variables, labels, build history) and, with `sbom: true`, the SBOM are scanned too. The rules `generic-api-key`, `generic-password`, `generic-username` and `generic-credential-uri` are left out of the image scan: they report example and test passwords and `user:password@host` URLs in almost every base image and installed package (e.g. `etc/debconf.conf`, `etc/ssl/openssl.cnf`, documentation, test suites, vendored libraries). All rules for specific token formats remain. The image scan also allowlists files that packages install in every image, in addition to the repository's allowlists: `usr/share/{doc,man,info,licenses}/`, any `doc/` or `docs/` directory below `usr/` (e.g. of R, Lua or Python packages), the `file` magic database `usr/share/misc/magic.mgc` and the `etc/ssl/private/ssl-cert-snakeoil.key` that the `ssl-cert` package generates at install. Anything else in the image, e.g. a key in `etc/`, `opt/` or a cache in `root/`, is still reported.
- False positives: add a `.betterleaks.toml` (or `.gitleaks.toml`) to the root of the calling repository; both scans use it. On `pull_request` and `merge_group`, the scans read `.betterleaks.toml`, `.gitleaks.toml` and `.betterleaksignore` (or `.gitleaksignore`) from the base commit of the pull request or merge group, not from the pull request itself, so a pull request cannot allowlist its own leak: an allowlist change takes effect for pull requests once it is merged. Other runs (pushes, tags, `workflow_dispatch`, `ref`) read them from the commit they build. The first pull request that adds `.betterleaks.toml` therefore does not get its allowlist: open it on its own, before the pull request that adds or changes the image workflow, have it reviewed and merged, and update the workflow pull request afterwards (its scan then reads the allowlist from the new base). Start it with `useDefault`, or it replaces all built-in rules, and add `[[allowlists]]`, which are added to the built-in ones (a top-level `filter` or `prefilter` would replace the built-in one instead):

  ```toml
  [extend]
  useDefault = true

  [[allowlists]]
  description = "Test fixtures with fake keys"
  # In the image, paths are relative to the image root, without a leading slash.
  paths = ['''(?:^|/)tests/fixtures/''', '''(?:^|/)usr/share/doc/example-app/''']
  ```

  For a single finding in the source, add its fingerprint (`<commit>:<file>:<rule>:<line>`, or `<file>:<rule>:<line>` for file scans, from a local `betterleaks git --redact` or `betterleaks dir --redact` run) to `.betterleaksignore`. Inline `betterleaks:allow` and `gitleaks:allow` comments are ignored, since they would let any change allowlist itself. `.betterleaksignore` applies to the source scan only; image paths contain the layer number, so use `[[allowlists]]` for the image. In addition, a `CODEOWNERS` entry for these files makes sure that allowlist changes get reviewed by the right people.
- `secret_scan: false` turns both scans off (and the image export, unless `push` or `sbom` need it).

Provenance, SBOM and signing (all off by default):

- `provenance: true` is the recommended way to prove that an image was built by this shared workflow. After the push, the `push` job creates a GitHub artifact attestation with SLSA build provenance for `<registry>/<namespace>/<image>@<digest>` with `actions/attest-build-provenance`. It is signed with a short-lived certificate issued for the OIDC token of the run, so the certificate names this reusable workflow (with its ref) as the signer, and the calling repository, its ref and commit as the source; no key has to be managed (a reusable workflow cannot read secrets of its own repository, so a central signing key is not possible). The attestation is stored by GitHub and pushed to the registry next to the image (as an OCI referrer, or in a `sha256-<digest>` tag where the registry has no referrers API), with the registry credentials of the push job.
  - Private and internal repositories: the attestation is signed by GitHub's own Sigstore instance and is not written to any public transparency log. This needs GitHub Enterprise Cloud.
  - Public repositories: it is signed with the public Sigstore and logged in the public Rekor log, with the image name and digest, the calling repository, the workflow, the ref and the commit.
  - The caller must grant `id-token: write` and `attestations: write` (see the permissions table below) and set `provenance: true`.
  - Builds run on self-hosted runners, so the attestation proves which workflow, repository and commit produced the digest, not that the build host was clean; protect the runners accordingly.
  - With `ref`, the certificate still names the ref and commit of the run, not the one that was built.
- Verify an image with `gh attestation verify`. `--signer-workflow` requires that this shared workflow signed it, so a workflow in the calling repository cannot forge it; `--owner` requires a repository of the organization:

  ```sh
  gh attestation verify oci://<registry>/<namespace>/<image>@<digest> \
      --owner vbc-it \
      --signer-workflow vbc-it/github-action-workflows/.github/workflows/container-image.yml
  ```

  Add `--repo vbc-it/image-netbox` to require a specific calling repository, `--signer-digest <commit SHA of the release tag>` to require a release of the shared workflow, and `--source-ref refs/heads/main` to accept only images built from `main`. Callers pin this workflow by commit SHA, so the signer ref in the certificate is that SHA, not `refs/tags/v2.0.0`: match the release with `--signer-digest`, not with a ref suffix on `--signer-workflow`. `--source-ref` compares exactly; to accept `main` or any `v*` tag, check the ref in the JSON output:

  ```sh
  gh attestation verify oci://quay.vbc.ac.at/it/netbox@sha256:... \
      --owner vbc-it \
      --signer-workflow vbc-it/github-action-workflows/.github/workflows/container-image.yml \
      --format json \
      --jq '.[].verificationResult.signature.certificate.sourceRepositoryRef' |
      grep -Eqx 'refs/heads/main|refs/tags/v.*' && echo verified
  ```

  `gh` fetches the attestation from the GitHub API (it needs a token with read access to the repository); add `--bundle-from-oci` to read it from the registry instead. `gh` reads registry credentials from `docker login`. Do not use `--deny-self-hosted-runners`: the push job runs on a self-hosted runner.
- In a cluster, an admission controller can enforce the same policy: the [Sigstore policy-controller](https://docs.sigstore.dev/policy-controller/overview/) with GitHub's trust root, as installed by GitHub's [`trust-policies` Helm chart](https://github.com/github/artifact-attestations-helm-charts), and a `ClusterImagePolicy` that requires a provenance attestation (`https://slsa.dev/provenance/v1`) from the issuer `https://token.actions.githubusercontent.com` with a subject matching `^https://github.com/vbc-it/github-action-workflows/.github/workflows/container-image.yml@.*` (the ref after `@` is the commit SHA the caller pins). Attestations of private and internal repositories only verify with GitHub's trust root, not with the public Sigstore one.
- `sbom: true`: `build` scans the exported image with [syft](https://github.com/anchore/syft) (`1.57.0`, downloaded from its GitHub release and checked against a pinned SHA-256) and uploads an SPDX JSON SBOM as the artifact `sbom-<run>-<attempt>-<hash>`. This also works with `push: false`.
- `sign: true` (optional, in addition to `provenance`): after the push, the `push` job signs the digest with [cosign](https://github.com/sigstore/cosign) (`v3.1.4`, installed with the pinned `sigstore/cosign-installer`, which checks the binary's checksum) and the private key in the `cosign_private_key` secret, decrypted with `cosign_password`. Use it when verifiers need a key of the calling team, e.g. an admission controller without access to GitHub's trust root. cosign reads the key from an environment variable of the signing step (`--key env://COSIGN_PRIVATE_KEY`), so it is neither written to disk nor passed as an argument. The signature is stored in the registry next to the image (as an OCI referrer, or a `sha256-<digest>` tag where the registry has no referrers API) and nowhere else: cosign gets a signing config without any Sigstore service (`--signing-config`), so it uses no Fulcio certificate, no timestamp authority and writes no entry to the public Rekor transparency log, and it fails instead of falling back to keyless signing. The job then verifies the stored signature with the matching public key and writes that key to the job summary. With `sbom: true` as well, the SBOM is attached as an `spdxjson` attestation signed with the same key, also without a log entry. `push` fails before pushing when `sign` is set and the key secret is empty.
- `push_runner` must reach `github.com` to download cosign for `sign`, and the GitHub API and Sigstore (GitHub's for private and internal repositories, the public one otherwise) for `provenance`. Key-based signing contacts no Sigstore service.
- Create the signing key once per calling repository (or per team) with `cosign generate-key-pair`, which asks for a password and writes the encrypted private key `cosign.key` and the public key `cosign.pub`. Store the private key and its password as environment secrets of the `registry` environment (your `push_environment`), so that only approved runs on allowed branches and tags can sign:

  ```sh
  cosign generate-key-pair
  gh secret set COSIGN_PRIVATE_KEY --env registry --repo vbc-it/image-netbox < cosign.key
  gh secret set COSIGN_PASSWORD --env registry --repo vbc-it/image-netbox   # prompts for the password
  ```

  Then keep `cosign.key` and the password in the team's password manager (or delete the file) and publish `cosign.pub` where verifiers get it, e.g. committed to the calling repository. To rotate, create a new pair, replace both secrets and publish the new public key next to the old one: earlier signatures only verify with the old key.
- Verify a key signature and the SBOM attestation with the public key. The signatures have no transparency log entry, so verifiers must skip that check (`--insecure-ignore-tlog=true` in cosign 3; an admission controller such as Kyverno or the Sigstore policy-controller needs the equivalent setting):

  ```sh
  cosign verify --key cosign.pub --insecure-ignore-tlog=true quay.vbc.ac.at/it/netbox@sha256:...
  cosign verify-attestation --key cosign.pub --insecure-ignore-tlog=true --type spdxjson quay.vbc.ac.at/it/netbox@sha256:...
  ```

  The key only proves that a run with access to the `registry` environment signed the digest, not which workflow, repository or ref built it; that is what `provenance` records.

Environments (the push and deploy gate):

- `push` and `deploy` reference GitHub environments of the calling repository. GitHub creates a missing environment without any protection on first use, so the defaults keep working, but the gate only exists once you configure it: in the calling repository's settings, give `registry` (or your `push_environment`) and `aap` (or your `deploy_environment`) required reviewers and deployment branch and tag rules, e.g. only `main` and `v*` tags.
- Store the credentials there as environment secrets named `REGISTRY_PASSWORD`, `COSIGN_PRIVATE_KEY` and `COSIGN_PASSWORD` (in `registry`), and `AAP_USERNAME` and `AAP_PASSWORD` (in `aap`). Inside a job with an environment, an environment secret takes precedence over the secret the caller passes, and branches the environment does not allow cannot read it. Remove the repository secrets once the environment secrets are in place; a repository secret can be read by the workflow of any branch.
- Each job waits for its own approval, so a run with `aap_job_template` asks for two approvals when both environments require reviewers. Use one environment for both (`deploy_environment: registry`) if one approval is enough.
- Where the registry supports it, make release tags immutable (e.g. a Quay immutability policy for `v*`), so a pushed `v1.2.3` cannot be overwritten later by any push, approved or not.
- The image archive is uploaded as a workflow artifact. In a public repository, artifacts can be downloaded by any signed-in GitHub user while they exist (one day), so do not use this workflow for images that must not be public in a public repository. Large images count towards the artifact storage quota.

Deploy by digest:

- `deploy` sets `extra_vars.<aap_image_var>` (default `container_image_ref`) in `aap_launch` to `<registry>/<namespace>/<image>@sha256:...`, overriding a value the caller set. Use it in the playbook instead of a tag, which can move between the push and the launch. `aap_launch` must be a JSON object and its `extra_vars`, if set, a JSON object (or a string holding a JSON object; YAML strings are refused). The job template must allow variables on launch ("Prompt on launch" for variables, or a survey with that variable); when AAP reports the extra vars as ignored, the job warns. Set `aap_image_var: ''` to send `aap_launch` unchanged.

Requirements:

- `platform` needs `docker` (with BuildKit) and `skopeo`; `push_runner` needs `skopeo`, `curl` and `jq`. skopeo must support `--digestfile`, `--preserve-digests` and the `docker-daemon:` transport by image ID (tested with 1.25.2). `quay.vbc.ac.at` and `tower.vbc.ac.at` need a self-hosted runner.
- Point `push_runner` at runners you trust with the registry and AAP credentials, ideally dedicated and ephemeral ones that do not run builds: a runner that also builds images or runs tests can be tampered with by code from any branch.
- With `sbom: true`, `platform` also needs `curl`, `tar`, `sha256sum` and `jq`, and must reach `github.com` to download syft.
- With `secret_scan: true` (the default), `platform` needs `git` (so that `actions/checkout` creates a repository, not a plain download), `curl`, `tar`, `sha256sum` and `jq`, and must reach `github.com` to download betterleaks. To leave the base image's layers out of the image scan, `docker` needs buildx (`docker build --metadata-file`), and skopeo must reach the base image's registry (anonymously, or with `pull_registry_username` for `registry`); otherwise every layer is scanned.

Minimum caller permissions:

| Inputs | `permissions:` on the calling job |
|---|---|
| default | `contents: read` |
| `sign: true` | `contents: read` (the key comes from a secret) |
| `provenance: true` | `contents: read`, `id-token: write`, `attestations: write` |

- Environments need no extra token permission.
- The `push` job declares no permissions, so it gets the token as the caller grants it: a reusable workflow job that requests a permission the caller did not grant stops the whole run from starting, so `push` cannot request `id-token: write` only when `provenance` is set. It runs no repository code and does not use the token except for attestations; grant `id-token: write` and `attestations: write` only to callers that use `provenance`. `build` and `deploy` reduce the token to `contents: read` and nothing. `push` fails before pushing when `provenance` is set and `id-token: write` is missing.

Inputs:

- `image` (string, required): repository below the namespace, e.g. `netbox` or `galaxy/app`
- `namespace` (string, default: `it`): organization in the registry
- `registry` (string, default: `quay.vbc.ac.at`)
- `registry_username` (string, default: `''`): robot account with write access to the namespace; required when `push: true`
- `pull_registry_username` (string, default: `''`): read-only robot account on `registry` that `build` uses to pull private base images, with the `pull_registry_password` secret
- `ref` (string, default: ref of the run): branch, tag or commit of the calling repository to build, e.g. an existing git tag chosen in a `workflow_dispatch` run. With `ref` set, `push: true` requires explicit `tags`, because the run's ref name would label a different commit
- `context` (string, default: `.`): build context, relative to the repository root
- `dockerfile` (string, default: `Dockerfile`): relative to the repository root
- `target` (string, default: `''`): stage of a multi-stage Dockerfile to build, like `docker build --target`; empty builds the last stage. Build one stage per call, e.g. with a matrix over `image` and `target`
- `build_args` (string, default: `''`): newline-separated `KEY=VALUE` build arguments; visible in the image history, never use them for credentials
- `tags` (string, default: branch or tag name): newline-separated tags to push
- `push` (boolean, default: `false`)
- `platform` (string, default: `self-hosted`): runner to build on
- `push_runner` (string, default: `''`): runner for `push` and `deploy`; empty uses `platform`
- `push_environment` (string, default: `registry`): GitHub environment of the `push` job in the calling repository
- `deploy_environment` (string, default: `aap`): GitHub environment of the `deploy` job in the calling repository
- `secret_scan` (boolean, default: `true`): scan the commits of the build and the built image (the layers the build adds, config, SBOM) for leaked secrets with betterleaks; a finding fails `build`
- `image_scan_base_layers` (boolean, default: `false`): with `secret_scan`, also scan the layers of the base image the build starts from
- `sbom` (boolean, default: `false`): generate an SPDX SBOM with syft and upload it as an artifact; with `sign`, attach it as a signed attestation
- `sign` (boolean, default: `false`): additionally sign the pushed digest with cosign and the key in `cosign_private_key`, without a transparency log entry
- `provenance` (boolean, default: `false`): create a GitHub artifact attestation with build provenance for the pushed digest and push it to the registry; the recommended proof that this workflow built the image; needs `id-token: write` and `attestations: write`
- `aap_job_template` (string, default: `''`): numeric ID of the AAP job template to launch after a push
- `aap_launch` (string, default: `{}`): JSON body of the launch request, e.g. `{"job_tags": "reload", "extra_vars": {"tag": "main"}}`
- `aap_image_var` (string, default: `container_image_ref`): extra var that receives the pushed image by digest; empty adds none
- `aap_url` (string, default: `https://tower.vbc.ac.at`)
- `aap_timeout_minutes` (number, default: `60`)
- `aap_job_output` (boolean, default: `false`): print the output of the AAP job to the log as it arrives, polled with the job status every 15 seconds and once more after the job has finished. Fetching it can fail without failing the job (a warning), and a warning also says when AAP had not stored all events about a minute after the job finished; the job status alone decides. **The output can contain internal host names, addresses and any value a task does not hide with `no_log`, and everyone who can read the calling repository can read its Actions logs (everyone, for a public repository).** Lines starting with `::` in the output are not run as workflow commands.

Secrets:

- `build_secrets` (optional): newline-separated `ID=VALUE` BuildKit secrets for `docker build --secret`
- `registry_password` (optional): required when `push: true`; prefer an environment secret `REGISTRY_PASSWORD` in `push_environment`
- `pull_registry_password` (optional): password of `pull_registry_username`; required when it is set. `build` runs in no environment, so pass a repository or organization secret
- `aap_username`, `aap_password` (optional): required when `aap_job_template` is set; prefer environment secrets `AAP_USERNAME` and `AAP_PASSWORD` in `deploy_environment`
- `cosign_private_key`, `cosign_password` (optional): encrypted cosign private key and its password; the key is required when `sign: true`; prefer environment secrets `COSIGN_PRIVATE_KEY` and `COSIGN_PASSWORD` in `push_environment`

Outputs:

- `digest`: manifest digest of the pushed image, e.g. `sha256:...`; empty when `push: false`
- `image_ref`: `<registry>/<namespace>/<image>@<digest>`; empty when `push: false`
- `aap_job_id`: ID of the launched AAP job; empty when no job was launched
- `aap_job_url`: `<aap_url>/execution/jobs/playbook/<id>/output`; empty when no job was launched
- `secret_scan_rules`: space-separated betterleaks rule IDs that the secret scan found (set even though `build` fails); empty when it found nothing

Example (see "How to use" for `<full-sha>`):

```yaml
name: image

on:
    pull_request:
    merge_group:
    push:
        branches: [main]
        tags: ['v*']

jobs:
    image:
        permissions:
            contents: read
            id-token: write       # provenance
            attestations: write   # provenance
        uses: vbc-it/github-action-workflows/.github/workflows/container-image.yml@<full-sha> # v2.1.0
        # REGISTRY_PASSWORD, COSIGN_PRIVATE_KEY and COSIGN_PASSWORD are
        # environment secrets of the protected environment "registry",
        # AAP_USERNAME and AAP_PASSWORD of "aap"; they take precedence over
        # what is passed here.
        secrets:
            registry_password: ${{ secrets.REGISTRY_PASSWORD }}
            cosign_private_key: ${{ secrets.COSIGN_PRIVATE_KEY }}
            cosign_password: ${{ secrets.COSIGN_PASSWORD }}
            aap_username: ${{ secrets.AAP_USERNAME }}
            aap_password: ${{ secrets.AAP_PASSWORD }}
            # Read-only robot account for a private base image on the registry.
            pull_registry_password: ${{ secrets.QUAY_PULL_PASSWORD }}
            # Read in the Dockerfile with RUN --mount=type=secret,id=pip_token
            build_secrets: |
                pip_token=${{ secrets.PIP_TOKEN }}
        with:
            image: netbox
            registry_username: it+github_pusher
            pull_registry_username: it+github_puller
            build_args: |
                NETBOX_VERSION=v4.6.10-5.0.2
            push: ${{ github.event_name == 'push' }}
            push_runner: release
            push_environment: registry
            deploy_environment: aap
            sbom: true
            provenance: true
            # Optional: also sign with the team's cosign key.
            sign: true
            aap_job_template: ${{ github.ref_type == 'branch' && '123' || '' }}
            # The playbook deploys extra_vars.container_image_ref (image@sha256:...).
            aap_launch: '{"job_tags": "reload"}'
```

The self-test builds `tests/container_image` without pushing: it passes a build secret that the fixture Dockerfile checks, generates an SBOM and runs both secret scans, which must pass. The `secret-scan-logic` job runs `tests/secret_scan/test_secret_scan.sh`, which extracts the secret scan steps from the workflow and runs them like the runner: the source scan of pull requests, pushes and file scans against temporary git repositories with fake leaks (including a pull request that allowlists its own leak, which must still fail, also in a merge group), and the image scan of `tests/container_image` (must pass), `tests/container_image_docs` (example tokens in documentation, man pages and the snakeoil key, and a `user:password@host` URL, which must pass, also next to a repository config with the old `[allowlist]` table) and `tests/container_image_leak` (must fail), which writes a fake 1Password service account token, generated at build time so no token is committed, into the image. For the base layers, it pushes `tests/container_image_base`, a base image with such a token in its config, to a local registry and builds the targets of `tests/container_image_on_base` on it: the base image's token passes by default and fails with `image_scan_base_layers`, the same token added with `COPY` from the build context or from a builder stage, or in a final stage `FROM` a builder stage, fails, and a missing or unreadable base image scans every layer. It also checks that no token value appears in the logs, summaries or reports.

### `.github/workflows/dependabot-auto-merge.yml`

Turns on auto-merge for the pull requests Dependabot opens, for the update types the caller
lists (default: patch and minor versions). Other updates, such as a new major version, are
left to a person.

- Auto-merge merges only once the base branch's rules are met: required checks, required
  reviews and, when the branch has one, the merge queue, which then takes the pull request
  when it is ready. With a required review, a person still approves each Dependabot pull
  request; the workflow does not approve.
- The job runs only for pull requests whose author is `dependabot[bot]` and whose head is in
  the calling repository. Other pull requests skip it.
- The calling repository needs "Allow auto-merge" in its settings. The runner (`platform`,
  default `self-hosted`) needs `gh`.
- `dependabot/fetch-metadata` reads the update type. A grouped update has the type of its
  largest change.

Inputs: `update_types` (comma-separated, from `version-update:semver-patch`,
`version-update:semver-minor`, `version-update:semver-major`), `merge_method` (`squash`,
`merge` or `rebase`; a merge queue's own method wins) and `platform`.

```yaml
name: dependabot

on:
    pull_request:

permissions: {}

jobs:
    auto-merge:
        permissions:
            contents: write
            pull-requests: write
        uses: vbc-it/github-action-workflows/.github/workflows/dependabot-auto-merge.yml@<full-sha> # vX.Y.Z
```

## How to use

Pin a release by the full commit SHA of its tag, with the version as a comment:

```yaml
uses: vbc-it/github-action-workflows/.github/workflows/ansible-collection.yml@<full-sha> # v2.1.0
```

- In the examples, replace `<full-sha>` with the commit the `v2.1.0` tag points to: run `git rev-parse v2.1.0^{commit}` in a clone of this repository, or copy the commit from the release page. It is only known once the tag exists, so the examples use a placeholder.
- `@main` is not supported for callers: every merge here would run in your CI at once, without review on your side. Use the SHA rather than the tag name, so the reference fixes exactly the code you reviewed.
- [CHANGELOG.md](CHANGELOG.md) lists the changes of each release and, for v2.0.0, the breaking changes and migration steps.

Let Dependabot bump these references in your repository. With the `github-actions` ecosystem it updates `uses:` lines of reusable workflows pinned by SHA, including the version comment, and opens a pull request for each new release, so you adopt it through a review. The cooldown waits a week after a release of a third-party action before proposing it; releases of this repository are excluded from it and grouped, so they arrive the day after they are tagged in one pull request. In `.github/dependabot.yml` of the calling repository:

```yaml
version: 2
updates:
    - package-ecosystem: github-actions
      directory: /
      schedule:
          interval: daily
      cooldown:
          default-days: 7
          exclude:
              - vbc-it/github-action-workflows*
      groups:
          shared-workflows:
              patterns:
                  - vbc-it/github-action-workflows*
```

Why a SHA and not a moving tag such as `v2`: the shared workflows receive the caller's secrets (registry, cosign, AAP). Whoever can move a tag would change what runs with them in every calling repository at once, without a commit there. With SHA pins, each repository's history records which release it ran, a release that breaks a build stops at that repository's required checks, and undoing it is a revert. To adopt releases without a person in the loop, let `dependabot-auto-merge` merge the patch and minor bumps once the required checks pass; a branch ruleset that requires the build check (e.g. `image / build`) must be in place first, or auto-merge has nothing to wait for.

Call the `ansible-collection` workflow from your repository workflow:

```yaml
name: collection-ci

on:
    pull_request:
    push:
        branches: [main]
        tags: ['*']
    schedule:
        - cron: '0 4 * * 1'
    workflow_dispatch:

# Cancel superseded runs of a pull request; let main, tag and scheduled runs finish.
concurrency:
    group: ${{ github.workflow }}-${{ github.event.pull_request.number || github.run_id }}
    cancel-in-progress: ${{ github.event_name == 'pull_request' }}

jobs:
    tests:
        permissions:
            # write and actions: read only because molecule_lock_scenarios is used; otherwise contents: read
            contents: write
            actions: read
            pull-requests: read
        uses: vbc-it/github-action-workflows/.github/workflows/ansible-collection.yml@<full-sha> # v2.1.0
        secrets:
            automationhub_token: ${{ secrets.AUTOMATIONHUB_TOKEN }}
            # Optional: for onepassword lookups and private Galaxy servers in Molecule
            op_service_account_token: ${{ secrets.OP_SERVICE_ACCOUNT_TOKEN }}
            galaxy_server_token: ${{ secrets.GALAXY_SERVER_TOKEN }}
        with:
            platform: ubuntu-latest
            collection-path: tests/test_collection
            force_all_roles: false
            publish_to_automationhub: false
            automationhub_url: https://automationhub.example.com/api/automation-hub/
            # Optional: mirror Jenkins roleConfigs (unlisted roles still run all scenarios)
            molecule_scenarios: '{"ssh": ["default", "hostbased"], "certificate": []}'
            molecule_max_parallel: 4
            molecule_lock_scenarios: '["certificate/create"]'
            # Only these scenarios get op_service_account_token and galaxy_server_token
            molecule_secret_scenarios: '["certificate/create", "ssh/default"]'
            galaxy_token_servers: published
            molecule_base_config: .config/molecule/ci.yml
            ansible_config: .config/ansible.cfg
            # Defaults: build the tarball and upload JUnit reports on every run
            build_collection: true
            test_reports: true
            # Default: scan new commits for secrets (tarball and reports are always scanned)
            secret_scan: true
```

This workflow is tested in this repo by `.github/workflows/test-self.yml` with two fixture collections: `tests/ansible_collections/legacy_collection` (legacy layout, role-local `molecule/` folders) and `tests/ansible_collections/native_collection` (native layout, collection-level `extensions/molecule/`).
