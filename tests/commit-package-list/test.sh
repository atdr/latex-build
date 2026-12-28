#!/usr/bin/env bash
# Runs scripts/commit-package-list.sh against a local bare repository standing
# in for GitHub, one fresh repository per case.
#
# The script pushes to https://x-access-token:$GH_TOKEN@github.com/$REPO.git.
# A url.<base>.insteadOf rule in a throwaway global Git config rewrites that
# URL to the bare repository, so the script runs unchanged. A pre-receive hook
# in the bare repository stands in for a ruleset or branch protection,
# printing GitHub's GH013 or GH006 and refusing the push.
#
# Usage: tests/commit-package-list/test.sh
set -euo pipefail

script="$(cd "$(dirname "$0")/../.." && pwd)/scripts/commit-package-list.sh"
list=tests/doc/texlive-packages.txt
token=test-token
repository=owner/repo
hash=$(printf '%s' "$list" | git hash-object --stdin | cut -c1-7)
list_branch="chore/update-texlive-packages-main-$hash"

root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT

# Stands in for the script's two gh calls. Counts the commits between two as
# GitHub does, from the bare repository. Looking up an open pull request
# prints $PULL_REQUEST, or fails without one, as a token that cannot read
# them does.
mkdir "$root/bin"
cat > "$root/bin/gh" << 'EOF'
#!/usr/bin/env bash
case "$2" in
  repos/owner/repo/compare/*)
    git -C "$REMOTE" rev-list --count "${2##*/}" --right-only
    exit
    ;;
esac
[ -n "${PULL_REQUEST:-}" ] || exit 1
echo "$*" > "$GH_ARGS"
echo "$PULL_REQUEST"
EOF
chmod +x "$root/bin/gh"

# Nothing from the machine's own Git config: identity, URL rewrites and
# default branch come from each case's config alone
export GIT_CONFIG_NOSYSTEM=1

failures=0
case_name=
fail() {
  echo "FAIL [$case_name]: $1"
  failures=$((failures + 1))
}

# Creates $dir/remote.git with one commit on main holding the package list,
# and clones it to $dir/work, where the script runs
setup() {
  case_name=$1
  dir="$root/$1"
  mkdir -p "$dir"
  export GIT_CONFIG_GLOBAL="$dir/gitconfig"
  git config --global init.defaultBranch main
  git config --global user.name "Test"
  git config --global user.email "test@example.com"
  git config --global advice.detachedHead false
  git config --global \
    "url.file://$dir/remote.git.insteadOf" \
    "https://x-access-token:$token@github.com/$repository.git"

  git init --quiet --bare "$dir/remote.git"
  git clone --quiet "$dir/remote.git" "$dir/seed" 2> /dev/null
  mkdir -p "$dir/seed/tests/doc"
  printf '%s\n' amsmath fontspec hyperref latex-bin latexmk xetex \
    > "$dir/seed/$list"
  echo "A document" > "$dir/seed/README.md"
  git -C "$dir/seed" add .
  git -C "$dir/seed" commit --quiet -m "Initial commit"
  git -C "$dir/seed" push --quiet origin main
  git clone --quiet "$dir/remote.git" "$dir/work"
  seed=$(remote_rev main)
}

remote_rev() {
  git -C "$dir/remote.git" rev-parse --verify --quiet "refs/heads/$1"
}

remote_branches() {
  git -C "$dir/remote.git" for-each-ref --format='%(refname)' refs/heads
}

# Commits a change to $1 in another clone and pushes it, as a commit landing
# on main while the build ran: $2 is added as the file's first line, so it
# never conflicts with the build's change at the end
push_other_change() {
  git clone --quiet "$dir/remote.git" "$dir/other"
  sed -i "1i $2" "$dir/other/$1"
  git -C "$dir/other" commit --quiet -am "Change $1 meanwhile"
  git -C "$dir/other" push --quiet origin HEAD:refs/heads/main
}

# Refuses pushes to the refs matching $2 as GitHub would, naming code $1
refuse_pushes() {
  cat > "$dir/remote.git/hooks/pre-receive" << EOF
#!/usr/bin/env bash
status=0
while read -r _ _ ref; do
  case "\$ref" in
    $2)
      echo "error: $1: Repository rule violations found for \$ref." >&2
      status=1
      ;;
  esac
done
exit "\$status"
EOF
  chmod +x "$dir/remote.git/hooks/pre-receive"
}

# The build's change to the package list, in the working copy. A copy kept
# outside it is what the pushed list must match, whatever the script does to
# the working copy.
change_list() {
  mkdir -p "$(dirname "$dir/work/$list")"
  echo "biber" >> "$dir/work/$list"
  cp "$dir/work/$list" "$dir/expected-list"
}

# Runs the script in the working copy as build.yml does, for the branch
# $build_branch (main unless set); sets $status, and leaves its output in
# $dir/out, the step summary in $dir/summary and the step outputs in
# $dir/output
run_script() {
  mkdir -p "$dir/runner-temp"
  : > "$dir/summary"
  : > "$dir/output"
  status=0
  (
    cd "$dir/work"
    env PACKAGE_LIST="$list" GH_TOKEN="$token" \
      GITHUB_REPOSITORY="$repository" GITHUB_REF_NAME="${build_branch:-main}" \
      PATH="$root/bin:$PATH" GH_ARGS="$dir/gh-args" \
      REMOTE="$dir/remote.git" \
      GITHUB_SERVER_URL=https://github.com \
      GITHUB_STEP_SUMMARY="$dir/summary" GITHUB_OUTPUT="$dir/output" \
      RUNNER_TEMP="$dir/runner-temp" \
      "$script"
  ) > "$dir/out" 2>&1 || status=$?
  if [ "$status" -ne 0 ]; then
    fail "exited $status; every way out should be exit 0"
    sed 's/^/  | /' "$dir/out"
  fi
}

expect_warning() {
  grep -q '^::warning' "$dir/out" || fail "no warning annotation"
}

expect_no_warning() {
  if grep -q '^::warning' "$dir/out"; then
    fail "unexpected warning: $(grep '^::warning' "$dir/out")"
  fi
}

# Only a list on a branch of its own sets a step output: that branch's name
expect_no_output() {
  [ ! -s "$dir/output" ] \
    || fail "unexpected step outputs: $(tr '\n' ' ' < "$dir/output")"
}

expect_main() {
  [ "$(remote_rev main)" = "$1" ] || fail "main is not at $2"
}

expect_only_main() {
  [ "$(remote_branches)" = refs/heads/main ] \
    || fail "unexpected branches: $(remote_branches | tr '\n' ' ')"
}

# The commit at $1 is the script's list commit, holding the build's list
expect_list_commit() {
  local rev=$1
  [ "$(git -C "$dir/remote.git" log -1 --format=%s "$rev")" \
    = "chore: update TeX Live package list" ] \
    || fail "$rev is not the package list commit"
  [ "$(git -C "$dir/remote.git" log -1 --format=%an "$rev")" \
    = "github-actions[bot]" ] \
    || fail "$rev is not authored by github-actions[bot]"
  git -C "$dir/remote.git" show "$rev:$list" \
    | cmp -s - "$dir/expected-list" \
    || fail "$rev does not hold the build's package list"
  [ "$(git -C "$dir/remote.git" diff --name-only "$rev~1" "$rev")" = "$list" ] \
    || fail "$rev changes more than the package list"
}

# An unchanged list commits and pushes nothing
setup unchanged
run_script
expect_main "$seed" "the initial commit"
expect_only_main
[ "$(git -C "$dir/work" rev-parse HEAD)" = "$seed" ] \
  || fail "a commit was made locally"
expect_no_warning
expect_no_output

# A changed list on a branch that has not moved is a fast-forward push
setup fast-forward
change_list
run_script
expect_main "$(git -C "$dir/work" rev-parse HEAD)" "the local commit"
[ "$(git -C "$dir/remote.git" rev-parse main~1)" = "$seed" ] \
  || fail "the list commit is not on the initial commit"
expect_list_commit main
expect_only_main
expect_no_warning
expect_no_output

# A branch that moved during the build, with another file changed, gets the
# list commit replayed on top
setup replay
change_list
push_other_change README.md "Edited meanwhile"
upstream=$(remote_rev main)
run_script
[ "$(git -C "$dir/remote.git" rev-parse main~1)" = "$upstream" ] \
  || fail "the list commit was not replayed onto the moved branch"
expect_list_commit main
grep -q "Edited meanwhile" \
  <<< "$(git -C "$dir/remote.git" show main:README.md)" \
  || fail "the upstream change was lost"
expect_only_main
expect_no_warning
expect_no_output

# A PDF committed beside the document, which the build has replaced, stays out
# of the commit, whether or not the branch moved meanwhile
for case in tracked-pdf tracked-pdf-moved; do
  setup "$case"
  echo "The committed PDF" > "$dir/seed/main.pdf"
  git -C "$dir/seed" add main.pdf
  git -C "$dir/seed" commit --quiet -m "Add the PDF"
  git -C "$dir/seed" push --quiet origin main
  git -C "$dir/work" pull --quiet
  rm "$dir/work/main.pdf"
  echo "The PDF this run built" > "$dir/work/main.pdf"
  change_list
  [ "$case" = tracked-pdf ] || push_other_change README.md "Edited meanwhile"
  run_script
  [ "$(git -C "$dir/remote.git" show main:main.pdf)" = "The committed PDF" ] \
    || fail "the committed PDF changed"
  [ "$case" != tracked-pdf ] || expect_list_commit main
  expect_only_main
  expect_no_output
done

# A tag with the branch's name never captures the push or the replay's
# fetch: both name refs/heads in full. The branch moves meanwhile, so the
# fetch is exercised too.
setup tag-named-like-branch
git -C "$dir/remote.git" tag main "$seed"
change_list
push_other_change README.md "Edited meanwhile"
upstream=$(remote_rev main)
run_script
[ "$(git -C "$dir/remote.git" rev-parse refs/heads/main~1)" = "$upstream" ] \
  || fail "the list commit was not replayed onto the branch"
expect_list_commit refs/heads/main
[ "$(git -C "$dir/remote.git" rev-parse refs/tags/main)" = "$seed" ] \
  || fail "the tag main moved"
expect_only_main
expect_no_warning
expect_no_output

# A branch whose own package list changed during the build keeps that list,
# even though the two changes would replay cleanly: the result would be a
# list neither build compiled with
setup upstream-list
change_list
push_other_change "$list" "amscls"
upstream=$(remote_rev main)
run_script
expect_main "$upstream" "the upstream commit"
expect_only_main
expect_warning
expect_no_output

# The list went to $list_branch, based on commit $1, and the run says so
expect_list_branch() {
  expect_main "$(git -C "$dir/remote.git" rev-parse "$1")" "$1"
  [ "$(remote_branches | sort)" = "$(printf '%s\n' \
    "refs/heads/$list_branch" refs/heads/main)" ] \
    || fail "expected main and $list_branch, got: $(remote_branches | tr '\n' ' ')"
  if [ -n "$(remote_rev "$list_branch")" ]; then
    [ "$(git -C "$dir/remote.git" rev-parse "$list_branch~1")" = "$1" ] \
      || fail "$list_branch is not based on main"
    expect_list_commit "$list_branch"
  fi
  expect_named_branch
  [ "$(cat "$dir/output")" = "package_list_branch=$list_branch" ] \
    || fail "the step outputs do not name $list_branch"
}

expect_named_branch() {
  grep -qF "$list_branch" "$dir/summary" \
    || fail "the step summary does not name $list_branch"
  expect_warning
}

expect_link() {
  grep -qF "($1" "$dir/summary" || fail "the step summary does not link to $1"
}

# A later run: a fresh checkout of main, as each run has
new_run() {
  rm -rf "$dir/work"
  git clone --quiet "$dir/remote.git" "$dir/work" "$@"
}

# A rule refusal (GH013 for a ruleset, GH006 for branch protection) sends the
# list commit to the branch kept for it, and says so
for code in GH013 GH006; do
  setup "refused-$code"
  refuse_pushes "$code" refs/heads/main
  change_list
  run_script
  expect_list_branch "$seed"
  expect_link "https://github.com/$repository/compare/main...$list_branch"
done

# Characters that mean something in a URL are encoded in the link, but not in
# the names of the branches. GitHub decodes %25 in an annotation, so there each
# % is escaped once more; the name's own %23 shows whether that is missing.
setup refused-encoded-link
build_branch="fix/50%23#1"
git -C "$dir/remote.git" branch "$build_branch" main
refuse_pushes GH013 "refs/heads/$build_branch"
new_run --branch "$build_branch"
change_list
run_script
odd_branch="chore/update-texlive-packages-$build_branch-$hash"
[ "$(remote_rev "$build_branch")" = "$seed" ] || fail "$build_branch moved"
expect_list_commit "refs/heads/$odd_branch"
[ "$(cat "$dir/output")" = "package_list_branch=$odd_branch" ] \
  || fail "the step outputs do not name $odd_branch"
link="https://github.com/$repository/compare/fix/50%2523%231...chore"
link+="/update-texlive-packages-fix/50%2523%231-$hash?expand=1"
grep -qF "\`$odd_branch\`. [Pull request]($link)" "$dir/summary" \
  || fail "the step summary does not link to $link"
text="$build_branch does not accept direct pushes. The new package list was"
text+=" pushed to \`$odd_branch\`. Pull request: $link"
grep -qxF "::warning title=Package list on another branch::${text//%/%25}" \
  "$dir/out" || fail "the annotation is not: $text"
unset build_branch

# A second run with the same list leaves the branch as it is, and links to
# its open pull request. The checkout is shallow, as actions/checkout's is.
setup refused-same-list
refuse_pushes GH013 refs/heads/main
change_list
run_script
first=$(remote_rev "$list_branch")
new_run --depth=1 --no-local
change_list
export PULL_REQUEST=https://github.com/owner/repo/pull/7
run_script
unset PULL_REQUEST
expect_list_branch "$seed"
[ "$(remote_rev "$list_branch")" = "$first" ] || fail "the branch was rewritten"
expect_link https://github.com/owner/repo/pull/7
grep -qF "head=owner:$list_branch" "$dir/gh-args" \
  || fail "the pull request was not looked up by its branch"

# A second run with another list, after main has moved, replaces the commit
setup refused-new-list
refuse_pushes GH013 refs/heads/main
change_list
run_script
rm "$dir/remote.git/hooks/pre-receive"
push_other_change README.md "Edited meanwhile"
refuse_pushes GH013 refs/heads/main
new_run --depth=1 --no-local
echo minted >> "$dir/work/$list"
change_list
run_script
expect_list_branch "$(remote_rev main)"
grep -qF "close and reopen it" "$dir/summary" \
  || fail "the summary does not say how to run an open pull request's checks"

# The same list again, after main changed its own, is based on the new one:
# the old commit would conflict with it
setup refused-list-changed-on-main
refuse_pushes GH013 refs/heads/main
change_list
run_script
rm "$dir/remote.git/hooks/pre-receive"
push_other_change "$list" amscls
refuse_pushes GH013 refs/heads/main
new_run
cp "$dir/expected-list" "$dir/work/$list"
run_script
expect_list_branch "$(remote_rev main)"

# A person's change on the branch is never overwritten, even once main has
# moved on: a commit of their own, the workflow's commit amended, which keeps
# its author, or a commit with the workflow's own on top, as a run on that
# branch would add. Nor is another file that some other automation changed
# under the same name as the workflow.
for edit in commit amend below bot; do
  setup "refused-person-$edit"
  refuse_pushes GH013 refs/heads/main
  change_list
  run_script
  git clone --quiet --branch "$list_branch" "$dir/remote.git" "$dir/person"
  echo by-hand >> "$dir/person/$list"
  if [ "$edit" = bot ]; then
    echo by-bot >> "$dir/person/README.md"
    git -C "$dir/person" -c user.name='github-actions[bot]' \
      commit --quiet -a --amend --no-edit
  elif [ "$edit" = amend ]; then
    git -C "$dir/person" commit --quiet -a --amend --no-edit
  else
    git -C "$dir/person" commit --quiet -am "Add a package"
  fi
  if [ "$edit" = below ]; then
    echo by-bot >> "$dir/person/$list"
    git -C "$dir/person" -c user.name='github-actions[bot]' \
      commit --quiet -am "chore: update TeX Live package list"
  fi
  git -C "$dir/person" push --quiet --force origin \
    "HEAD:refs/heads/$list_branch"
  edited=$(remote_rev "$list_branch")
  rm "$dir/remote.git/hooks/pre-receive"
  push_other_change README.md "Edited meanwhile"
  refuse_pushes GH013 refs/heads/main
  new_run --depth=1 --no-local
  echo minted >> "$dir/work/$list"
  run_script
  [ "$(remote_rev "$list_branch")" = "$edited" ] \
    || fail "a person's change was overwritten"
  expect_named_branch
  expect_no_output
done

# A list branch kept after its pull request was merged with a merge commit has
# nothing to lose, so it takes the next list
setup refused-merged-branch
refuse_pushes GH013 refs/heads/main
change_list
run_script
rm "$dir/remote.git/hooks/pre-receive"
git -C "$dir/seed" fetch --quiet origin
git -C "$dir/seed" merge --quiet --no-ff -m "Merge" "origin/$list_branch"
git -C "$dir/seed" push --quiet origin main
refuse_pushes GH013 refs/heads/main
new_run --depth=1 --no-local
change_list
run_script
expect_list_branch "$(remote_rev main)"

# The same, with the merge then reverted: the old list again is a new commit,
# since the merged one could not be proposed again
setup refused-reverted-list
refuse_pushes GH013 refs/heads/main
change_list
run_script
merged=$(remote_rev "$list_branch")
rm "$dir/remote.git/hooks/pre-receive"
git -C "$dir/seed" fetch --quiet origin
git -C "$dir/seed" merge --quiet --no-ff -m "Merge" "origin/$list_branch"
git -C "$dir/seed" revert --no-edit -m 1 HEAD > /dev/null
git -C "$dir/seed" push --quiet origin main
refuse_pushes GH013 refs/heads/main
new_run --depth=1 --no-local
change_list
run_script
[ "$(remote_rev "$list_branch")" != "$merged" ] \
  || fail "the branch still has the merged commit"
expect_list_branch "$(remote_rev main)"

# Another run that pushes between this one's fetch and push: this one looks
# again, and replaces the list if it is an older commit's. The hook moves the
# branch during the first push, whose lease is then stale.
setup refused-race
refuse_pushes GH013 refs/heads/main
change_list
run_script
older=$(remote_rev "$list_branch")
git -C "$dir/remote.git" update-ref -d "refs/heads/$list_branch"
rm "$dir/remote.git/hooks/pre-receive"
push_other_change README.md "Edited meanwhile"
cat > "$dir/remote.git/hooks/pre-receive" << EOF
#!/usr/bin/env bash
read -r _ _ ref
if [ "\$ref" = refs/heads/main ]; then
  echo "error: GH013: Repository rule violations found for \$ref." >&2
  exit 1
fi
if [ ! -e "$dir/raced" ]; then
  touch "$dir/raced"
  env -u GIT_QUARANTINE_PATH git update-ref "\$ref" "$older"
fi
EOF
chmod +x "$dir/remote.git/hooks/pre-receive"
new_run --depth=1 --no-local
echo minted >> "$dir/work/$list"
change_list
run_script
[ -e "$dir/raced" ] || fail "the other run never pushed"
expect_list_branch "$(remote_rev main)"

# A slower run of an older commit keeps the list of a newer commit's run
setup refused-older-run
git clone --quiet "$dir/remote.git" "$dir/older"
push_other_change README.md "Edited meanwhile"
refuse_pushes GH013 refs/heads/main
new_run
change_list
run_script
newer=$(remote_rev "$list_branch")
rm -rf "$dir/work"
mv "$dir/older" "$dir/work"
echo minted >> "$dir/work/$list"
run_script
[ "$(remote_rev "$list_branch")" = "$newer" ] \
  || fail "an older commit's run replaced a newer list"
expect_named_branch
expect_no_output

# A rule that refuses the list branch too leaves the remote as it was
setup refused-everywhere
refuse_pushes GH013 'refs/heads/*'
change_list
run_script
expect_main "$seed" "the initial commit"
expect_only_main
expect_warning
expect_no_output

# A push refused for no rule, every time, gives up without pushing
setup refused-without-rule
cat > "$dir/remote.git/hooks/pre-receive" << 'EOF'
#!/usr/bin/env bash
echo "error: refusing this push" >&2
exit 1
EOF
chmod +x "$dir/remote.git/hooks/pre-receive"
change_list
run_script
expect_main "$seed" "the initial commit"
expect_only_main
expect_warning
expect_no_output

# A list that .gitignore covers cannot be added, and commits nothing
setup ignored
git -C "$dir/seed" rm --quiet --cached "$list"
echo "texlive-packages.txt" > "$dir/seed/.gitignore"
git -C "$dir/seed" add .gitignore
git -C "$dir/seed" commit --quiet -m "Ignore the package list"
git -C "$dir/seed" push --quiet origin main
git -C "$dir/work" pull --quiet
seed=$(remote_rev main)
change_list
run_script
expect_main "$seed" "the commit ignoring the list"
expect_only_main
[ "$(git -C "$dir/work" rev-parse HEAD)" = "$seed" ] \
  || fail "a commit was made locally"
expect_warning
expect_no_output

if [ "$failures" -gt 0 ]; then
  echo "$failures check(s) failed"
  exit 1
fi
echo "All commit-package-list.sh checks passed"
