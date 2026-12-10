#!/usr/bin/env bash
# Tests for the secret scan of the build job in .github/workflows/container-image.yml.
# The step scripts (scan scope, betterleaks install, allowlist collection, source
# scan, image scan) are extracted from the workflow and run like the runner does:
#   - source scan of pull requests and pushes against temporary git repositories
#     with a fake leak, including a pull request that tries to allowlist its own
#     leak (config, ignore file and an inline allow comment), also in a merge group;
#   - image scan of the clean fixture tests/container_image and the leaking
#     fixture tests/container_image_leak, built with docker and exported with skopeo,
#     and of tests/container_image_docs, whose example tokens the built-in allowlist
#     covers (also next to a repository config with the old [allowlist] table);
#   - image scan of the targets of tests/container_image_on_base, built on
#     tests/container_image_base (a base image with a fake token) pushed to a local
#     registry (registry:3.0.0): the base image's layers are left out unless
#     SCAN_BASE_LAYERS, layers the build adds are scanned, and an unknown base
#     scans everything.
# Every fake token must be absent from the logs, summaries and reports.
#
# Needs bash 4+, git, jq, curl, sha256sum, docker (BuildKit, buildx), skopeo and uv
# (or PYTHON pointing at a python with PyYAML), and network access to Docker Hub.
# BETTERLEAKS=/path/to/betterleaks skips the install step, e.g. to run locally
# with a macOS build.
# Run from anywhere: tests/secret_scan/test_secret_scan.sh
# shellcheck disable=SC2015  # pass() and fail() never fail
set -euo pipefail

repo=$(cd "$(dirname "$0")/../.." && pwd)
cd "$repo"
if [[ -n "${PYTHON:-}" ]]; then
  python=("$PYTHON")
else
  python=(uv run --quiet --no-project --with 'pyyaml==6.0.3' python)
fi

work=$(mktemp -d)
images=()
registry=""
cleanup() {
  if [[ ${#images[@]} -gt 0 ]]; then
    docker image rm --force "${images[@]}" > /dev/null 2>&1 || true
  fi
  if [[ -n "$registry" ]]; then
    docker rm --force "$registry" > /dev/null 2>&1 || true
  fi
  rm -rf "$work"
}
trap cleanup EXIT

# Writes the step scripts and the install environment to $work and checks the
# order of the steps in the build job.
"${python[@]}" -I - .github/workflows/container-image.yml "$work" <<'PY'
import sys
import yaml

with open(sys.argv[1], encoding="utf-8") as f:
    build = yaml.safe_load(f)["jobs"]["build"]
steps = build["steps"]
ids = [s.get("id") for s in steps]
for step_id in ("scan-scope", "install-betterleaks", "scan-config", "source-scan", "image-scan"):
    step = steps[ids.index(step_id)]
    with open(f"{sys.argv[2]}/{step_id}.sh", "w", encoding="utf-8") as f:
        f.write(step["run"])
with open(f"{sys.argv[2]}/install.env", "w", encoding="utf-8") as f:
    for key, value in steps[ids.index("install-betterleaks")]["env"].items():
        f.write(f"{key}={value}\n")

names = [s.get("name", s.get("uses", "")) for s in steps]
checkout = next(i for i, s in enumerate(steps) if s.get("uses", "").startswith("actions/checkout@"))
assert ids.index("scan-scope") < checkout < ids.index("scan-config") < ids.index("source-scan"), ids
assert ids.index("source-scan") < names.index("Build image"), "the source scan must run before the build"
assert ids.index("export") < ids.index("image-scan") < ids.index("upload") and ids.index("image-scan") < ids.index("upload-sbom"), \
    "the image scan must run after the export and before any upload"
for step_id in ("source-scan", "image-scan"):
    run = steps[ids.index(step_id)]["run"]
    assert "--redact" in run and "--ignore-gitleaks-allow" in run and "--validation" not in run, step_id
assert build["permissions"] == {"contents": "read"}, build["permissions"]
assert '--metadata-file "$BUILD_METADATA_FILE"' in steps[names.index("Build image")]["run"], \
    "the build must write the metadata that the image scan reads the base image from"
assert steps[ids.index("image-scan")]["env"]["SCAN_BASE_LAYERS"] == "${{ inputs.image_scan_base_layers }}"
print("ok   step order, --redact, --ignore-gitleaks-allow, no --validation, contents: read, build metadata")
PY

failures=0
pass() { echo "ok   $*"; }
fail() { echo "FAIL $*"; failures=$((failures + 1)); }

fake_token() {
  printf 'ops_eyJ%s' "$(head -c 240 /dev/urandom | base64 | tr -d '\n')"
}
tokens=()

if [[ -z "${BETTERLEAKS:-}" ]]; then
  mkdir -p "$work/install"
  : > "$work/install/env"
  (
    set -a
    # shellcheck source=/dev/null
    . "$work/install.env"
    set +a
    SCAN_DIR="$work/install/scan" GITHUB_ENV="$work/install/env" bash -e "$work/install-betterleaks.sh"
  )
  BETTERLEAKS=$(sed -n 's/^BETTERLEAKS=//p' "$work/install/env")
  pass "install-betterleaks downloads and checks betterleaks"
fi

# Runs a step script in a directory like the runner: run_step <step> <dir> <name> [VAR=value...]
# Leaves the log, GITHUB_OUTPUT and GITHUB_STEP_SUMMARY in $work/runs/<name>/ and sets $rc.
run_step() {
  local step=$1 dir=$2 name=$3
  shift 3
  local out="$work/runs/${name}"
  mkdir -p "$out"
  : > "$out/output"
  : > "$out/summary"
  rc=0
  (cd "$dir" && env GITHUB_OUTPUT="$out/output" GITHUB_STEP_SUMMARY="$out/summary" \
    BETTERLEAKS="$BETTERLEAKS" "$@" bash -e "$work/${step}.sh") > "$out/log" 2>&1 || rc=$?
}

# Fails if any fake token appears in what a run left behind.
check_redacted() {
  local name=$1 scan_dir=$2 token
  for token in "${tokens[@]}"; do
    if grep -rqF -- "$token" "$work/runs/${name}" "$scan_dir"; then
      fail "${name}: a fake token appears unredacted in the log, summary or report"
      return
    fi
  done
  pass "${name}: no token value in the log, summary or report"
}

# Expects rc and the rules output of a scan run: expect <name> <rc> <rules>
expect() {
  local name=$1 want_rc=$2 want_rules=$3 rules
  rules=$(sed -n 's/^rules=//p' "$work/runs/${name}/output")
  if [[ "$rc" -eq "$want_rc" && "$rules" == "$want_rules" ]]; then
    pass "${name}: exit ${rc}, rules '${rules}'"
  else
    fail "${name}: expected exit ${want_rc} and rules '${want_rules}', got exit ${rc} and rules '${rules}'"
    sed 's/^/     /' "$work/runs/${name}/log"
  fi
}

config_toml='[extend]
useDefault = true

[[allowlists]]
description = "fake tokens of the secret scan tests"
paths = ['"'''"'(?:^|/)leak\.txt$'"'''"', '"'''"'(?:^|/)etc/fake-op-service-account-token\.env$'"'''"']
'

# Creates $work/<name>/origin: main with one commit (plus .betterleaks.toml when
# base_config is yes), a pull request that adds leak.txt with two fake tokens,
# one marked betterleaks:allow (and, when pr_allowlist is yes, a commit that
# allowlists them in .betterleaks.toml and .betterleaksignore), refs/pull/1/merge
# like GitHub creates it, and main after merging the pull request.
make_origin() {
  local name=$1 base_config=$2 pr_allowlist=$3 origin="$work/$1/origin" leak_commit token allowed
  mkdir -p "$origin"
  git -C "$origin" init -q -b main
  git -C "$origin" config user.email test@example.invalid
  git -C "$origin" config user.name test
  echo base > "$origin/README"
  if [[ "$base_config" == yes ]]; then
    printf '%s' "$config_toml" > "$origin/.betterleaks.toml"
  fi
  git -C "$origin" add -A
  git -C "$origin" commit -q -m base
  git -C "$origin" checkout -q -b pr
  token=$(fake_token)
  allowed=$(fake_token)
  tokens+=("$token" "$allowed")
  # FAKE 1Password service account tokens, generated for this test only.
  printf 'OP_SERVICE_ACCOUNT_TOKEN=%s\nOTHER=%s # betterleaks:allow\n' "$token" "$allowed" > "$origin/leak.txt"
  git -C "$origin" add leak.txt
  git -C "$origin" commit -q -m leak
  leak_commit=$(git -C "$origin" rev-parse HEAD)
  if [[ "$pr_allowlist" == yes ]]; then
    printf '%s' "$config_toml" > "$origin/.betterleaks.toml"
    printf '%s:leak.txt:1password-service-account-token:1\n%s:leak.txt:1password-service-account-token:2\n' \
      "$leak_commit" "$leak_commit" > "$origin/.betterleaksignore"
    git -C "$origin" add -A
    git -C "$origin" commit -q -m 'allowlist my own leak'
  fi
  git -C "$origin" checkout -q main
  echo moved >> "$origin/README"
  git -C "$origin" commit -q -am 'main moves on'
  git -C "$origin" checkout -q --detach main
  git -C "$origin" merge -q --no-ff pr -m 'Merge pull request #1'
  git -C "$origin" update-ref refs/pull/1/merge HEAD
  git -C "$origin" checkout -q main
  git -C "$origin" merge -q --no-ff pr -m 'Merge pull request #1'
}

# Checks out like actions/checkout with the fetch depth that the scan-scope step
# chooses: checkout <name> <workspace> <event name> <event json> <ref to fetch>
checkout() {
  local name=$1 ws=$2 event=$3 event_json=$4 ref=$5 depth
  printf '%s' "$event_json" > "$work/$name/event-$(basename "$ws").json"
  run_step scan-scope "$work" "scope-$name-$(basename "$ws")" \
    GITHUB_EVENT_NAME="$event" GITHUB_EVENT_PATH="$work/$name/event-$(basename "$ws").json" \
    GITHUB_REF="$ref" SECRET_SCAN=true BUILD_REF=
  depth=$(sed -n 's/^fetch-depth=//p' "$work/runs/scope-$name-$(basename "$ws")/output")
  scope=$(sed -n 's/^scope=//p' "$work/runs/scope-$name-$(basename "$ws")/output")
  git init -q "$ws"
  local depth_argument=(--depth="$depth")
  # actions/checkout fetches the whole history for a fetch depth of 0.
  if [[ "$depth" == 0 ]]; then
    depth_argument=()
  fi
  git -C "$ws" fetch -q --no-tags "${depth_argument[@]}" "file://$work/$name/origin" "+${ref}:refs/remotes/checkout"
  git -C "$ws" checkout -q --detach refs/remotes/checkout
}

# Runs scan-config and source-scan in a checkout: source_scan <run name> <workspace> <event name> [VAR=value...]
source_scan() {
  local name=$1 ws=$2 event=$3 scan_dir="$work/scan-$1"
  shift 3
  mkdir -p "$scan_dir"
  run_step scan-config "$ws" "$name-config" SCAN_DIR="$scan_dir" GITHUB_EVENT_NAME="$event" BUILD_REF= "$@"
  if [[ "$rc" -ne 0 ]]; then
    fail "$name: scan-config failed"
    sed 's/^/     /' "$work/runs/$name-config/log"
  fi
  run_step source-scan "$ws" "$name" SCAN_DIR="$scan_dir" SCOPE="$scope" GITHUB_WORKSPACE="$ws"
}

pr_event='{"pull_request":{"commits":2}}'
pr_allowlist_event='{"pull_request":{"commits":3}}'

# 1. A pull request that allowlists its own leak still fails: the allowlists come
#    from the base commit and the inline allow comment is ignored.
make_origin selfallow no yes
checkout selfallow "$work/selfallow/pr" pull_request "$pr_allowlist_event" refs/pull/1/merge
[[ "$scope" == pull_request ]] || fail "selfallow: scope ${scope}, expected pull_request"
source_scan pr-self-allowlist "$work/selfallow/pr" pull_request
expect pr-self-allowlist 1 1password-service-account-token
count=$(jq length "$work/scan-pr-self-allowlist/source.json")
[[ "$count" -eq 2 ]] && pass "pr-self-allowlist: both tokens reported, the allow comment is ignored" \
  || fail "pr-self-allowlist: expected 2 findings, got ${count}"
check_redacted pr-self-allowlist "$work/scan-pr-self-allowlist"

# 2. After the merge the allowlist is on main: the push build uses it.
checkout selfallow "$work/selfallow/push" push '{"commits":[{},{},{}]}' refs/heads/main
[[ "$scope" == push ]] || fail "selfallow push: scope ${scope}, expected push"
source_scan push-allowlisted "$work/selfallow/push" push
expect push-allowlisted 0 ""

# 3. An allowlist on the base branch applies to the pull request.
make_origin baseallow yes no
checkout baseallow "$work/baseallow/pr" pull_request "$pr_event" refs/pull/1/merge
source_scan pr-base-allowlist "$work/baseallow/pr" pull_request
expect pr-base-allowlist 0 ""

# 4. Pushed commits and the files of a dispatched build without allowlists fail.
make_origin plain no no
checkout plain "$work/plain/push" push '{"commits":[{},{}]}' refs/heads/main
source_scan push-leak "$work/plain/push" push
expect push-leak 1 1password-service-account-token
check_redacted push-leak "$work/scan-push-leak"
checkout plain "$work/plain/dispatch" workflow_dispatch '{}' refs/heads/main
[[ "$scope" == tree ]] || fail "plain dispatch: scope ${scope}, expected tree"
source_scan dispatch-leak "$work/plain/dispatch" workflow_dispatch
expect dispatch-leak 1 1password-service-account-token
check_redacted dispatch-leak "$work/scan-dispatch-leak"

# 4b. A merge group reads the allowlists from its base commit, like a pull request:
#     the pull request's own allowlist is ignored, the base branch's applies.
for name in selfallow baseallow; do
  base_sha=$(git -C "$work/$name/origin" rev-parse 'refs/pull/1/merge^1')
  head_sha=$(git -C "$work/$name/origin" rev-parse refs/pull/1/merge)
  event_json="{\"merge_group\":{\"base_sha\":\"${base_sha}\",\"head_sha\":\"${head_sha}\"}}"
  checkout "$name" "$work/$name/queue" merge_group "$event_json" refs/pull/1/merge
  [[ "$scope" == tree ]] || fail "$name merge_group: scope ${scope}, expected tree"
  source_scan "queue-$name" "$work/$name/queue" merge_group GITHUB_EVENT_PATH="$work/$name/event-queue.json"
  if [[ "$name" == selfallow ]]; then
    expect queue-selfallow 1 1password-service-account-token
    check_redacted queue-selfallow "$work/scan-queue-selfallow"
  else
    expect queue-baseallow 0 ""
  fi
done
grep -qF "base commit ${base_sha:0:12} of the merge group" "$work/runs/queue-baseallow-config/summary" \
  && pass "queue-baseallow: the allowlist comes from the base commit of the merge group" \
  || fail "queue-baseallow: the summary does not name the base commit of the merge group"

# 5. Image scan of the fixtures.
printf 'fixture-value' > "$work/fixture_secret"
docker build --load --quiet --file tests/container_image/Dockerfile --target image --build-arg GREETING=hello \
  --secret "id=fixture_secret,src=$work/fixture_secret" --metadata-file "$work/meta-clean.json" \
  --iidfile "$work/iid-clean" tests/container_image > /dev/null
images+=("$(cat "$work/iid-clean")")
docker build --load --quiet --file tests/container_image_leak/Dockerfile \
  --metadata-file "$work/meta-leak.json" --iidfile "$work/iid-leak" tests/container_image_leak > /dev/null
images+=("$(cat "$work/iid-leak")")
image_token=$(docker run --rm "$(cat "$work/iid-leak")" cat /etc/fake-op-service-account-token.env | sed -n 's/^OP_SERVICE_ACCOUNT_TOKEN=//p')
if [[ "$image_token" =~ ^ops_eyJ[A-Za-z0-9+/]{250,}$ ]]; then
  tokens+=("$image_token")
  pass "the leak fixture contains a token-shaped fake value"
else
  fail "the leak fixture does not contain a token-shaped fake value"
fi
for fixture in clean leak; do
  mkdir -p "$work/archive-$fixture"
  skopeo copy --quiet "docker-daemon:$(cat "$work/iid-$fixture")" "oci-archive:$work/archive-$fixture/image.tar"
done

# Lets skopeo in the image scan read the local registry over http. Ubuntu's
# skopeo 1.13 ignores CONTAINERS_REGISTRIES_CONF but reads the file in HOME.
skopeo_home="$work/skopeo-home"
registries_conf="$skopeo_home/.config/containers/registries.conf"
mkdir -p "${registries_conf%/*}"
: > "$registries_conf"

# image_scan <run name> <fixture> <scan dir with the collected config> <workspace> [VAR=value...]
image_scan() {
  local name=$1 fixture=$2 scan_dir=$3 ws=$4
  shift 4
  run_step image-scan "$ws" "$name" SCAN_DIR="$scan_dir" ARCHIVE_DIR="$work/archive-$fixture" SBOM=false SBOM_DIR= \
    BUILD_METADATA_FILE="$work/meta-$fixture.json" SCAN_BASE_LAYERS=false \
    HOME="$skopeo_home" CONTAINERS_REGISTRIES_CONF="$registries_conf" "$@"
}
image_scan image-clean clean "$work/scan-push-leak" "$work/plain/push"
expect image-clean 0 ""
grep -qF 'busybox@sha256:a7dbc319b143' "$work/runs/image-clean/summary" \
  && pass "image-clean: the busybox layer is resolved as the base image" \
  || fail "image-clean: the summary does not name busybox as the base image"
# The pull request's own allowlist also lists the image path; it is ignored.
image_scan image-leak leak "$work/scan-pr-self-allowlist" "$work/selfallow/pr"
expect image-leak 1 1password-service-account-token
report_rule=$(jq -r '[.[].RuleID] | unique | join(" ")' "$work/scan-pr-self-allowlist/image.json")
[[ "$report_rule" == 1password-service-account-token ]] && pass "image-leak: report names the rule" \
  || fail "image-leak: report rules '${report_rule}'"
grep -q 'layer-[0-9]*\.tar\.gz!etc/fake-op-service-account-token\.env' "$work/runs/image-leak/summary" \
  && pass "image-leak: summary names the file in its layer" || fail "image-leak: summary lacks the file"
check_redacted image-leak "$work/scan-pr-self-allowlist"
image_scan image-base-allowlist leak "$work/scan-pr-base-allowlist" "$work/baseallow/pr"
expect image-base-allowlist 0 ""

# The built-in allowlist: tokens in documentation, man pages and the snakeoil key, and a
# user:password@host URL pass without a repository allowlist and with one that still uses
# the old [allowlist] table, which cannot be combined with [[allowlists]] in one file.
docker build --load --quiet --metadata-file "$work/meta-docs.json" --iidfile "$work/iid-docs" \
  tests/container_image_docs > /dev/null
images+=("$(cat "$work/iid-docs")")
while read -r line; do
  tokens+=("${line#*=}")
done < <(docker run --rm "$(cat "$work/iid-docs")" cat /usr/share/doc/example/README /usr/share/man/man1/example.1 \
  /usr/local/lib/example/1.0/doc/README.md /etc/ssl/private/ssl-cert-snakeoil.key)
mkdir -p "$work/archive-docs"
skopeo copy --quiet "docker-daemon:$(cat "$work/iid-docs")" "oci-archive:$work/archive-docs/image.tar"
image_scan image-docs docs "$work/scan-push-leak" "$work/plain/push"
expect image-docs 0 ""
mkdir -p "$work/scan-legacy/config"
printf '[extend]\nuseDefault = true\n\n[allowlist]\npaths = ['"'''"'(?:^|/)nothing$'"'''"']\n' \
  > "$work/scan-legacy/config/config.toml"
image_scan image-docs-legacy-config docs "$work/scan-legacy" "$work/plain/push"
expect image-docs-legacy-config 0 ""
image_scan image-leak-legacy-config leak "$work/scan-legacy" "$work/plain/push"
expect image-leak-legacy-config 1 1password-service-account-token

docker build --load --quiet --metadata-file "$work/meta-duplicate.json" --iidfile "$work/iid-duplicate" \
  tests/container_image_duplicate_layer > /dev/null
images+=("$(cat "$work/iid-duplicate")")
mkdir -p "$work/archive-duplicate"
skopeo copy --quiet "docker-daemon:$(cat "$work/iid-duplicate")" "oci-archive:$work/archive-duplicate/image.tar"
image_scan image-duplicate-layer duplicate "$work/scan-push-leak" "$work/plain/push" SCAN_BASE_LAYERS=true
expect image-duplicate-layer 0 ""

# 6. A base image with a fake token, pulled by digest from a local registry.
# The port is chosen here: Docker Desktop's daemon cannot push to a host port
# that docker picked (-p 127.0.0.1::5000).
for _ in 1 2 3 4 5; do
  port=$((49152 + RANDOM % 16384))
  if registry=$(docker run --detach --rm --quiet -p "127.0.0.1:${port}:5000" \
    registry:3.0.0@sha256:6c5666b861f3505b116bb9aa9b25175e71210414bd010d92035ff64018f9457e 2> /dev/null); then
    break
  fi
  registry=""
done
if [[ -z "$registry" ]]; then
  echo "Could not start the local registry." >&2
  exit 1
fi
printf '[[registry]]\nlocation = "127.0.0.1:%s"\ninsecure = true\n' "$port" > "$registries_conf"
base_tag="127.0.0.1:${port}/base:test"
docker build --load --quiet --file tests/container_image_base/Dockerfile --tag "$base_tag" \
  tests/container_image_base > /dev/null
images+=("$base_tag")
docker push --quiet "$base_tag" > /dev/null
base_digest=$(HOME="$skopeo_home" CONTAINERS_REGISTRIES_CONF="$registries_conf" skopeo inspect --raw "docker://$base_tag" | sha256sum | cut -c1-64)
base="127.0.0.1:${port}/base@sha256:${base_digest}"
base_token=$(docker run --rm "$base_tag" cat /etc/example-app/example.env | sed -n 's/^OP_SERVICE_ACCOUNT_TOKEN=//p')
tokens+=("$base_token")

# The copy-context target copies the base image's own token from the build context.
mkdir -p "$work/on-base"
cp tests/container_image_on_base/Dockerfile "$work/on-base/Dockerfile"
printf 'OP_SERVICE_ACCOUNT_TOKEN=%s\n' "$base_token" > "$work/on-base/fake.env"
for target in clean copy-context copy-from-builder from-builder; do
  docker build --load --quiet --build-arg "BASE=$base" --target "$target" \
    --metadata-file "$work/meta-on-base-$target.json" --iidfile "$work/iid-on-base-$target" "$work/on-base" > /dev/null
  images+=("$(cat "$work/iid-on-base-$target")")
  mkdir -p "$work/archive-on-base-$target"
  skopeo copy --quiet "docker-daemon:$(cat "$work/iid-on-base-$target")" "oci-archive:$work/archive-on-base-$target/image.tar"
done
tokens+=("$(docker run --rm "$(cat "$work/iid-on-base-from-builder")" cat /tmp/fake.env | sed -n 's/^OP_SERVICE_ACCOUNT_TOKEN=//p')")
tokens+=("$(docker run --rm "$(cat "$work/iid-on-base-copy-from-builder")" cat /etc/fake.env | sed -n 's/^OP_SERVICE_ACCOUNT_TOKEN=//p')")

image_scan image-base-default on-base-clean "$work/scan-push-leak" "$work"
expect image-base-default 0 ""
grep -qF "127.0.0.1:${port}/base@sha256:${base_digest:0:12}" "$work/runs/image-base-default/summary" \
  && pass "image-base-default: the base image is resolved from the provenance" \
  || fail "image-base-default: the summary does not name the base image"
check_redacted image-base-default "$work/scan-push-leak"

image_scan image-base-layers on-base-clean "$work/scan-push-leak" "$work" SCAN_BASE_LAYERS=true
expect image-base-layers 1 1password-service-account-token
grep -q 'layer-[0-9]*\.tar\.gz!etc/example-app/example\.env' "$work/runs/image-base-layers/summary" \
  && pass "image-base-layers: summary names the base image's file" || fail "image-base-layers: summary lacks the base image's file"
check_redacted image-base-layers "$work/scan-push-leak"

for target in copy-context copy-from-builder from-builder; do
  image_scan "image-$target" "on-base-$target" "$work/scan-push-leak" "$work"
  expect "image-$target" 1 1password-service-account-token
  check_redacted "image-$target" "$work/scan-push-leak"
done

# Without metadata, or with a base image that cannot be read, every layer is scanned.
image_scan image-no-metadata on-base-clean "$work/scan-push-leak" "$work" BUILD_METADATA_FILE="$work/missing.json"
expect image-no-metadata 1 1password-service-account-token
jq '."buildx.build.provenance".materials[].digest.sha256 |= "0000000000000000000000000000000000000000000000000000000000000000"' \
  "$work/meta-on-base-clean.json" > "$work/meta-unresolvable.json"
image_scan image-unresolvable-base on-base-clean "$work/scan-push-leak" "$work" BUILD_METADATA_FILE="$work/meta-unresolvable.json"
expect image-unresolvable-base 1 1password-service-account-token
grep -q '^::warning::' "$work/runs/image-unresolvable-base/log" \
  && pass "image-unresolvable-base: warns that the base image could not be read" \
  || fail "image-unresolvable-base: no warning"

if [[ "$failures" -gt 0 ]]; then
  echo "${failures} failure(s)"
  exit 1
fi
echo "all secret scan tests passed"
