#!/usr/bin/env bash
# Prints the assignment folders (relative to 20-assignments/) that contain
# student work, i.e. whose workspace/ folder differs from the version the
# template added (changed or new files).
#
# Usage: has-implementation.sh [assignment ...]
#
# With assignment arguments, only these assignments are checked. Whether the
# feedback of an assignment is missing or outdated decides
# `scripts/feedback.py outdated`.
#
# Environment: FEEDBACK_UPSTREAM (optional), a commit of the class repository
# (in a student fork: its parent, fetched by the action; in the starter:
# forks.sh passes its own commit). With it, a file that a commit outside the
# class repository added counts as work even if it never changed: for example
# a file that the student created and committed once, or work that was moved
# into workspace/ with its history. Without it, every commit that added a file
# counts as the template's, and only a later change is work.

set -euo pipefail

UPSTREAM=""
if [ -n "${FEEDBACK_UPSTREAM:-}" ]; then
  UPSTREAM=$(git rev-parse --verify --quiet "${FEEDBACK_UPSTREAM}^{commit}" || true)
fi

workspace_changed_since_template() {
  local dir="$1"
  # new files that the template did not ship
  if [ -n "$(git ls-files --others --exclude-standard -- "$dir")" ]; then
    return 0
  fi
  local file added
  while IFS= read -r file; do
    added=$(git log --diff-filter=A --format=%H -- "$file" | tail -n 1)
    [ -n "$added" ] || return 0
    # added by a commit that is not in the class repository: the student's
    if [ -n "$UPSTREAM" ] && ! git merge-base --is-ancestor "$added" "$UPSTREAM"; then
      return 0
    fi
    if ! git diff --quiet "$added" HEAD -- "$file"; then
      return 0
    fi
  done < <(git ls-files -- "$dir")
  return 1
}

check() {
  local assignment_path="$1"
  [ -f "$assignment_path/README.md" ] && [ -d "$assignment_path/workspace" ] || return 0
  if workspace_changed_since_template "$assignment_path/workspace"; then
    echo "${assignment_path#20-assignments/}"
  fi
}

if [ "$#" -gt 0 ]; then
  for assignment in "$@"; do
    check "20-assignments/$assignment"
  done
else
  while IFS= read -r -d '' readme_path; do
    check "$(dirname "$readme_path")"
  done < <(find 20-assignments -mindepth 3 -maxdepth 3 -type f -name README.md -print0 | sort -z)
fi
