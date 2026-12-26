#!/bin/bash
# Puts the signing secrets behind GitHub environments, so a workflow on an arbitrary branch or tag cannot read them.
# Safe to run again: it only creates or updates. Needs `gh` (repository admin) and `op` (1Password) signed in.
#
#   signing          release.yml and the nightly from main. Usable only from main and v* tags.
#   signing-branch   a nightly of any other branch. Usable only from main's workflow file, after a reviewer (you) approves.
#   release tags     a tag ruleset: only repository admins can create, move or delete v* tags.
#
# Usage: scripts/setup-signing.sh                         create or update everything above
#        scripts/setup-signing.sh --remove-repo-secrets   also delete the repository-level copies, which any branch can read
set -euo pipefail
repo="${SAYSO_REPO:-hacker1db/SaySo}"
item="${SAYSO_SIGNING_ITEM:-op://usk2ng4p3hd72kvibda6jjdgkq/kbuhhzhfvehep3fgd3g45u3qre}"   # 1Password: CI/CD vault, "Apple Developer ID signing"
secrets=(MACOS_CERT_P12 MACOS_CERT_PASSWORD APPLE_ID APPLE_TEAM_ID APPLE_APP_PASSWORD)
remove=false
case "${1:-}" in "") ;; --remove-repo-secrets) remove=true ;; *) echo "usage: $0 [--remove-repo-secrets]" >&2; exit 2 ;; esac

# Read every secret before changing anything, so a locked 1Password stops here.
for name in "${secrets[@]}"; do
  [[ -n "$(op read "$item/$name")" ]] || { echo "$name is empty in 1Password" >&2; exit 1; }
done

environment() {   # name, reviewers as JSON, then the allowed refs as type:pattern
  local name="$1" reviewers="$2" ref; shift 2
  gh api -X PUT "repos/$repo/environments/$name" --input - >/dev/null <<JSON
{"reviewers": $reviewers, "deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true}}
JSON
  local policies="repos/$repo/environments/$name/deployment-branch-policies"
  for ref in "$@"; do
    gh api "$policies" --jq '.branch_policies[] | "\(.type):\(.name)"' | grep -Fxq "$ref" ||
      gh api -X POST "$policies" -f "type=${ref%%:*}" -f "name=${ref#*:}" >/dev/null
  done
  for secret in "${secrets[@]}"; do op read --no-newline "$item/$secret" | gh secret set "$secret" -R "$repo" --env "$name"; done
}
me="$(gh api user --jq .id)"
environment signing '[]' branch:main 'tag:v*'
environment signing-branch "[{\"type\": \"User\", \"id\": $me}]" branch:main

ruleset="$(gh api "repos/$repo/rulesets" --jq '.[] | select(.name == "release tags") | .id')"
if [[ -n "$ruleset" ]]; then method=PUT path="repos/$repo/rulesets/$ruleset"; else method=POST path="repos/$repo/rulesets"; fi
# actor_id 5 is GitHub's built-in repository admin role.
gh api -X "$method" "$path" --input - >/dev/null <<'JSON'
{"name": "release tags", "target": "tag", "enforcement": "active",
 "conditions": {"ref_name": {"include": ["refs/tags/v*"], "exclude": []}},
 "rules": [{"type": "creation"}, {"type": "update"}, {"type": "deletion"}],
 "bypass_actors": [{"actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "always"}]}
JSON

for name in signing signing-branch; do
  have="$(gh secret list -R "$repo" --env "$name" --json name --jq '.[].name')"
  for secret in "${secrets[@]}"; do grep -Fxq "$secret" <<<"$have" || { echo "$secret is missing from $name" >&2; exit 1; }; done
done
if $remove; then
  repo_level="$(gh secret list -R "$repo" --json name --jq '.[].name')"
  for secret in "${secrets[@]}"; do
    if grep -Fxq "$secret" <<<"$repo_level"; then gh secret delete "$secret" -R "$repo"; fi
  done
  echo "Done. The signing secrets now exist only in the two environments."
else
  echo "Done. Repository-level copies are still readable from any branch: run again with --remove-repo-secrets once a nightly has worked."
fi
