#!/usr/bin/env bash
#
# Whether a pull request changes nothing but prose, so that CI can leave out
# the jobs prose cannot affect. Prints `true` or `false`.
#
#   scripts/ci-docs-only.sh
#
# Run on the merge commit GitHub checks out for a pull request, with its first
# parent, the base branch, fetched. Anything else prints `false`, and so does
# a path that is not listed here: nothing builds, tests or reads the files
# that are. `bench/` is not listed, because tests and the status job check
# its Markdown.

set -euo pipefail

if ! git rev-parse --quiet --verify 'HEAD^2' >/dev/null; then
  echo "ci-docs-only.sh: HEAD is not a merge commit" >&2
  echo false
  exit
fi
# Without renames a file moved into `docs/` is also one deleted elsewhere.
changed="$(git diff --name-only --no-renames 'HEAD^1' HEAD)"
echo "$changed" >&2
if [[ -z "$changed" ]] \
  || grep -qvE '^(docs/.+\.md|README\.md|CHANGELOG\.md|CLAUDE\.md)$' <<< "$changed"; then
  echo false
else
  echo true
fi
