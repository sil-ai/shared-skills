#!/usr/bin/env bash
# Review the committed changes on the current branch with a model from another family.
# Usage: second-opinion.sh <base ref>, e.g. second-opinion.sh origin/main
# Prints the findings, then a cost line. Exits 3, saying why on stderr, when no review could be made.
set -uo pipefail

model=z-ai/glm-5.3-flash

unavailable() { echo "second opinion unavailable: $1" >&2; exit 3; }

for needed in git jq timeout opencode; do
  command -v "$needed" >/dev/null || unavailable "$needed isn't installed"
done
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# opencode runs the plugins and programs a repo's settings name, even for this, so never start it in the PR's checkout.
signed_in=$(cd "$work" && opencode auth list 2>/dev/null)
[ -n "${OPENROUTER_API_KEY:-}" ] || grep -qi openrouter <<<"$signed_in" ||
  unavailable "no OpenRouter key: run 'opencode auth login openrouter'"

repo=$(git rev-parse --show-toplevel) || unavailable "not in a git repository"
head=$(git rev-parse HEAD)
base=$(git merge-base "${1:-}" HEAD) || unavailable "no common commit with base '${1:-}'"
git diff --quiet "$base" "$head" && unavailable "no committed changes since '$1'"

# The model reads a clone: committed files only, never .env, and a symlink is a text file that can't lead out of it.
# The repo's own opencode settings are removed for the reason above.
git clone -q -c core.symlinks=false --no-checkout "$repo" "$work/repo" && cd "$work/repo" && git checkout -q --detach "$head" &&
  rm -rf opencode.json opencode.jsonc .opencode .review && mkdir .review &&
  git log --stat "$base..$head" >.review/commits.txt && git diff "$base" "$head" >.review/changes.diff ||
  unavailable "couldn't prepare a copy of the repo"

# No shell: "read-only" commands can still write files and run programs (git diff --output, rg --pre).
# OPENCODE_CONFIG_CONTENT takes precedence over every other config.
config=$(jq -n --arg model "$model" '{
  share: "disabled",
  autoupdate: false,
  small_model: "openrouter/\($model)",
  permission: {"*": "deny", read: "allow", grep: "allow", glob: "allow", list: "allow"},
  provider: {openrouter: {models: {($model): {options: {provider: {zdr: true, data_collection: "deny"}}}}}}
}')

prompt='You are a second-opinion code reviewer. Another reviewer has already checked this change, so look for what they would miss.

The change is in `.review/changes.diff`, and its commits are in `.review/commits.txt`. The repo around you is the code with the change applied. Read the whole diff, then open the surrounding code and the callers. You can read and search files, but there is no shell.

Report only real problems the change introduces: bugs, wrong behaviour, security issues, broken edge cases, config paths the change forgets. No style comments and no praise. Verify each one against the code before you report it.

For each finding give: severity (critical / warning / nit), file:line, what goes wrong and in which case, and the fix. Output a numbered list, or "No findings". Finish with the full list of findings as your last message.'

OPENCODE_CONFIG_CONTENT=$config timeout 1200 opencode run --standalone --archived --title "Second opinion" \
  -m "openrouter/$model" --format json "$prompt" >"$work/output" 2>"$work/errors" </dev/null
status=$?
[ "$status" -ne 124 ] || unavailable "timed out after 20 minutes"

jq -cR 'fromjson? | objects' "$work/output" >"$work/events"
error=$(jq -rs '[.[] | select(.type == "error") | .error.message // .error] | last // empty' "$work/events")
findings=$(jq -rs '[.[] | select(.type == "text") | .part.text] | last // empty' "$work/events")
[ "$status" -eq 0 ] && [ -z "$error" ] && [ -n "$findings" ] ||
  unavailable "${error:-opencode exited $status with no findings. $(tail -n 3 "$work/errors")}"

echo "$findings"
jq -rs --arg model "$model" '"\n\($model), $\([.[] | select(.type == "step_finish") | .part.cost // 0] | (add // 0) * 1000 | round / 1000)"' "$work/events"
