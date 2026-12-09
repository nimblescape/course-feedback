#!/usr/bin/env bash
# The nightly safety net of the feedback, run once in the starter (the course
# repository that a class was created from) instead of once in every student
# fork: checks each fork with the rule of the nightly run (select.sh missing)
# and starts the feedback workflow (mode missing) only in the forks where an
# assignment's feedback is missing or outdated.
#
# Why: GitHub bills every job as at least one full minute. A nightly job in
# each fork costs one minute per fork and night, although it finds nothing to
# do on most nights. This script costs one job per class and night, and a fork
# run only where there is work.
#
# Usage: forks.sh   (from the root of the starter's checkout, full history)
#
# Environment:
#   GH_TOKEN          token that reads the forks and starts workflows in them
#                     (secret TEMPLATE_SYNC_TOKEN of the course workflow)
#   FEEDBACK_CENTRAL  the feedback program (default .feedback)
#   FEEDBACK_CONFIG   the central config.yml
#   FEEDBACK_CS       the command of the course module (set below like run.sh)
#   FEEDBACK_WORKFLOW the workflow file to start in the forks (default: the file
#                     of this run, from GITHUB_WORKFLOW_REF, else feedback.yml)
# For the tests:
#   FEEDBACK_FORKS     a file with "<owner/name> <default branch>" per line
#                      instead of the forks of GITHUB_REPOSITORY
#   FEEDBACK_FORK_URL  printf pattern of the git URL of a fork
#                      (default https://github.com/%s.git)
#   FEEDBACK_DISPATCH  a command that gets "<fork> <branch> <workflow>" instead
#                      of the API call that starts the workflow

set -euo pipefail

export TZ=Europe/Vienna
export FEEDBACK_CENTRAL="${FEEDBACK_CENTRAL:-.feedback}"
export FEEDBACK_CONFIG="${FEEDBACK_CONFIG:-$FEEDBACK_CENTRAL/config.yml}"
FORK_URL="${FEEDBACK_FORK_URL:-https://github.com/%s.git}"
WORKFLOW="${FEEDBACK_WORKFLOW:-}"
if [ -z "$WORKFLOW" ]; then
  WORKFLOW_PATH="${GITHUB_WORKFLOW_REF:-feedback.yml}"
  WORKFLOW_PATH="${WORKFLOW_PATH%@*}"
  WORKFLOW="${WORKFLOW_PATH##*/}"
fi

if [ ! -f .course/course.yml ]; then
  echo "::error::.course/course.yml is missing: the course is not in the format of the course module (cs format)."
  exit 1
fi
python3 -c 'import yaml' 2>/dev/null || sudo apt-get install -y -qq python3-yaml >/dev/null

# The command of the course module, as run.sh starts it
if [ -z "${FEEDBACK_CS:-}" ]; then
  CS_VERSION=$(python3 -c 'import sys, yaml; print(yaml.safe_load(open(sys.argv[1]))["versions"]["course"])' "$FEEDBACK_CONFIG")
  if [[ "$CS_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-+].*)?$ ]]; then
    export FEEDBACK_CS="npx -y @nimblescape/course@$CS_VERSION"
  else
    CS_SOURCE="${RUNNER_TEMP:-$(mktemp -d)}/feedback-tools/course-vscode"
    rm -rf "$CS_SOURCE"
    mkdir -p "$CS_SOURCE"
    git -C "$CS_SOURCE" init --quiet
    git -C "$CS_SOURCE" fetch --quiet --depth 1 https://github.com/nimblescape/course-vscode.git "$CS_VERSION"
    git -C "$CS_SOURCE" checkout --quiet FETCH_HEAD
    (cd "$CS_SOURCE" && npm ci --ignore-scripts --no-audit --no-fund --loglevel=error && node esbuild.mjs --production > /dev/null)
    export FEEDBACK_CS="node $CS_SOURCE/cli/dist/cs.js"
  fi
fi
echo "Course module: $($FEEDBACK_CS --version)"

# The token is only given to git fetch and to the API calls, never to the
# course module or the scripts that read the student work.
TOKEN="${GH_TOKEN:-}"
unset GH_TOKEN GITHUB_TOKEN
untrusted() { env -u GH_TOKEN -u GITHUB_TOKEN "$@"; }
api() { GH_TOKEN="$TOKEN" gh api "$@"; }
fetch() { # <url> <refspec>
  if [ -n "$TOKEN" ]; then
    git -c "http.https://github.com/.extraheader=AUTHORIZATION: basic $(printf 'x-access-token:%s' "$TOKEN" | base64 -w0)" \
      fetch --quiet --no-tags --force "$1" "$2"
  else
    git fetch --quiet --no-tags --force "$1" "$2"
  fi
}

COURSE=$(untrusted python3 "$FEEDBACK_CENTRAL/scripts/feedback.py" course course)
ENABLED=$(untrusted python3 "$FEEDBACK_CENTRAL/scripts/feedback.py" setting enabled)
echo "Course: $COURSE · workflow of the forks: $WORKFLOW"
if [ "$ENABLED" != "true" ]; then
  echo "Feedback is switched off in config.yml."
  exit 0
fi

if [ -n "${FEEDBACK_FORKS:-}" ]; then
  FORKS=$(cat "$FEEDBACK_FORKS")
else
  if [ -z "$TOKEN" ]; then
    echo "::error::No token for the forks: the course workflow passes the secret TEMPLATE_SYNC_TOKEN as input token."
    exit 1
  fi
  FORKS=$(api --paginate "repos/${GITHUB_REPOSITORY}/forks?per_page=100" \
    --jq '.[] | select(.archived | not) | "\(.full_name) \(.default_branch)"')
fi
if [ -z "$FORKS" ]; then
  echo "${GITHUB_REPOSITORY:-This repository} has no forks."
  exit 0
fi

# Each fork's branch into the starter's repository: the forks share its
# history, so each fetch only transfers the student's commits. The commands in
# the loops read /dev/null, so that none of them reads the list of forks.
FAILED=""
declare -A REF=()
while read -r fork branch; do
  [ -n "$fork" ] || continue
  # shellcheck disable=SC2059
  if fetch "$(printf "$FORK_URL" "$fork")" "+refs/heads/${branch}:refs/forks/${fork}" < /dev/null; then
    REF[$fork]="refs/forks/${fork}"
  else
    echo "::warning::${fork}: cannot fetch ${branch}."
    FAILED+="${fork}"$'\n'
  fi
done <<< "$FORKS"

# Back to the branch (or commit) of the checkout at the end
START=$(git symbolic-ref --quiet --short HEAD || git rev-parse HEAD)
# The starter's commit is the class repository for the rule of the student work:
# a file that a fork's own commit added counts as work (has-implementation.sh)
FEEDBACK_UPSTREAM=$(git rev-parse HEAD)
export FEEDBACK_UPSTREAM
DISPATCHED=0
SUMMARY="| Fork | Missing or outdated feedback |"$'\n'"| --- | --- |"$'\n'
while read -r fork branch; do
  [ -n "$fork" ] && [ -n "${REF[$fork]:-}" ] || continue
  git checkout --quiet --force --detach "${REF[$fork]}"
  if ! ASSIGNMENTS=$(untrusted bash "$FEEDBACK_CENTRAL/scripts/select.sh" missing < /dev/null); then
    echo "::warning::${fork}: the assignments cannot be read."
    FAILED+="${fork}"$'\n'
    continue
  fi
  if [ -z "$ASSIGNMENTS" ]; then
    echo "${fork}: up to date."
    continue
  fi
  echo "${fork}: $(grep -c . <<< "$ASSIGNMENTS") assignment(s): $(paste -sd ' ' - <<< "$ASSIGNMENTS")"
  SUMMARY+="| \`${fork}\` | $(echo "$ASSIGNMENTS" | sed 's/.*/`&`/' | paste -sd ' ' -) |"$'\n'
  if [ -n "${FEEDBACK_DISPATCH:-}" ]; then
    started=$($FEEDBACK_DISPATCH "$fork" "$branch" "$WORKFLOW" < /dev/null 2>&1) && ok=true || ok=false
  else
    started=$(api -X POST "repos/${fork}/actions/workflows/${WORKFLOW}/dispatches" \
      -f ref="$branch" -f "inputs[mode]=missing" < /dev/null 2>&1) && ok=true || ok=false
  fi
  if [ "$ok" = true ]; then
    DISPATCHED=$((DISPATCHED + 1))
    echo "  started ${WORKFLOW} (mode missing) on ${branch}"
  else
    echo "::warning::${fork}: cannot start ${WORKFLOW}: ${started}"
    FAILED+="${fork}"$'\n'
  fi
done <<< "$FORKS"
git checkout --quiet --force "$START"

{
  echo "### Nightly feedback check of the forks · course \`$COURSE\`"
  echo
  echo "Feedback started in ${DISPATCHED} of $(grep -c . <<< "$FORKS") forks."
  if [ "$DISPATCHED" -gt 0 ]; then
    echo
    printf '%s' "$SUMMARY"
  fi
  [ -z "$FAILED" ] || printf '\n❌ Not checked or not started:\n%s\n' "$(sed 's/^/- `/; s/$/`/' <<< "${FAILED%$'\n'}")"
} >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
echo "Feedback started in ${DISPATCHED} fork(s)."

if [ -n "$FAILED" ]; then
  echo "::error::These forks were not checked or their feedback was not started; the next night tries again:"
  printf '%s' "$FAILED"
  exit 1
fi
