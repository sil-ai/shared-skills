#!/usr/bin/env bash
# Review the committed changes on the current branch with a model from another family.
# Usage: second-opinion.sh <base ref>, e.g. second-opinion.sh origin/main
# Prints the findings, then a cost line. Exits 3, saying why on stderr, when no review could be made.
set -euo pipefail

model=z-ai/glm-5.3-flash

unavailable() { echo "second opinion unavailable: $1" >&2; exit 3; }

command -v opencode >/dev/null || unavailable "opencode isn't installed (https://opencode.ai)"
[ -n "${OPENROUTER_API_KEY:-}" ] || opencode auth list 2>/dev/null | grep -qi openrouter ||
  unavailable "no OpenRouter key: run 'opencode auth login openrouter'"

repo=$(git rev-parse --show-toplevel)
head=$(git rev-parse HEAD)
base=$(git merge-base "$1" HEAD)

# The model reads a clone, so it sees committed files only: never .env or anything else untracked.
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
git clone -q --no-checkout "$repo" "$work/repo"
cd "$work/repo"
git branch -q review-base "$base"
git checkout -q -b review-head "$head"

# Passed as OPENCODE_CONFIG_CONTENT, which a repo's own opencode.json can't override.
config=$(cat <<JSON
{
  "share": "disabled",
  "autoupdate": false,
  "permission": {
    "edit": "deny", "webfetch": "deny", "websearch": "deny", "task": "deny", "external_directory": "deny",
    "bash": {
      "*": "deny",
      "git diff*": "allow", "git log*": "allow", "git show*": "allow", "git status*": "allow",
      "git grep*": "allow", "git blame*": "allow", "git ls-files*": "allow",
      "grep *": "allow", "rg *": "allow", "ls*": "allow", "cat *": "allow", "head *": "allow", "tail *": "allow", "wc *": "allow"
    }
  },
  "provider": {"openrouter": {"models": {"$model": {"options": {"provider": {"zdr": true, "data_collection": "deny"}}}}}}
}
JSON
)

prompt='You are a second-opinion code reviewer. Another reviewer has already checked this change, so look for what they would miss.

Review the changes on the current branch against `review-base` (`git diff review-base...HEAD`). Open the surrounding code and the callers, not just the diff.

Report only real problems the change introduces: bugs, wrong behaviour, security issues, broken edge cases, config paths the change forgets. No style comments and no praise. Verify each one against the code before you report it.

For each finding give: severity (critical / warning / nit), file:line, what goes wrong and in which case, and the fix. Output a numbered list, or "No findings".

Only read-only git commands, grep/rg, ls, cat, head, tail and wc are permitted. Run one plain command at a time. Use your file-reading tools to open files. Finish with the full list of findings as your last message.'

OPENCODE_CONFIG_CONTENT=$config timeout 1200 opencode run --standalone -m "openrouter/$model" --format json "$prompt" \
  >"$work/events" 2>"$work/err" </dev/null || status=$?

findings=$(jq -rs '[.[] | select(.type == "text") | .part.text] | last // empty' "$work/events")
if [ "${status:-0}" -ne 0 ] || [ -z "$findings" ]; then
  [ "${status:-0}" -ne 124 ] || unavailable "timed out after 20 minutes"
  unavailable "$(jq -rs '[.[] | select(.type == "error") | .error.message // .error] | last // "no findings returned"' "$work/events") $(tail -n 3 "$work/err")"
fi

echo "$findings"
jq -rs --arg model "$model" '"\n" + $model + ", $" + ([.[] | select(.type == "step_finish") | .part.cost // 0] | add * 1000 | round / 1000 | tostring)' "$work/events"
