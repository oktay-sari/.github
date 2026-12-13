#!/usr/bin/env bash
# repo-baseline.sh: apply the contribution baseline to one repository.
#
# Settings that GitHub does not inherit from oktay-sari/.github are set per repo:
#   --discussions   turn on Discussions
#   --dependabot    turn on Dependabot alerts and security updates
#   --ruleset       create or update ruleset "main-needs-pr" on the default branch:
#                   PR required, 1 approval, code-owner review, stale approvals dismissed,
#                   last push must be approved, no force push, no deletion.
#                   Repository admins may bypass only through a pull request.
#   --checks a,b    with --ruleset: also require these status checks (CI job names).
#                   They only count when reported by GitHub Actions, so a status posted
#                   through the API by someone with write access cannot satisfy them.
#   --checks-app ID with --checks: the GitHub App that must report them (default 15368,
#                   GitHub Actions)
#   --files DIR     copy DIR's contents into the repo on branch chore/contribution-baseline
#                   and open a pull request. Never pushes to the default branch.
#
# Without --apply it only prints what it would do. Safe to run again: the ruleset is
# updated in place (other rules and parameters on it are kept), settings are idempotent,
# and an existing branch or PR is reported, not overwritten.
#
# Needs: gh (logged in as a repo admin), git, jq.
# Usage: repo-baseline.sh owner/repo [--discussions] [--dependabot] [--ruleset [--checks a,b [--checks-app ID]]] [--files DIR] [--apply]

set -euo pipefail

RULESET_NAME="main-needs-pr"
BRANCH="chore/contribution-baseline"

usage() { sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

[[ $# -ge 1 ]] || usage 1
[[ "$1" == "-h" || "$1" == "--help" ]] && usage 0
REPO="$1"; shift
[[ "$REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || { echo "error: give owner/repo" >&2; exit 1; }

DO_DISC=0 DO_DEP=0 DO_RULES=0 FILES_DIR="" CHECKS="" CHECKS_APP=15368 APPLY=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --discussions) DO_DISC=1 ;;
    --dependabot)  DO_DEP=1 ;;
    --ruleset)     DO_RULES=1 ;;
    --checks)      CHECKS="${2:?--checks needs a list}"; shift ;;
    --checks-app)  CHECKS_APP="${2:?--checks-app needs an app id}"; shift ;;
    --files)       FILES_DIR="${2:?--files needs a directory}"; shift ;;
    --apply)       APPLY=1 ;;
    -h|--help)     usage 0 ;;
    *) echo "error: unknown option $1" >&2; usage 1 ;;
  esac
  shift
done
[[ -z "$CHECKS" || $DO_RULES -eq 1 ]] || { echo "error: --checks needs --ruleset" >&2; exit 1; }
[[ "$CHECKS_APP" =~ ^[0-9]+$ ]] || { echo "error: --checks-app must be a number" >&2; exit 1; }
[[ -z "$FILES_DIR" || -d "$FILES_DIR" ]] || { echo "error: $FILES_DIR is not a directory" >&2; exit 1; }

say()  { printf '%s\n' "$*"; }
plan() { if [[ $APPLY -eq 1 ]]; then say "-> $*"; else say "[dry run] would $*"; fi; }

say "== $REPO"
DEFAULT_BRANCH=$(gh api "repos/$REPO" --jq .default_branch)

if [[ $DO_DISC -eq 1 ]]; then
  if [[ $(gh api "repos/$REPO" --jq .has_discussions) == "true" ]]; then
    say "Discussions: already on"
  else
    plan "turn on Discussions"
    [[ $APPLY -eq 1 ]] && gh api -X PATCH "repos/$REPO" -F has_discussions=true --silent
  fi
fi

if [[ $DO_DEP -eq 1 ]]; then
  plan "turn on Dependabot alerts and security updates"
  if [[ $APPLY -eq 1 ]]; then
    gh api -X PUT "repos/$REPO/vulnerability-alerts" --silent
    gh api -X PUT "repos/$REPO/automated-security-fixes" --silent
  fi
fi

if [[ $DO_RULES -eq 1 ]]; then
  PR_PARAMS='{"required_approving_review_count":1,"require_code_owner_review":true,
    "dismiss_stale_reviews_on_push":true,"require_last_push_approval":true,
    "required_review_thread_resolution":false,"allowed_merge_methods":["squash","merge","rebase"]}'
  CHECKS_JSON=$(jq -cn --arg c "$CHECKS" --argjson app "$CHECKS_APP" \
    '$c | split(",") | map(select(length>0) | {context: ., integration_id: $app})')

  EXISTING_ID=$(gh api "repos/$REPO/rulesets" --jq ".[] | select(.name==\"$RULESET_NAME\") | .id" | head -n1)
  if [[ -n "$EXISTING_ID" ]]; then
    CURRENT=$(gh api "repos/$REPO/rulesets/$EXISTING_ID")
  else
    CURRENT='{"rules":[]}'
  fi

  # Keep any other rules and parameters; set ours on top.
  BODY=$(jq -c --argjson p "$PR_PARAMS" --argjson checks "$CHECKS_JSON" --arg name "$RULESET_NAME" '
    def upsert(t; r): if any(.[]; .type==t) then map(if .type==t then r else . end) else . + [({type:t} | r)] end;
    {
      name: $name, target: "branch", enforcement: "active",
      conditions: {ref_name: {include: ["~DEFAULT_BRANCH"], exclude: []}},
      bypass_actors: [{actor_id: 5, actor_type: "RepositoryRole", bypass_mode: "pull_request"}],
      rules: (
        (.rules // [])
        | upsert("pull_request"; .parameters = ((.parameters // {}) + $p))
        | upsert("non_fast_forward"; .)
        | upsert("deletion"; .)
        | if ($checks|length) > 0 then
            upsert("required_status_checks"; .parameters = {
              strict_required_status_checks_policy: false,
              required_status_checks: $checks})
          else . end
      )
    }' <<<"$CURRENT")

  if [[ -n "$EXISTING_ID" ]]; then
    plan "update ruleset $RULESET_NAME (id $EXISTING_ID) on $DEFAULT_BRANCH"
  else
    plan "create ruleset $RULESET_NAME on $DEFAULT_BRANCH"
  fi
  jq . <<<"$BODY"
  if [[ $APPLY -eq 1 ]]; then
    if [[ -n "$EXISTING_ID" ]]; then
      gh api -X PUT "repos/$REPO/rulesets/$EXISTING_ID" --input - --silent <<<"$BODY"
    else
      if ! gh api -X POST "repos/$REPO/rulesets" --input - --silent <<<"$BODY"; then
        echo "error: ruleset refused. Private repos on a personal account need GitHub Pro." >&2
        exit 1
      fi
    fi
  fi
fi

if [[ -n "$FILES_DIR" ]]; then
  FILES_DIR=$(cd "$FILES_DIR" && pwd)
  say "Files from $FILES_DIR:"
  (cd "$FILES_DIR" && find . -type f ! -name '.DS_Store' | sed 's|^\./|  |' | sort)
  if gh api "repos/$REPO/branches/$BRANCH" --silent 2>/dev/null; then
    say "Branch $BRANCH already exists: review or delete it first. Nothing changed."
  else
    plan "open a pull request from $BRANCH into $DEFAULT_BRANCH"
    if [[ $APPLY -eq 1 ]]; then
      TMP=$(mktemp -d)
      trap 'rm -rf "$TMP"' EXIT
      gh repo clone "$REPO" "$TMP/repo" -- --quiet --depth 1
      cd "$TMP/repo"
      git switch -c "$BRANCH" --quiet
      rsync -a --exclude '.DS_Store' "$FILES_DIR"/ ./
      git add -A
      if git diff --cached --quiet; then
        say "No changes: the repository already has these files."
      else
        git commit --quiet -m "Add contribution baseline: issue forms, CODEOWNERS and policies"
        git push --quiet -u origin "$BRANCH"
        gh pr create --repo "$REPO" --base "$DEFAULT_BRANCH" --head "$BRANCH" \
          --title "Add contribution baseline" \
          --body "Adds the contribution baseline (issue forms, contact links, CODEOWNERS and policies) so issues, ideas and pull requests follow the same flow as Oktay's other repositories.

Files:
$(git diff --name-only HEAD~1 | sed 's/^/- /')

Inherited from oktay-sari/.github where this repository has no file of its own."
      fi
    fi
  fi
fi
