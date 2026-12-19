#!/usr/bin/env bash
# engineering-standard v1: scripts/deploy-gate.sh
#
# Runs a deploy or release command only for a commit that CI passed.
#
#   scripts/deploy-gate.sh -- <deploy command...>
#   scripts/deploy-gate.sh --tag <tag> -- <release command...>
#
# It refuses (exit 1; the command never runs) unless:
#   - the working tree is clean: nothing modified, staged or untracked, and no
#     tracked file hidden from git status (assume-unchanged, skip-worktree);
#   - default mode: the checkout is on main and HEAD equals origin/main after a fetch;
#   - --tag mode: HEAD is the tag's commit, origin has the tag on the same commit,
#     and that commit is on origin/main;
#   - GitHub Actions has a check run named "All required checks" for that exact
#     commit, and every one it reports (the newest in each check suite, so one
#     per workflow run; a re-run replaces its earlier attempt) completed with
#     conclusion success.
# Then it takes a lock under ${TMPDIR:-/tmp} keyed by the GitHub repo (one deploy
# per repo at a time), prints the SHA, exports GIT_SHA and runs the command from
# the repository root. The lock is released when the command exits.
# There are no skip flags.
#
# Needs git, and gh signed in to an account that can read the repo's checks.
# Docs: https://github.com/PaulCrossland1/engineering-standard/blob/main/docs/deploy-gate.md
set -euo pipefail

readonly check_name="All required checks"
readonly actions_app_id=15368 # GitHub Actions: the integration the ruleset requires

fail() {
  printf 'deploy-gate: not deploying: %s\n' "$*" >&2
  exit 1
}

usage() {
  printf 'usage: scripts/deploy-gate.sh [--tag <tag>] -- <deploy command...>\n' >&2
  exit 2
}

short() {
  printf '%s' "${1:0:12}"
}

# owner/repo from a GitHub remote URL (https, scp-style ssh or ssh://).
github_slug() {
  local url="$1" rest
  case "$url" in
    https://github.com/*) rest="${url#https://github.com/}" ;;
    git@github.com:*) rest="${url#git@github.com:}" ;;
    ssh://git@github.com/*) rest="${url#ssh://git@github.com/}" ;;
    *) return 1 ;;
  esac
  rest="${rest%/}"
  rest="${rest%.git}"
  case "$rest" in
    */*/* | /* | */) return 1 ;;
    ?*/?*) printf '%s\n' "$rest" ;;
    *) return 1 ;;
  esac
}

# The commit a tag names on origin (peeled for annotated tags); empty when
# origin does not have the tag.
remote_tag_commit() {
  local listing
  listing="$(git ls-remote --tags origin "refs/tags/$1" "refs/tags/$1^{}")" || return 1
  awk -v plain="refs/tags/$1" -v peeled="refs/tags/$1^{}" '
    $2 == peeled { p = $1 }
    $2 == plain { t = $1 }
    END { if (p != "") print p; else if (t != "") print t }
  ' <<<"$listing"
}

tag=""
while [ $# -gt 0 ]; do
  case "$1" in
    --tag)
      [ $# -ge 2 ] && [ -n "$2" ] || usage
      tag="$2"
      shift 2
      ;;
    --)
      shift
      break
      ;;
    *) usage ;;
  esac
done
[ $# -gt 0 ] || usage

command -v git >/dev/null 2>&1 || fail "git is not installed."
command -v gh >/dev/null 2>&1 || fail "gh is not installed (https://cli.github.com)."

root="$(git rev-parse --show-toplevel 2>/dev/null)" || fail "this is not a git checkout."
cd "$root"

# The URL as configured, before any insteadOf rewriting: it names the GitHub repo.
origin_url="$(git config --get remote.origin.url)" || fail "this checkout has no origin remote."
slug="$(github_slug "$origin_url")" || fail "origin ($origin_url) is not a GitHub repository URL."

dirty="$(git status --porcelain --untracked-files=all --ignore-submodules=none)" || fail "git status failed."
[ -z "$dirty" ] || fail "the working tree has uncommitted or untracked files:
$(printf '%s\n' "$dirty" | head -n 20)"
# git status does not report edits to files flagged assume-unchanged (lowercase
# tag in ls-files -v) or skip-worktree (S), and the command would deploy them.
hidden="$(git ls-files -v | grep -E '^([a-z]|S) ' | head -n 20 || true)"
[ -z "$hidden" ] || fail "tracked files are hidden from git status (assume-unchanged, skip-worktree or a sparse checkout), so their working copies may differ from the commit CI tested. Clear the flags (git update-index --no-assume-unchanged / --no-skip-worktree <file>, or git sparse-checkout disable), then retry:
$hidden"

git fetch --quiet --no-tags origin "+refs/heads/main:refs/remotes/origin/main" ||
  fail "could not fetch main from origin."
origin_main="$(git rev-parse --verify --quiet 'refs/remotes/origin/main^{commit}')" ||
  fail "origin has no main branch."

if [ -z "$tag" ]; then
  branch="$(git symbolic-ref --quiet --short HEAD)" || fail "HEAD is detached; deploys come from main."
  [ "$branch" = main ] || fail "deploys come from main, and this checkout is on $branch."
  sha="$(git rev-parse --verify --quiet 'HEAD^{commit}')" || fail "main has no commit."
  if [ "$sha" != "$origin_main" ]; then
    read -r behind ahead <<<"$(git rev-list --left-right --count "$origin_main...$sha")"
    fail "local main $(short "$sha") is not origin/main $(short "$origin_main") ($ahead ahead, $behind behind). Push or pull first."
  fi
  subject="main"
else
  git check-ref-format "refs/tags/$tag" || fail "'$tag' is not a valid tag name."
  sha="$(git rev-parse --verify --quiet "refs/tags/$tag^{commit}")" || fail "tag $tag does not exist in this checkout."
  remote_sha="$(remote_tag_commit "$tag")" || fail "could not list the tags on origin."
  [ -n "$remote_sha" ] || fail "tag $tag is not on origin. Push it first: git push origin $tag"
  [ "$remote_sha" = "$sha" ] || fail "tag $tag is $(short "$sha") here but $(short "$remote_sha") on origin."
  head_sha="$(git rev-parse --verify --quiet 'HEAD^{commit}')" || fail "HEAD has no commit."
  [ "$head_sha" = "$sha" ] || fail "HEAD $(short "$head_sha") is not tag $tag $(short "$sha"). Check it out first: git checkout $tag"
  git merge-base --is-ancestor "$sha" "$origin_main" || fail "tag $tag $(short "$sha") is not on origin/main."
  subject="tag $tag"
fi

# The check runs with this name from GitHub Actions for this exact SHA. With
# filter=latest GitHub returns the newest run in each check suite (one per
# workflow run), so a re-run replaces its own earlier attempt, but a separate
# workflow run (another workflow with a job of this name, a manual dispatch)
# appears beside it. Every one must have passed: the newest failing or
# unfinished one is reported, else the newest passing one.
jq_filter='[.check_runs[] | select(.app.id == '"$actions_app_id"')]
  | if length == 0 then "missing"
    elif all(.status == "completed" and .conclusion == "success")
      then "completed success \(sort_by(.id) | last | .html_url)"
    else map(select(.status != "completed" or .conclusion != "success")) | sort_by(.id) | last
      | "\(.status) \(.conclusion // "none") \(.html_url)"
    end'
run="$(gh api --method GET "repos/$slug/commits/$sha/check-runs" \
  -f check_name="$check_name" -f filter=latest -f per_page=100 --jq "$jq_filter")" ||
  fail "could not read the check runs for $(short "$sha") from GitHub. Is gh signed in (gh auth status)?"
[ "$run" != missing ] || fail "no \"$check_name\" check run exists for $(short "$sha") yet."
read -r status conclusion url <<<"$run"
[ "$status" = completed ] || fail "\"$check_name\" for $(short "$sha") is still $status: $url"
[ "$conclusion" = success ] || fail "\"$check_name\" for $(short "$sha") ended in $conclusion: $url"

# Two deploys at once once pushed one app's image to another (recipe-api web v94).
lock_dir="${TMPDIR:-/tmp}"
lock="${lock_dir%/}/deploy-gate-${slug//\//--}.lock"
mkdir "$lock" 2>/dev/null ||
  fail "another deploy of $slug holds the lock $lock. If none is running, remove it: rmdir '$lock'"
trap 'rmdir "$lock" 2>/dev/null || true' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

printf 'deploy-gate: %s is %s and "%s" passed: %s\n' "$subject" "$sha" "$check_name" "$url"
printf 'deploy-gate: running (GIT_SHA=%s): %s\n' "$sha" "$*"
export GIT_SHA="$sha"
exit_code=0
"$@" || exit_code=$?
[ "$exit_code" -eq 0 ] || printf 'deploy-gate: the command exited with %s\n' "$exit_code" >&2
exit "$exit_code"
