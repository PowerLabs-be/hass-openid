#!/usr/bin/env bash
# Check whether upstream's latest release is in this fork. If not, merge it into
# branch upstream/<tag> and open an issue: with a link to open the pull request,
# or with the files that conflict with the fork's changes.
#
# Env: UPSTREAM (owner/repo), GITHUB_REPOSITORY, GH_TOKEN, optional NOTIFY_USER
# (GitHub login to assign the issue to), DRY_RUN=true (report only, no push or
# issue), UPSTREAM_GIT (git URL override, for local tests).
set -euo pipefail

: "${UPSTREAM:?}" "${GITHUB_REPOSITORY:?}"
upstream_git=${UPSTREAM_GIT:-https://github.com/$UPSTREAM.git}
dry_run=${DRY_RUN:-false}
manifest=custom_components/openid/manifest.json
tmp=${RUNNER_TEMP:-$(mktemp -d)}
body=$tmp/issue.md

release=$(gh api "repos/$UPSTREAM/releases/latest")
tag=$(jq -r .tag_name <<<"$release")
release_url=$(jq -r .html_url <<<"$release")
echo "Upstream's latest release: $tag"

ref=refs/upstream-tags/$tag
git fetch --quiet --no-tags "$upstream_git" "+refs/tags/$tag:$ref"
if git merge-base --is-ancestor "$ref^{commit}" HEAD; then
  echo "This fork already contains $tag, nothing to do."
  exit 0
fi

title="Upstream release $tag"
existing=$(gh issue list --repo "$GITHUB_REPOSITORY" --state all --limit 500 \
  --json number,title --jq "map(select(.title == \"$title\"))[0].number // empty")
if [ -n "$existing" ]; then
  echo "Issue #$existing already covers $tag, nothing to do."
  exit 0
fi

base=$(git branch --show-current)
branch=upstream/$tag
git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
git switch --quiet -c "$branch"

commits=$(git log --oneline --no-merges "HEAD..$ref^{commit}")
changed=$(git diff --stat "$(git merge-base HEAD "$ref^{commit}")" "$ref^{commit}")

git merge --no-ff --no-commit "$ref^{commit}" >/dev/null 2>&1 || true
if ! git rev-parse -q --verify MERGE_HEAD >/dev/null; then
  echo "git merge did not start, see above" >&2
  git merge --no-ff --no-commit "$ref^{commit}"
  exit 1
fi

# The manifest always differs from upstream (fork URLs and version): take
# upstream's and set the fork's fields again.
git show "$ref^{commit}:$manifest" >"$tmp/manifest.json"
python3 "$(dirname "$0")/fork_manifest.py" "$tmp/manifest.json" "$tag" "$GITHUB_REPOSITORY" >"$manifest"
git add "$manifest"

conflicts=$(git diff --name-only --diff-filter=U)
fence='```'
{
  echo "Upstream released [$tag]($release_url)."
  echo
  if [ -n "$conflicts" ]; then
    git merge --abort
    echo "Merging it into \`$base\` conflicts with this fork's changes in:"
    echo
    echo "$fence"
    echo "$conflicts"
    echo "$fence"
    echo
    echo "Merge it by hand:"
    echo
    echo "$fence"
    echo "git fetch $upstream_git tag $tag"
    echo "git switch -c $branch origin/$base"
    echo "git merge $tag"
    echo "# manifest.json: upstream's file, with the fork's documentation/issue_tracker URLs"
    echo "# and \"version\": \"$tag-powerlabs.1\""
    echo "$fence"
    status=conflict
  else
    git commit --quiet -m "Merge upstream release $tag"
    if [ "$dry_run" = true ]; then
      status=dry-run
    elif git ls-remote --exit-code --heads origin "$branch" >/dev/null; then
      status=branch-exists
    elif git push --quiet origin "HEAD:refs/heads/$branch"; then
      status=pushed
    else
      # The workflow token can't push changes to .github/workflows.
      status=push-failed
    fi
    case $status in
      pushed | dry-run)
        enc_title=$(jq -rn --arg t "Merge upstream release $tag" '$t|@uri')
        echo "It merges cleanly. Branch \`$branch\` has the merge, with \`$manifest\` at version \`$tag-powerlabs.1\`."
        echo
        echo "1. [Open the pull request](https://github.com/$GITHUB_REPOSITORY/compare/$base...$branch?expand=1&title=$enc_title), review and merge it."
        echo "2. Release it: \`gh release create $tag-powerlabs.1 --repo $GITHUB_REPOSITORY --target $base --title $tag-powerlabs.1 --notes \"Upstream $tag, plus this fork's fixes.\"\`"
        ;;
      branch-exists)
        echo "It merges cleanly, but branch \`$branch\` already exists, so it was left as it is."
        ;;
      push-failed)
        echo "It merges cleanly, but pushing branch \`$branch\` failed (upstream probably changed files in \`.github/workflows\`, which the workflow token can't push). Merge it by hand: \`git merge $tag\` after fetching the tag."
        ;;
    esac
  fi
  echo
  echo "Upstream commits not in this fork:"
  echo
  echo "$fence"
  echo "$commits"
  echo "$fence"
  echo
  echo "Files upstream changed:"
  echo
  echo "$fence"
  echo "$changed"
  echo "$fence"
  echo
  echo "_Opened by the [upstream release check](https://github.com/$GITHUB_REPOSITORY/actions/workflows/upstream-release.yml)._"
} >"$body"

echo "Result: $status"
if [ "$dry_run" = true ]; then
  echo "Dry run, the issue would be:"
  echo "---- $title"
  cat "$body"
  exit 0
fi

args=(--repo "$GITHUB_REPOSITORY" --title "$title" --body-file "$body")
if [ -n "${NOTIFY_USER:-}" ]; then
  args+=(--assignee "$NOTIFY_USER")
fi
gh issue create "${args[@]}"
