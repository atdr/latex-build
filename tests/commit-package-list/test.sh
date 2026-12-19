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
run_id=123
run_attempt=2

root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT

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

# Runs the script in the working copy as build.yml does; sets $status, and
# leaves its output in $dir/out, the step summary in $dir/summary and the
# step outputs in $dir/output
run_script() {
  mkdir -p "$dir/runner-temp"
  : > "$dir/summary"
  : > "$dir/output"
  status=0
  (
    cd "$dir/work"
    env PACKAGE_LIST="$list" GH_TOKEN="$token" \
      GITHUB_REPOSITORY="$repository" GITHUB_REF_NAME=main \
      GITHUB_RUN_ID="$run_id" GITHUB_RUN_ATTEMPT="$run_attempt" \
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

# Only a list pushed to a new branch sets a step output: that branch's name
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

# A rule refusal (GH013 for a ruleset, GH006 for branch protection) sends the
# list commit to a new branch named for the run and the list, and says so
for code in GH013 GH006; do
  setup "refused-$code"
  refuse_pushes "$code" refs/heads/main
  change_list
  run_script
  expect_main "$seed" "the initial commit"
  hash=$(printf '%s' "$list" | git hash-object --stdin | cut -c1-7)
  branch="chore/update-texlive-packages-$run_id-$run_attempt-$hash"
  [ "$(remote_branches | sort)" = "$(printf '%s\n' \
    "refs/heads/$branch" refs/heads/main)" ] \
    || fail "expected main and $branch, got: $(remote_branches | tr '\n' ' ')"
  if [ -n "$(remote_rev "$branch")" ]; then
    [ "$(git -C "$dir/remote.git" rev-parse "$branch~1")" = "$seed" ] \
      || fail "$branch is not based on main"
    expect_list_commit "$branch"
  fi
  grep -qF "$branch" "$dir/summary" \
    || fail "the step summary does not name $branch"
  grep -qF "https://github.com/$repository/compare/main...$branch" \
    "$dir/summary" || fail "the step summary has no pull request link"
  expect_warning
  [ "$(cat "$dir/output")" = "package_list_branch=$branch" ] \
    || fail "the step outputs do not name $branch"
done

# A rule that refuses the new branch too leaves the remote as it was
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
