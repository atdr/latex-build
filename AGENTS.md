# AGENTS.md

A reusable GitHub Actions workflow that compiles a repository's LaTeX document to PDF and publishes it as a release. It installs only the TeX Live packages the document needs, and works out that list itself when needed. Documents call it from a short workflow of their own; `atdr/latex-boilerplate` has the example.

## Layout

| Path                                   | Purpose                                                                                                                                                                                                                                                 |
| -------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `.github/workflows/build.yml`          | The reusable workflow (`on: workflow_call`)                                                                                                                                                                                                             |
| `scripts/select-texlive.sh`            | Picks the TeX Live repository for a release year (the frozen historic archive for past years) and, for `update_packages`, the full TeX Live image tag                                                                                                   |
| `scripts/install-system-packages.sh`   | Installs what Overleaf has but TeX Live lacks on the runner: Ghostscript, Microsoft's core fonts, Ubuntu's Inconsolata                                                                                                                                  |
| `scripts/setup-fonts.sh`               | Registers TeX Live's own fonts with fontconfig, so `fontspec` can load them by name                                                                                                                                                                     |
| `scripts/setup-rungs.sh`               | Replaces TeX Live's `rungs` with one that runs `gs`, for EPS figures                                                                                                                                                                                    |
| `scripts/compile.sh`                   | Compiles; names the TeX Live package providing each missing file or program, or publishes anyway if a PDF still came out                                                                                                                                |
| `scripts/check-quality.sh`             | With `lint` or `annotate_warnings`, reports chktex findings and the final log's warnings as annotations and in the job summary                                                                                                                          |
| `scripts/check-format.sh`              | With `format_check`, checks the document's `.tex`, `.cls` and `.sty` files against tex-fmt, annotating and printing the diff                                                                                                                            |
| `scripts/list-packages.sh`             | Runs in a full TeX Live image; rewrites the package list from what the build used                                                                                                                                                                       |
| `scripts/commit-package-list.sh`       | Commits a changed package list and pushes it: replayed onto a branch that moved during the build, or sent to a new branch where the branch refuses direct pushes                                                                                        |
| `scripts/publish-release.sh`           | Attaches the PDF to a `build-<short SHA>` release                                                                                                                                                                                                       |
| `tests/`                               | Test documents, one per failure mode seen in real projects (`tests/format` is deliberately not formatted), and script tests: `tests/commit-package-list/test.sh` runs against a local bare repository, `tests/publish-release/test.sh` with a stub `gh` |
| `.github/workflows/ci.yml`             | Builds every test document on TeX Live 2016 and latest, runs the script tests and shellcheck over `scripts/` and `tests/`, ending in the `ci gate` check                                                                                                |
| `.github/workflows/release-please.yml` | Release PRs, tags and the changelog                                                                                                                                                                                                                     |
| `.github/workflows/checks.yml`         | markdownlint, mdformat and atdr's conventions check, from atdr/github-boilerplate; plus shellcheck on `scripts/` and actionlint on the workflows                                                                                                        |
| `.github/actionlint.yaml`              | actionlint config: ignores `job.workflow_sha` in `build.yml`, which actionlint does not know yet. Drop it once a release does                                                                                                                           |
| `.github/workflows/pull-request.yml`   | Conventional Commit types for each commit and the PR title, from atdr/github-boilerplate                                                                                                                                                                |

## How callers use it

```yaml
jobs:
  build:
    uses: atdr/latex-build/.github/workflows/build.yml@v1
    permissions:
      contents: write
    with:
      root_file: main.tex
      engine: -xelatex
      texlive_version: "2019"
```

Inputs (see `build.yml` for all of them):

- `root_file`: root `.tex` file. It may be in a subdirectory; latexmk still runs from the repository root, as Overleaf does, and writes its outputs (log, PDF) there.
- `engine`: latexmk engine flag: `-pdf` (pdfLaTeX, Overleaf's default), `-xelatex` or `-lualatex`. It overrides any `.latexmkrc`.
- `texlive_version`: TeX Live release year as a string (e.g. `"2017"`), or `latest`. A past year installs from its frozen `tlnet-final` archive on the Utah historic mirror, or Chemnitz's when Utah cannot be reached (and the full-install job uses its `TL<year>-historic` image); the current year has neither yet, so it installs from the mirrors like `latest`.
- `lint`, `annotate_warnings` and `fail_on_warnings` (all off by default): report chktex findings (annotated on their file and line) and the final LaTeX log's warnings (undefined references and citations, overfull boxes, missing characters, font and package warnings; annotated on the run) in the job summary. `fail_on_warnings` then fails the job after the PDF is published. The count is the workflow's `warnings` output.
- `format_check` and `tex_fmt_version`: check in a separate `format` job that the tracked `.tex`, `.cls` and `.sty` files under the root file's directory are formatted as [tex-fmt](https://github.com/WGUNDERWOOD/tex-fmt) would format them (with the repository's `tex-fmt.toml`, if any). The job fails when one is not; the PDF is built and published regardless.
- `texlive_version_override` and `update_packages`: pass through the caller's manual-run inputs. A run with another TeX Live version regenerates the package list for that version (package names differ between releases), and never commits it.

Callers use the major version tag (`@v1`), which the release workflow moves to each new `v1.x.y` release, so fixes reach every document without a change there. Dependabot (`package-ecosystem: github-actions`) in each caller opens a PR when a new major version is released. An exact tag (`@v1.2.3`) also works, to freeze a document's build.

### Where the scripts come from

A called workflow cannot use `./` paths into its own repository: those resolve in the caller's checkout. So each job fetches this repository at `job.workflow_sha` (the commit of this workflow that the caller's `@v1` resolved to, not the caller's own) into `$RUNNER_TEMP/latex-build` (outside the workspace, where `git clean` and the build cannot touch it) and runs the scripts from there. The scripts therefore always match the workflow running them, with no version to keep in step. `build_ref` overrides that ref, for debugging only.

## Build flow

Each run has two jobs in sequence:

1. **`build_latex`** (about 10 s once the install is cached)
   - If the package list is missing, `update_packages` is set, or the run overrides the TeX Live version, it skips compiling and flags `update_packages`.
   - Otherwise it installs the listed packages (`zauguin/install-texlive`, cached per list and release), sets up fonts and compiles:
     - success: publishes the PDF;
     - a missing file or program that a TeX Live package provides, or a font `fontspec` cannot find by name: flags `update_packages`;
     - any other failure with a PDF still produced (e.g. a figure missing from the repository, a BibTeX "no citations" error, an xdvipdfmx error, a LaTeX error that does not stop the PDF from being written): publishes the PDF anyway, as Overleaf would, with a warning on the release and the run;
     - a failure with no PDF: the job fails.
2. **`update_packages`** (only when flagged; about 2.5 min)
   - compiles in the full `texlive/texlive` image, where `list-packages.sh` rewrites the package list;
   - deletes that build's outputs, installs only the new list and compiles again, which verifies the list; a file, program or font still missing there is not a missing package, so a PDF that came out is published with a warning (`PACKAGE_LIST_REGENERATED`);
   - commits the list if it changed (a font that no TeX Live package has adds nothing to it, so a run flagged only for one commits nothing; not on runs with another TeX Live version, nor for a tag, nor when `commit_package_list` is false), then publishes the PDF.

- **Checks:** with `lint` or `annotate_warnings`, whichever job compiled last runs `check-quality.sh` after compiling, then publishes as usual; "Fail on warnings" is the job's last step.
- **Publishing:** on the default branch the PDF is attached to a release tagged `build-<short SHA>`, which does not expire. Rebuilding the same commit replaces the PDF and updates the notes. On other branches, or with `publish_release: false`, the PDF is uploaded as the `pdf` artifact of the run. When a build fails or compiles with errors, its `.log` files are uploaded as the `run-log` artifact.
- **Workflow commits:** the list commit is made with the caller's `GITHUB_TOKEN`, so it does not trigger another run. The run that made it has already built and published the PDF with that list.
- **Protected branches:** where a ruleset or branch protection refuses direct pushes (GitHub's `GH013` or `GH006` in the push output), the commit goes to a new branch, `chore/update-texlive-packages-<run id>-<attempt>-<hash>`, where the hash (of the package list's path) keeps apart the lists of a caller that builds several documents in one run, and the run warns, with a link to open the pull request in the job summary. It does not open the pull request itself: that needs the caller's "Allow GitHub Actions to create pull requests" setting, which many leave off. A push made with `GITHUB_TOKEN` starts no workflow, so the new branch builds nothing until the pull request is opened.

## How the package list is generated

`list-packages.sh` compiles in the full TeX Live image for the selected year, then maps everything the build used to the TeX Live package that provides it, using the image's `tlpkg/texlive.tlpdb`:

- files TeX read (`INPUT` lines of latexmk's `.fls` record);
- files found through kpathsea (`KPATHSEA_DEBUG=32`), which covers fonts XeTeX and xdvipdfmx load (these are not in the `.fls`), format builds and `kpsewhich` lookups;
- formats loaded (`execute AddFormat name=…` in the tlpdb);
- programs latexmk ran (its `Run number N of rule '…'` messages) and latexmk itself.

The list is rewritten from scratch, so unused packages are dropped as well as missing ones added. It is tied to `texlive_version`: package names and dependencies differ between releases (e.g. TeX Live 2016 needs `lm` listed, while later releases also need `l3kernel`).

## Changing things

- **Test in Actions:** there is no local equivalent of the runner. Push a branch and open a PR; `ci.yml` builds every test document on TeX Live 2016 and latest, since installers, latexmk and log formats differ between years. Add a test document for any new failure mode.
- **Releases:** merge to `main` with Conventional Commit messages; release-please opens a release PR, and merging it tags `vX.Y.Z` and moves `vX` to it. Do not hand-edit `CHANGELOG.md`, and do not move `vX` by hand. Every `fix:` or `feat:` merged to `main` reaches all callers on the next release, so keep changes that callers do not see as `ci:`, `test:`, `docs:` or `chore:`.
- **Dependabot PRs** are titled `fix:`, since most bump actions that `build.yml` runs in callers. Patch and minor bumps merge themselves once green (`auto-merge.yml`). A commit that touches only workflows callers never run (`auto-merge.yml`, `checks.yml`, `ci.yml`, `pull-request.yml`, `release-please.yml`) cuts no release whatever its prefix: `release-please-config.json` lists them in `exclude-paths`. Add a new repo-only workflow there too.
- **Breaking changes** (a renamed or removed input, a changed default): mark the commit `feat!:` or add `BREAKING CHANGE:` to its body, so callers get a major version.

## Conventions

- **Git workflow:** GitHub Flow. Branch off `main`, open a PR, merge once the gates pass. The `main` ruleset requires `ci gate`, `checks gate` (markdownlint, mdformat, atdr's conventions check, shellcheck and actionlint) and `pull-request gate` (Conventional Commit types for each commit and the PR title). `checks.yml` and `pull-request.yml` come from [atdr/github-boilerplate](https://github.com/atdr/github-boilerplate), pinned by tag.
- **Line length:** code (YAML, shell) wraps at 80 columns. Markdown is not hard-wrapped: one line per paragraph or list item. mdformat pads tables (`wrap = "keep"` in `.mdformat.toml`), and markdownlint's line length rule is off for the same reason.
- **Commits and PR titles:** [Conventional Commits](https://www.conventionalcommits.org/). They are the changelog: `fix:` for a build behaviour fix, `feat:` for a new input or capability, `docs:`, `ci:` and `test:` for changes callers do not see. The workflow's own list commits in callers use `chore: update TeX Live package list`.

## Pitfalls

These already caused failures; keep them in mind when changing the scripts:

- **Historic installs over HTTPS:** older installers (e.g. 2016) cannot download over HTTPS, so historic repositories use `http://`. tlmgr still verifies the repository's signature (`(verified)` in the log).
- **Choosing a past release's sources:** `select-texlive.sh` decides from the year, never from a failed download, whether a release is past. Each probe (the installer on each historic mirror, the image tag on Docker Hub) retries with backoff, and a past release whose archive or image cannot be reached fails the step with an error rather than quietly using `latest`. Last year's release is the exception: it stays current until the next release (usually in spring), so a definite 404 from every mirror there means current; a mirror that cannot be reached fails the step unless another has the archive. In the window where its `tlnet-final` exists but its `TL<year>-historic` image does not yet, the list is generated in `latest`, a later release, so `same_release` is false and the list is not committed. `HISTORIC_MIRRORS`, `IMAGE_TAGS_API`, `CURRENT_YEAR` and the `PROBE_*` variables override the defaults, for testing.
- **Log parsing in `compile.sh`:** TeX wraps log lines at 79 characters; `compile.sh` sets `max_print_line` to stop this, to 10000: BibTeX reads it too, and from 20000 (its buffer size) refuses to run at all, printing `3 is a bad bad`. With `-file-line-error`, errors start `./file.tex:N:` rather than `!`, and font errors lose the backslash before the font name, so patterns must accept both forms.
- **Errors that still produce a PDF:** Overleaf runs latexmk with `-f` and serves whatever PDF comes out. Both `compile.sh` and `list-packages.sh` pass `-f` too (without it a XeLaTeX build stops before xdvipdfmx and leaves only an `.xdv`), and both accept a non-zero exit when the PDF exists. latexmk still exits non-zero after `-f`, which is how `compiled_with_errors` is detected.
- **Hyphenation packages in the list:** the TeX Live 2016 image builds formats on first use, and that build reads every language's hyphenation patterns. `list-packages.sh` therefore compiles once untraced before recording.
- **Leftover files from the full build:** its outputs are owned by root, and latexmk could reuse its PDF, so `update_packages` changes their owner and runs `git clean` before verifying the new list.
- **Token exposure:** checkouts use `persist-credentials: false`, so the token is not on disk while TeX and the scripts run. Only the commit step (which pushes with `GH_TOKEN`) and the publish step receive it; keep new steps that way.
- **Pinned actions and downloads:** every `uses:` in every workflow, reusable workflows from `atdr/github-boilerplate` included, is a full 40 character commit SHA with the exact version in a trailing comment (`uses: actions/checkout@<sha> # v7.0.1`). Any action in a job can read its token, and a tag can be moved to a malicious commit, so a tag pin would reach every caller's `contents: write` jobs at once. Dependabot updates SHA pins and rewrites the comment, and its cooldown only protects pins like these. Resolve a SHA with `git ls-remote https://github.com/<owner>/<repo> 'refs/tags/*'`, using the peeled `^{}` line of an annotated tag. Downloaded binaries need the same: `check-format.sh` verifies the default tex-fmt release against a recorded SHA-256 (a caller's own `tex_fmt_version` is skipped with a notice), so bumping the default means updating `default_version` and `default_sha256` together, from the asset on the release page.
- **Failure handling in `build_latex`:** its compile step uses `continue-on-error` so that a missing package can hand over to `update_packages`. Only a failure that leaves no PDF and flags no missing package is re-raised, by the "Fail on other errors" step.
- **Names without an extension:** `\includegraphics{logo}` reports `logo` missing, and many TeX Live packages have a `logo.png` or `logo.asy` among their documentation. `provider()` in `compile.sh` therefore counts only files under a tree kpathsea searches (`tex/`, `fonts/`, `bibtex/` and so on, not `doc/` or `source/`), and matches a name without an extension only with one TeX adds for it (`.tex`, a font or a graphics extension). Otherwise a missing figure starts a pointless `update_packages` run.
- **What counts as a missing package:** `compile.sh` reads three places. The `.log` has the files TeX could not find and the fonts `fontspec` could not find by name (`The font "EB Garamond" cannot be found`, on the error line or a `(fontspec)` continuation line). Each `.blg` has the BibTeX styles and databases BibTeX could not open (`I couldn't open style file IEEEtran.bst`); one in the repository is not looked up. latexmk's output (copied to a file under `RUNNER_TEMP`) has the programs it could not run (`sh: 1: biber: not found`, or Perl's `Can't exec`), including the engine after a change of `engine`; `program_provider()` looks those up by their `bin/<platform>/` file. A font name names no file, so it flags `update_packages` without a package: if no TeX Live package has the font, the regenerated list matches the committed one and the PDF is published as before. Nothing is flagged in `update_packages` (`PACKAGE_LIST_REGENERATED`), so a run regenerates at most once.
- **Fonts outside TeX Live:** Overleaf ships Ubuntu's system fonts, and documents load some of them by name. `install-system-packages.sh` installs the ones seen so far: Microsoft's core fonts (`ttf-mscorefonts-installer`, EULA pre-accepted via `debconf-set-selections`) for names like Arial, and `fonts-inconsolata`, since TeX Live's Inconsolata is the zi4 variant named `Inconsolatazi4`. They are not part of TeX Live, so `list-packages.sh` cannot list them; they are installed unconditionally instead. It runs on the Ubuntu runner only: the full TeX Live image's Debian has `ttf-mscorefonts-installer` only in `contrib`, which is not enabled (and old historic images have no live apt repositories at all), so `update_packages` mounts the directories in `SYSTEM_FONT_DIRS` into the container read-only. Add a package there and its directory to `SYSTEM_FONT_DIRS` when a document needs another system font.
- **Fonts TeX Live does ship (Inconsolata, Fira Sans, EB Garamond, etc.):** they sit as files under the TeX Live tree, which fontconfig does not search until told to. `setup-fonts.sh` registers `texmf-dist/fonts/{opentype,truetype}` with fontconfig, both on the runner and at the start of `list-packages.sh` in the full image. It writes only a fontconfig file, so it needs no package manager. It leaves out `fonts/type1`: fonts that also ship as Type 1 (FontAwesome, Lato, Source Code Pro) could then resolve to the `.pfb`, which xdvipdfmx cannot embed (`pdf_ref_obj(): passed invalid object`).
- **Workflow files and `GITHUB_TOKEN`:** release-please runs with `GITHUB_TOKEN`, which may not change files under `.github/workflows/` ("Error adding to tree"). Keep version strings out of workflow files, so release PRs never need to touch them.
- **EPS figures:** xdvipdfmx converts them by running TeX Live's `rungs`, which runs the system `gs`. The runner has no Ghostscript, so `install-system-packages.sh` installs `ghostscript`. The generated package list does not cover `rungs` either (it records the programs latexmk runs, not those xdvipdfmx starts): TeX Live 2016 then has no `rungs`, and recent releases have the launcher without its script. `setup-rungs.sh` therefore writes a `rungs` that runs `gs` into TeX Live's bin directory, as TeX Live's own does on Unix, and does nothing where xdvipdfmx is not installed (a pdfLaTeX or LuaLaTeX package list has none), since `dirname` of an empty path is `.` and it would otherwise write `rungs` into the caller's checkout. Without all this the figure is dropped and xdvipdfmx fails with `pdf_ref_obj(): passed invalid object` (or `pdf_link_obj()`). The full TeX Live image has both.
- **EPS figures under pdfLaTeX:** `graphics` converts each one to PDF by running `repstopdf`, through pdfTeX's restricted shell escape, which then runs the system `gs`. That run is not in the `.fls`, not a kpathsea lookup and not a latexmk rule, so `list-packages.sh` adds `bin/<arch>/repstopdf` to what it maps whenever the build read `epstopdf-base.sty` or `epstopdf.sty`, and lists its owner (`epstopdf`). Without it TeX Live 2016 has no `repstopdf` (its `epstopdf-base.sty` comes from `oberdiek`, which does not depend on `epstopdf`), so the converted `figure-eps-converted-to.pdf` is never written and the compile fails.
- **Tests that must compile cleanly** set `fail_on_errors`, since the Overleaf-style tolerance would otherwise publish a PDF that is missing a figure and still pass.
- **Executable bit:** the workflow runs each script directly, so every file in `scripts/` must be committed as `100755` (`git ls-files -s scripts`).
- **chktex is not in the package list:** `check-quality.sh` installs it with `tlmgr` when `lint` is on, after the list has been used, so linting never changes the list a document commits.
- **Log warnings have no file:** TeX's log names a warning's input line but not reliably its file (that needs tracking the log's parentheses), so log warnings are annotated on the run, not on a file. Underfull boxes are left out: nearly every document has some, and they would drown the rest.
- **tex-fmt versions:** formatting can change between tex-fmt releases, so a document's pre-commit hook and its CI check must use the same one. `check-format.sh` pins a default; callers whose hook pins another set `tex_fmt_version` to match. When bumping the default, bump `atdr/latex-boilerplate`'s hook `rev` too.
- **`.bib` files are not format-checked:** they are usually exported from a reference manager, so reformatting them only creates churn on the next export.
- **A hung compile:** the compile and package-listing steps have a `timeout-minutes` well above their normal duration, so a compile that hangs (rather than erroring) fails the job instead of running until the runner's own limit.
