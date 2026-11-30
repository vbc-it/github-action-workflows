#!/usr/bin/env bash
# Tests for the secret scans of .github/workflows/ansible-collection.yml: the
# "Install betterleaks" step (and the scan.sh it writes), the "Scan new
# commits for secrets" step of secret-scan, the "Scan collection tarball for
# secrets" step of build and the "Scan test report for secrets" step of the
# Molecule jobs. The step scripts are extracted from the workflow and run
# against throwaway git repositories, tarballs and reports that contain a fake
# 1Password service account token, generated here so that no token is ever
# committed. Every case also checks that the token is not in the output.
#
# On Linux x64 or arm64 the install step downloads and verifies betterleaks
# itself. Elsewhere set BETTERLEAKS_BIN to a betterleaks 1.10.1 binary; scan.sh
# is then taken from the install step. Needs bash 4+, git, jq and python3 with
# PyYAML, e.g.
#   PYTHON=tests/ansible_collections/legacy_collection/.venv/bin/python tests/secret_scan/test_ansible_collection.sh
# shellcheck disable=SC2015  # fail() never fails
set -euo pipefail

repo=$(cd "$(dirname "$0")/../.." && pwd)
cd "$repo"
python=${PYTHON:-python3}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/runner"

"$python" -I - .github/workflows/ansible-collection.yml "$work" <<'PY'
import json
import sys
import yaml

with open(sys.argv[1], encoding="utf-8") as f:
    jobs = yaml.safe_load(f)["jobs"]
for job, name, out in (
    ("secret-scan", "Install betterleaks", "install.sh"),
    ("secret-scan", "Scan new commits for secrets", "commits.sh"),
    ("build", "Scan collection tarball for secrets", "tarball.sh"),
    ("molecule", "Scan test report for secrets", "report.sh"),
):
    step = next(s for s in jobs[job]["steps"] if s.get("name") == name)
    with open(f"{sys.argv[2]}/{out}", "w", encoding="utf-8") as f:
        f.write(step["run"])
    if out == "install.sh":
        with open(f"{sys.argv[2]}/install.env", "w", encoding="utf-8") as f:
            json.dump(step["env"], f)
# The same steps, through the YAML aliases, in the other jobs.
for job, name in (
    ("molecule-locked", "Scan test report for secrets"),
    ("build-collection", "Scan collection tarball for secrets"),
    ("sanity", "Install betterleaks"),
    ("molecule", "Install betterleaks"),
    ("build", "Install betterleaks"),
    ("build-collection", "Install betterleaks"),
):
    assert any(s.get("name") == name for s in jobs[job]["steps"]), (job, name)
PY

# Install betterleaks into $work/runner/betterleaks, as the workflow does.
mapfile -t install_env < <(jq -r 'to_entries[] | "\(.key)=\(.value)"' "$work/install.env")
if [[ -n "${BETTERLEAKS_BIN:-}" ]]; then
  # Only the scan.sh part of the step: the download is for Linux.
  mkdir -p "$work/runner/betterleaks"
  cp "$BETTERLEAKS_BIN" "$work/runner/betterleaks/betterleaks"
  sed -n "/^cat > \"\$dir\/scan.sh\" <<'SCAN'\$/,/^SCAN\$/p" "$work/install.sh" | sed '1d;$d' > "$work/runner/betterleaks/scan.sh"
  chmod +x "$work/runner/betterleaks/scan.sh"
  grep -q 'exit 1' "$work/runner/betterleaks/scan.sh"
else
  env "${install_env[@]}" RUNNER_TEMP="$work/runner" bash --noprofile --norc -eo pipefail "$work/install.sh"
fi
version=$("$work/runner/betterleaks/betterleaks" version)
[[ "$version" == "$(jq -r .BETTERLEAKS_VERSION "$work/install.env")" ]] || {
  echo "betterleaks $version is not the pinned version"
  exit 1
}

# A fake 1Password service account token: the rule needs "ops_eyJ", 250 or
# more base64 characters and a Shannon entropy above 4.
fake_token() {
  local chars=ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789 token=ops_eyJ i
  for ((i = 0; i < 300; i++)); do
    token+=${chars:RANDOM % ${#chars}:1}
  done
  printf '%s' "$token"
}
token=$(fake_token)
rule=1password-service-account-token

failures=0
fail() { echo "FAIL $1"; failures=$((failures + 1)); }

# run_step <script> <dir> <log> [VAR=value ...]: runs a step script in <dir>
# as GitHub does, with its log and job summary in <log>.
run_step() {
  local script=$1 dir=$2 log=$3
  shift 3
  : > "$log.summary"
  (cd "$dir" && env RUNNER_TEMP="$work/runner" GITHUB_STEP_SUMMARY="$log.summary" "$@" \
    bash --noprofile --norc -eo pipefail "$work/$script") > "$log" 2>&1
}
# expect <case> <pass|leak> <log>: checks the result of run_step ($rc), that a
# leak is reported with the rule and that the token is in no output.
expect() {
  local name=$1 want=$2 log=$3
  if grep -qF "${token:7:40}" "$log" "$log.summary"; then
    fail "$name: the token is in the output"
  fi
  if [[ "$want" == pass ]]; then
    [[ $rc -eq 0 ]] && echo "ok   $name" || { fail "$name: expected success, got exit code $rc"; cat "$log"; }
  elif [[ $rc -eq 0 ]]; then
    fail "$name: expected a finding"
    cat "$log"
  elif ! grep -q "::error title=Secret detected::$rule in " "$log" || ! grep -q "| \`$rule\` |" "$log.summary"; then
    fail "$name: the finding is not reported"
    cat "$log" "$log.summary"
  else
    echo "ok   $name"
  fi
}

# A git repository like the checkout of secret-scan: refs/remotes/origin/*
# holds the branches of the remote.
git_repo() {
  local dir=$1
  git init -q -b main "$dir"
  git -C "$dir" config user.email test@example.com
  git -C "$dir" config user.name test
  git -C "$dir" config commit.gpgsign false
}
commit() { # commit <dir> <file> <content>: prints the new commit
  mkdir -p "$(dirname "$1/$2")"
  printf '%s\n' "$3" > "$1/$2"
  git -C "$1" add -A
  git -C "$1" commit -q -m "change $2"
  git -C "$1" rev-parse HEAD
}
zero=0000000000000000000000000000000000000000

g="$work/repo"
git_repo "$g"
c0=$(commit "$g" README.md "fixture")
c1=$(commit "$g" roles/a/defaults/main.yml "a: 1")
c2=$(commit "$g" roles/a/vars/main.yml "op_token: $token")
c3=$(commit "$g" roles/a/vars/main.yml "op_token: \"{{ lookup('env', 'OP_TOKEN') }}\"")
git -C "$g" update-ref refs/remotes/origin/main "$c3"

# event <file> <json>: writes an event payload.
event() { printf '%s\n' "$2" > "$work/$1.json"; }
commits() { # commits <case> <pass|leak> [VAR=value ...]
  local name=$1 want=$2
  shift 2
  rc=0
  run_step commits.sh "$g" "$work/log" GITHUB_WORKSPACE="$g" GITHUB_SHA="$(git -C "$g" rev-parse HEAD)" \
    GITHUB_REF_TYPE=branch GITHUB_REF_NAME=main "$@" || rc=$?
  expect "$name" "$want" "$work/log"
}

event push-clean "{\"before\": \"$c0\", \"after\": \"$c1\"}"
commits "push: clean commits pass" pass GITHUB_EVENT_NAME=push GITHUB_EVENT_PATH="$work/push-clean.json"
grep -q 'No secrets found in 1 new commit(s)' "$work/log.summary" || fail "push: summary of a clean scan"

event push-leak "{\"before\": \"$c1\", \"after\": \"$c3\"}"
commits "push: a token added and removed again is found" leak GITHUB_EVENT_NAME=push GITHUB_EVENT_PATH="$work/push-leak.json"
grep -qF "roles/a/vars/main.yml:1 (commit ${c2:0:12})" "$work/log" || fail "push: finding names file, line and commit"

event push-after "{\"before\": \"$c2\", \"after\": \"$c3\"}"
commits "push: commits before the range are not scanned" pass GITHUB_EVENT_NAME=push GITHUB_EVENT_PATH="$work/push-after.json"

event pr "{\"pull_request\": {\"base\": {\"sha\": \"$c1\"}, \"head\": {\"sha\": \"$c3\"}}}"
commits "pull_request: base..head is scanned" leak GITHUB_EVENT_NAME=pull_request GITHUB_EVENT_PATH="$work/pr.json"

event mg "{\"merge_group\": {\"base_sha\": \"$c1\", \"head_sha\": \"$c3\"}}"
commits "merge_group: base..head is scanned" leak GITHUB_EVENT_NAME=merge_group GITHUB_EVENT_PATH="$work/mg.json"

event pr-missing "{\"pull_request\": {\"base\": {\"sha\": \"$zero\"}, \"head\": {\"sha\": \"$c3\"}}}"
rc=0
run_step commits.sh "$g" "$work/log" GITHUB_WORKSPACE="$g" GITHUB_EVENT_NAME=pull_request GITHUB_EVENT_PATH="$work/pr-missing.json" || rc=$?
[[ $rc -ne 0 ]] && grep -q 'Base commit .* is not in the checkout' "$work/log" && echo "ok   pull_request: a missing base fails" \
  || fail "pull_request: a missing base fails"

# A new branch (before is all zeros): only the commits on no other branch.
git -C "$g" checkout -q -b feature "$c3"
c4=$(commit "$g" roles/b/defaults/main.yml "b: 1")
git -C "$g" update-ref refs/remotes/origin/feature "$c4"
event new-branch "{\"before\": \"$zero\", \"after\": \"$c4\"}"
commits "new branch: commits on other branches are not scanned" pass \
  GITHUB_EVENT_NAME=push GITHUB_EVENT_PATH="$work/new-branch.json" GITHUB_REF_NAME=feature
grep -q 'No secrets found in 1 new commit(s)' "$work/log.summary" || fail "new branch: scans only its own commit"

c5=$(commit "$g" roles/b/vars/main.yml "token: $token")
git -C "$g" update-ref refs/remotes/origin/feature "$c5"
event new-branch-leak "{\"before\": \"$zero\", \"after\": \"$c5\"}"
commits "new branch: its own commits are scanned" leak \
  GITHUB_EVENT_NAME=push GITHUB_EVENT_PATH="$work/new-branch-leak.json" GITHUB_REF_NAME=feature

# A force push: the old commit is not in the checkout.
event force "{\"before\": \"1111111111111111111111111111111111111111\", \"after\": \"$c5\"}"
commits "force push: commits on no other branch are scanned" leak \
  GITHUB_EVENT_NAME=push GITHUB_EVENT_PATH="$work/force.json" GITHUB_REF_NAME=feature

# A new tag on a commit of a branch: nothing new.
event tag "{\"before\": \"$zero\", \"after\": \"$c5\"}"
commits "new tag: commits on branches are not scanned again" pass \
  GITHUB_EVENT_NAME=push GITHUB_EVENT_PATH="$work/tag.json" GITHUB_REF_TYPE=tag GITHUB_REF_NAME=v1.0.0
grep -q 'No new commits to scan' "$work/log" || fail "new tag: no commits scanned"

# The caller's .betterleaksignore, with the fingerprint from the finding.
fingerprint="$c5:roles/b/vars/main.yml:$rule:1"
c6=$(commit "$g" .betterleaksignore "$fingerprint")
git -C "$g" update-ref refs/remotes/origin/feature "$c6"
event ignored "{\"before\": \"$c4\", \"after\": \"$c6\"}"
commits "push: a finding in .betterleaksignore passes" pass GITHUB_EVENT_NAME=push GITHUB_EVENT_PATH="$work/ignored.json" GITHUB_REF_NAME=feature
grep -q 'title=Secret scan configuration changed::These commits change .betterleaksignore' "$work/log" \
  || fail "push: a changed ignore file is pointed out"
git -C "$g" rm -q .betterleaksignore
git -C "$g" commit -q -m "drop ignore file"
git -C "$g" update-ref refs/remotes/origin/feature HEAD

# A config from the environment (as a repository step could set through
# GITHUB_ENV) is ignored; the repository's .gitleaks.toml is used.
empty_config=$'[[rules]]\nid = "nothing"\nregex = \'\'\'nothing-matches-this\'\'\'\nkeywords = ["nothing-matches-this"]'
commits "push: BETTERLEAKS_CONFIG_TOML from the environment is ignored" leak \
  GITHUB_EVENT_NAME=push GITHUB_EVENT_PATH="$work/ignored.json" GITHUB_REF_NAME=feature BETTERLEAKS_CONFIG_TOML="$empty_config"
printf '%s\n' "$empty_config" > "$g/.gitleaks.toml"
commits "push: the repository's .gitleaks.toml is used" pass \
  GITHUB_EVENT_NAME=push GITHUB_EVENT_PATH="$work/ignored.json" GITHUB_REF_NAME=feature
grep -q "Using the repository's .gitleaks.toml" "$work/log" || fail "push: config file is named"
rm "$g/.gitleaks.toml"

# Pull requests cannot allowlist their own leak: config and ignore files come
# from the base commit, inline allow comments are not honoured.
p="$work/pr-repo"
git_repo "$p"
p0=$(commit "$p" README.md "fixture")
git -C "$p" update-ref refs/remotes/origin/main "$p0"
pr() { # pr <case> <pass|leak> <base> <head> [VAR=value ...]
  local name=$1 want=$2 base=$3 head=$4
  shift 4
  git -C "$p" checkout -q --detach "$head"
  event pr-own "{\"pull_request\": {\"base\": {\"sha\": \"$base\"}, \"head\": {\"sha\": \"$head\"}}}"
  rc=0
  run_step commits.sh "$p" "$work/log" GITHUB_WORKSPACE="$p" GITHUB_SHA="$head" GITHUB_EVENT_NAME=pull_request \
    GITHUB_EVENT_PATH="$work/pr-own.json" GITHUB_REF_TYPE=branch GITHUB_REF_NAME=1/merge "$@" || rc=$?
  expect "$name" "$want" "$work/log"
  git -C "$p" checkout -q -f "$head"
}
git -C "$p" checkout -q -b own "$p0"
l1=$(commit "$p" roles/a/vars/main.yml "token: $token")
l2=$(commit "$p" .betterleaksignore "$l1:roles/a/vars/main.yml:$rule:1")
pr "pull_request: an ignore entry added by the PR itself does not apply" leak "$p0" "$l2"
[[ -z "$(git -C "$p" status --porcelain)" ]] || fail "pull_request: the scan leaves the checkout unchanged"
grep -q 'takes effect only after merge' "$work/log" || fail "pull_request: a changed ignore file is pointed out"
l3=$(commit "$p" .gitleaks.toml "$empty_config")
pr "pull_request: a config added by the PR itself does not apply" leak "$p0" "$l3"

git -C "$p" checkout -q -b inline "$p0"
i1=$(commit "$p" roles/a/vars/main.yml "token: $token # betterleaks:allow")
pr "pull_request: an inline betterleaks:allow comment does not apply" leak "$p0" "$i1"
git -C "$p" update-ref refs/remotes/origin/inline "$i1"
event inline-push "{\"before\": \"$p0\", \"after\": \"$i1\"}"
rc=0
run_step commits.sh "$p" "$work/log" GITHUB_WORKSPACE="$p" GITHUB_EVENT_NAME=push GITHUB_EVENT_PATH="$work/inline-push.json" \
  GITHUB_REF_TYPE=branch GITHUB_REF_NAME=inline || rc=$?
expect "push: an inline betterleaks:allow comment does not apply either" leak "$work/log"

# An ignore entry already in the base (e.g. copied from an earlier run) applies:
# the leak commit is on a side branch the PR merges.
git -C "$p" checkout -q -b side "$p0"
s1=$(commit "$p" roles/b/vars/main.yml "token: $token")
git -C "$p" checkout -q main
b1=$(commit "$p" .betterleaksignore "$s1:roles/b/vars/main.yml:$rule:1")
git -C "$p" update-ref refs/remotes/origin/main "$b1"
git -C "$p" checkout -q -b merge "$b1"
git -C "$p" merge -q --no-edit side
m1=$(git -C "$p" rev-parse HEAD)
pr "pull_request: an ignore entry in the base applies" pass "$b1" "$m1"
b2=$(commit "$p" .gitleaks.toml "$empty_config")
git -C "$p" checkout -q -b leak2 "$b2"
s2=$(commit "$p" roles/c/vars/main.yml "token: $token")
pr "pull_request: a config in the base applies" pass "$b2" "$s2"
grep -q "Using the repository's .gitleaks.toml" "$work/log" || fail "pull_request: base config is named"

# workflow_dispatch and schedule: the files of the commit.
git -C "$g" checkout -q main
commits "workflow_dispatch: the files of a clean commit pass" pass GITHUB_EVENT_NAME=workflow_dispatch GITHUB_EVENT_PATH=/dev/null
printf 'token: %s\n' "$token" > "$g/leak.txt"
commits "schedule: a token in the files is found" leak GITHUB_EVENT_NAME=schedule GITHUB_EVENT_PATH=/dev/null
rm "$g/leak.txt"

# Collection tarball: unpacked and scanned before upload or publish.
tarball() { # tarball <name> <token or text>
  local src="$work/tar-src/$1"
  mkdir -p "$src/roles/a/defaults"
  printf 'namespace: ns\nname: c\nversion: 1.0.0\n' > "$src/galaxy.yml"
  printf 'value: %s\n' "$2" > "$src/roles/a/defaults/main.yml"
  tar -czf "$work/$1.tar.gz" -C "$src" .
}
tarball ns-clean-1.0.0 "not a secret"
rc=0
run_step tarball.sh "$g" "$work/log" GITHUB_WORKSPACE="$g" TARBALL="$work/ns-clean-1.0.0.tar.gz" || rc=$?
expect "tarball: a clean collection passes" pass "$work/log"
tarball ns-allow-1.0.0 "$token # gitleaks:allow"
rc=0
run_step tarball.sh "$g" "$work/log" GITHUB_WORKSPACE="$g" TARBALL="$work/ns-allow-1.0.0.tar.gz" || rc=$?
expect "tarball: an inline gitleaks:allow comment does not apply" leak "$work/log"
tarball ns-leak-1.0.0 "$token"
rc=0
run_step tarball.sh "$g" "$work/log" GITHUB_WORKSPACE="$g" TARBALL="$work/ns-leak-1.0.0.tar.gz" || rc=$?
expect "tarball: a token in the collection is found" leak "$work/log"
grep -qF "$rule in ./roles/a/defaults/main.yml:1" "$work/log" || grep -qF "$rule in roles/a/defaults/main.yml:1" "$work/log" \
  || fail "tarball: finding names the file inside the collection"

# Molecule JUnit report, also base64-encoded as a verifier could print it.
mkdir -p "$work/junit"
report() { # report <content>
  printf '<testsuite tests="1"><testcase classname="t" name="n"><system-out>%s</system-out></testcase></testsuite>\n' "$1" \
    > "$work/junit/junit-molecule-a-default.xml"
}
report "ok"
rc=0
run_step report.sh "$g" "$work/log" GITHUB_WORKSPACE="$g" JUNIT_FILE="$work/junit/junit-molecule-a-default.xml" || rc=$?
expect "report: a clean report passes" pass "$work/log"
report "OP_SERVICE_ACCOUNT_TOKEN=$token"
rc=0
run_step report.sh "$g" "$work/log" GITHUB_WORKSPACE="$g" JUNIT_FILE="$work/junit/junit-molecule-a-default.xml" || rc=$?
expect "report: a token in the report is found" leak "$work/log"
report "$(printf 'token: %s' "$token" | base64 | tr -d '\n')"
rc=0
run_step report.sh "$g" "$work/log" GITHUB_WORKSPACE="$g" JUNIT_FILE="$work/junit/junit-molecule-a-default.xml" || rc=$?
expect "report: a base64-encoded token is found" leak "$work/log"
rc=0
run_step report.sh "$g" "$work/log" GITHUB_WORKSPACE="$g" JUNIT_FILE="$work/junit/missing.xml" || rc=$?
expect "report: no report passes" pass "$work/log"

if [[ $failures -gt 0 ]]; then
  echo "$failures test(s) failed"
  exit 1
fi
echo "All secret scan tests passed"
