#!/usr/bin/env bash
# Runs the step of ci-alert.yml that closes the alert issue against a stub `gh`, and checks that
# failed auto-merge runs are watched:
# `.github/scripts/ci-alert-close_test.sh`.
set -euo pipefail
cd "$(dirname "$0")/../.."

fails=0
fail() { echo "FAIL: $1"; fails=$((fails + 1)); }
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

step='.jobs.alert.steps[] | select(.name == "Close alert issue once main is green")'
workflow=.github/workflows/ci-alert.yml

# shellcheck disable=SC2016 # GitHub expressions, matched literally
{
  [ "$(yq -r "$step | .env.RUN_EVENT" "$workflow")" = '${{ github.event.workflow_run.event }}' ] ||
    fail "RUN_EVENT does not come from the triggering run"
  script=$(yq -r "$step | .run" "$workflow")
  # GitHub substitutes this expression before bash sees the script.
  script=${script//'${{ github.repository }}'/example/tap}
}

cat >"$tmp/gh" <<'STUB'
#!/bin/sh
case "$1 $2" in
  "api repos/example/tap/commits/main") echo head-sha ;;
  "issue view") echo OPEN ;;
  "issue close") echo "$3" >>"$CLOSE_LOG" ;;
  *) echo "unexpected gh call: $*" >&2; exit 1 ;;
esac
STUB
chmod +x "$tmp/gh"

check() { # event run-sha expected-closed-issue
  : >"$tmp/closed"
  PATH="$tmp:$PATH" CLOSE_LOG="$tmp/closed" EXISTING=7 WORKFLOW="brew bump" \
    RUN_URL=https://example.invalid/run RUN_EVENT="$1" RUN_SHA="$2" \
    bash -c "$script" || fail "$1 run of $2: close step exited non-zero"
  [ "$(cat "$tmp/closed")" = "$3" ] ||
    fail "$1 run of $2: expected closed issue \"$3\", got \"$(cat "$tmp/closed")\""
}

check schedule old-sha 7
check push old-sha ""
check push head-sha 7

# A failed bump auto-merge must raise an alert.
merge=$(yq -r .name .github/workflows/auto-merge-bumps.yml)
[ "$(MERGE="$merge" yq -r '.on.workflow_run.workflows | contains([strenv(MERGE)])' "$workflow")" = true ] ||
  fail "$merge is not watched"
# Its runs arrive as workflow_run events. A green one handles a different PR, so it must not reach
# the close step.
condition=$(yq -r .jobs.alert.if "$workflow" | tr -s '[:space:]' ' ')
clause="(github.event.workflow_run.event == 'workflow_run' && github.event.workflow_run.name == '$merge' && github.event.workflow_run.conclusion != 'success')"
[[ "$condition" == *"$clause"* ]] || fail "$merge failures are filtered out, or green runs are let through"

[ "$fails" -eq 0 ] && echo "ci-alert-close: all checks passed"
exit "$fails"
