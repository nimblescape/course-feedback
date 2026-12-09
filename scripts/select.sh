#!/usr/bin/env bash
# Prints the assignments (folders relative to 20-assignments/) that a feedback
# run of the given mode processes, one per line, before max_assignments_per_run
# cuts the list. scripts/run.sh uses it in the student repository, and
# scripts/forks.sh uses it in the starter for each fork, so both apply exactly
# the same rule.
#
# Usage: select.sh changed|missing|all
#
#   changed  assignments whose workspace changed between BEFORE and SHA, then
#            every other one whose feedback is missing or outdated (push)
#   missing  assignments with student work whose FEEDBACK.md is missing or
#            older than the work (nightly)
#   all      every assignment with student work (manual run)
#
# An assignment whose README has no requirements checklist is never selected:
# the feedback judges the requirements, so it has nothing to judge (a notice
# names it on stderr).
#
# Runs from the root of the course checkout. Environment: FEEDBACK_CENTRAL (the
# feedback program, default .feedback), FEEDBACK_CS (the command of the course
# module, see run.sh), BEFORE and SHA (mode changed), FEEDBACK_UPSTREAM (a
# commit of the class repository, optional, see has-implementation.sh).

set -euo pipefail

MODE="${1:-changed}"
CENTRAL="${FEEDBACK_CENTRAL:-.feedback}"

outdated() { python3 "$CENTRAL/scripts/feedback.py" outdated "$@"; }
with_work() { bash "$CENTRAL/scripts/has-implementation.sh" "$@"; }

select_assignments() {
  case "$MODE" in
    changed)
      BASE="${BEFORE:-}"
      # New branch, or a force push whose old commit is gone: compare with the parent
      if [ -z "$BASE" ] || ! git cat-file -e "$BASE^{commit}" 2>/dev/null; then
        BASE=$(git rev-parse HEAD^ 2>/dev/null || git rev-parse HEAD)
      fi
      # Everything between 20-assignments/ and /workspace/ is the assignment folder
      CHANGED=$(git diff --name-only "$BASE" "${SHA:-HEAD}" \
        | sed -n 's|^20-assignments/\(.*\)/workspace/.*|\1|p' | sort -u)
      # The pushed assignments first, then the others with outdated feedback
      # shellcheck disable=SC2086
      CANDIDATES=$({
        [ -z "$CHANGED" ] || with_work $CHANGED
        with_work
      } | awk '!seen[$0]++')
      # shellcheck disable=SC2086
      [ -z "$CANDIDATES" ] || outdated $CANDIDATES
      ;;
    missing)
      CANDIDATES=$(with_work)
      # shellcheck disable=SC2086
      [ -z "$CANDIDATES" ] || outdated $CANDIDATES
      ;;
    all) with_work ;;
    *)
      echo "::error::Unknown mode '$MODE' (changed, missing or all)." >&2
      exit 1
      ;;
  esac
}

SELECTED=$(select_assignments)
# shellcheck disable=SC2086
[ -z "$SELECTED" ] || python3 "$CENTRAL/scripts/feedback.py" with-checklist $SELECTED
