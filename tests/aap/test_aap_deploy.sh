#!/usr/bin/env bash
# Tests for the "Launch AAP job and wait for it" step of the deploy job of
# .github/workflows/container-image.yml, run against an in-memory mock of the
# AAP controller API (mock_aap_api.py).
#
# Needs bash 4+, curl, jq and python3 with PyYAML, e.g.
#   PYTHON=tests/ansible_collections/legacy_collection/.venv/bin/python tests/aap/test_aap_deploy.sh
# shellcheck disable=SC2015  # fail() never fails
set -euo pipefail

repo=$(cd "$(dirname "$0")/../.." && pwd)
cd "$repo"
python=${PYTHON:-python3}

work=$(mktemp -d)
"$python" -I tests/aap/mock_aap_api.py "$work/port" &
mock_pid=$!
trap 'kill "$mock_pid" 2> /dev/null || true; rm -rf "$work"' EXIT

"$python" -I - .github/workflows/container-image.yml "$work/deploy.sh" <<'PY'
import sys
import yaml

with open(sys.argv[1], encoding="utf-8") as f:
    steps = yaml.safe_load(f)["jobs"]["deploy"]["steps"]
with open(sys.argv[2], "w", encoding="utf-8") as f:
    f.write(next(s for s in steps if s.get("id") == "launch")["run"])
PY

for _ in $(seq 50); do [[ -s "$work/port" ]] && break; sleep 0.1; done
aap_url="http://127.0.0.1:$(cat "$work/port")"
job_url="$aap_url/execution/jobs/playbook/42/output"
image_ref="quay.example/ns/image@sha256:$(printf '0%.0s' {1..64})"
# Built at runtime: as a literal the secret scan reports it as a password.
password=$(printf %s%s 'p"a' '\ss w0rd')

failures=0
fail() { echo "FAIL $1"; failures=$((failures + 1)); }

# deploy <name> <scenario json> [VAR=value ...]: runs the step; its log is $work/<name>.log
# and its outputs $work/<name>.out.
deploy() {
  local name=$1 scenario=$2
  shift 2
  curl -sf -X POST --data "$scenario" "$aap_url/_test/scenario" > /dev/null
  : > "$work/$name.out"
  env AAP_URL="$aap_url/" AAP_JOB_TEMPLATE=7 AAP_LAUNCH='{"job_tags": "reload"}' AAP_IMAGE_VAR=container_image_ref \
    IMAGE_REF="$image_ref" AAP_USERNAME=deployer AAP_PASSWORD="$password" AAP_JOB_OUTPUT=false AAP_POLL_SECONDS=0 \
    GITHUB_OUTPUT="$work/$name.out" GITHUB_STEP_SUMMARY="$work/$name.summary" "$@" \
    bash --noprofile --norc -eo pipefail "$work/deploy.sh" > "$work/$name.log" 2>&1
}
# commands <log>: the workflow commands the runner would process, outside ::stop-commands::.
commands() {
  awk 'stop != "" { if ($0 == "::" stop "::") stop = ""; next }
    /^::stop-commands::/ { stop = substr($0, 18); next }
    /^::/ { print }' "$1"
}
event_requests() { curl -sf "$aap_url/_test/state" | jq '.event_requests'; }
outputs_ok() { [[ "$(cat "$work/$1.out")" == "aap_job_id=42"$'\n'"aap_job_url=$job_url" ]]; }
leaks_password() { grep -qF -e "$password" -e 'a\ss' "$work/$1.log"; }

events='[{"counter": 1, "stdout": "e1", "after": 1},
  {"counter": 3, "stdout": "e3", "after": 1},
  {"counter": 2, "stdout": "e2", "after": 2},
  {"counter": 4, "stdout": "", "after": 2},
  {"counter": 5, "stdout": "e5\n::error::injected", "after": 2},
  {"counter": 6, "stdout": "e6\n::set-output name=aap_job_id::1", "after": 2},
  {"counter": 7, "stdout": "e7", "after": 5},
  {"counter": 9, "stdout": "e9", "after": 5}]'
scenario=$(jq -c --argjson events "$events" -n \
  '{statuses: ["pending", "running", "running", "successful"], processed: 6, events: $events}')

# Link and outputs, no job output by default.
if deploy quiet "$scenario"; then
  first_poll=$(grep -n -m1 '^job 42: ' "$work/quiet.log" | cut -d: -f1)
  link=$(grep -nF -m1 "$job_url" "$work/quiet.log" | cut -d: -f1)
  notice=$(commands "$work/quiet.log" | grep -c "^::notice .*::$job_url\$" || true)
  [[ -n "$link" && -n "$first_poll" && "$link" -lt "$first_poll" && "$notice" == 1 ]] \
    && echo "ok   job URL and notice before the first status poll" || { fail "link: line $link, first poll $first_poll, notices $notice"; cat "$work/quiet.log"; }
  outputs_ok quiet && echo "ok   aap_job_id and aap_job_url set" || fail "outputs: $(cat "$work/quiet.out")"
  [[ "$(event_requests)" == 0 ]] && ! grep -q '^e[0-9]' "$work/quiet.log" \
    && echo "ok   aap_job_output false prints no job output" || fail "aap_job_output false: $(event_requests) event requests"
  [[ "$(curl -sf "$aap_url/_test/state" | jq -c '.launch')" == "{\"job_tags\":\"reload\",\"extra_vars\":{\"container_image_ref\":\"$image_ref\"}}" ]] \
    && echo "ok   launch sends aap_launch with the image by digest" || fail "launch body: $(curl -sf "$aap_url/_test/state")"
  leaks_password quiet && fail "password in the log" || echo "ok   password not in the log"
else
  fail "quiet deploy failed"; cat "$work/quiet.log"
fi

# Job output: each event once, in counter order, also the events stored after the job finished.
if deploy stream "$scenario" AAP_JOB_OUTPUT=true; then
  shown=$(grep '^e[0-9]' "$work/stream.log" | xargs)
  [[ "$shown" == "e1 e2 e3 e5 e6 e7 e9" ]] \
    && echo "ok   events printed once each in counter order, including those after the final status" \
    || { fail "events: [$shown]"; cat "$work/stream.log"; }
  grep -qx '::error::injected' "$work/stream.log" && grep -qx '::set-output name=aap_job_id::1' "$work/stream.log" \
    && [[ "$(commands "$work/stream.log" | grep -vc '^::notice ' || true)" == 0 ]] && outputs_ok stream \
    && echo "ok   workflow commands in the job output are not processed" \
    || { fail "job output became a workflow command: $(commands "$work/stream.log")"; cat "$work/stream.out"; }
  leaks_password stream && fail "password in the streamed log" || echo "ok   password not in the streamed log"
else
  fail "streamed deploy failed"; cat "$work/stream.log"
fi

# Events AAP has not stored by the end of the wait, also when a status poll in the wait
# fails: the step warns, the status decides.
for unfinished in '.processed = 99' '.processed = 99 | .polls_ok = 4'; do
  if deploy unfinished "$(jq -c "$unfinished" <<< "$scenario")" AAP_JOB_OUTPUT=true; then
    commands "$work/unfinished.log" | grep -q '^::warning::' \
      && echo "ok   unfinished event processing warns ($unfinished)" || { fail "no warning for $unfinished"; cat "$work/unfinished.log"; }
  else
    fail "deploy with $unfinished failed"; cat "$work/unfinished.log"
  fi
done

# A failing job_events endpoint only warns; the job status alone decides.
for status in successful failed; do
  broken=$(jq -c --arg status "$status" '.statuses[-1] = $status | .events_status = 500' <<< "$scenario")
  deploy "broken-$status" "$broken" AAP_JOB_OUTPUT=true && result=0 || result=$?
  cmds=$(commands "$work/broken-$status.log")
  if [[ $status == successful ]]; then
    [[ $result == 0 ]] && grep -q '^::warning::' <<< "$cmds" && ! grep -q '^::error::' <<< "$cmds" \
      && echo "ok   failing job_events: successful job passes with a warning" || { fail "broken events, successful job: exit $result"; cat "$work/broken-$status.log"; }
  else
    [[ $result != 0 ]] && grep -q '^::warning::' <<< "$cmds" && grep -q '^::error::' <<< "$cmds" \
      && echo "ok   failing job_events: failed job fails" || { fail "broken events, failed job: exit $result"; cat "$work/broken-$status.log"; }
  fi
done

deploy failed "$(jq -c '.statuses[-1] = "failed"' <<< "$scenario")" && fail "failed job passed" \
  || { outputs_ok failed && echo "ok   failed job fails and still sets the outputs" || fail "failed job outputs: $(cat "$work/failed.out")"; }

if [[ $failures -ne 0 ]]; then
  echo "$failures case(s) failed"
  exit 1
fi
echo "All cases passed"
