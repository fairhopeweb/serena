#!/usr/bin/env bash
# Show paths only. Never repeat a credential in an Actions log.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
export LC_ALL=C
pattern='(github[_]pat_[a-zA-Z0-9_]{50,}|gh[pousr]_[a-zA-Z0-9]{35,}|-----BEGIN ([A-Z0-9 ]+ )?PRIVATE KEY-----)'
pattern+='|swift[-]cloud/|vercel[-]internal[-]|/var/folders/|[.][.]/hub/|Integration/HubMigrationProof'
if git grep -IlE "$pattern" -- . ':!scripts/check-public-surface.sh'; then
  echo "Review the flagged private references or credentials." >&2
  exit 1
else
  status=$?
  [[ $status == 1 ]] || exit "$status"
fi
if git grep -IhEo '/Users/[a-zA-Z0-9._-]+/' -- . | grep -Fvx '/Users/example/' >/dev/null; then
  echo "Use /Users/example/ for home path fixtures." >&2
  exit 1
fi
