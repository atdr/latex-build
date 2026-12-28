# latex-build

[![GitHub release](https://img.shields.io/github/v/release/atdr/latex-build?style=flat-square&label=release)](https://github.com/atdr/latex-build/releases)
[![GitHub last commit](https://img.shields.io/github/last-commit/atdr/latex-build.svg?style=flat-square)](https://github.com/atdr/latex-build)
[![CI](https://img.shields.io/github/actions/workflow/status/atdr/latex-build/ci.yml?branch=main&style=flat-square&label=ci)](https://github.com/atdr/latex-build/actions/workflows/ci.yml)

A reusable GitHub Actions workflow that compiles a LaTeX document to PDF on every push and publishes it as a GitHub release, much as Overleaf would build it.

- Installs only the TeX Live packages the document uses, from any TeX Live release since 2016 or the latest one, and works out that list itself.
- Loads fonts by name through `fontspec`, both those TeX Live ships and Microsoft's core fonts such as Arial.
- Builds glossaries and nomenclature with no setup, using the same latexmk rules as Overleaf.
- Publishes a PDF even when the build reports errors, as Overleaf does, with a warning on the release.

To start a new document, use the [`atdr/latex-boilerplate`](https://github.com/atdr/latex-boilerplate) template, which calls this workflow with every file in place.

## Usage

Add `.github/workflows/compile.yml` to the document's repository:

```yaml
name: compile

on:
  push:
  workflow_dispatch:
    inputs:
      texlive_version:
        description: TeX Live version (e.g. 2017), for this run only
        required: false
      update_packages:
        description: Regenerate texlive-packages.txt
        type: boolean
        default: false

jobs:
  build:
    uses: atdr/latex-build/.github/workflows/build.yml@v1
    permissions:
      contents: write
    with:
      root_file: main.tex
      engine: -xelatex
      texlive_version: latest
      texlive_version_override: ${{ inputs.texlive_version }}
      update_packages: ${{ inputs.update_packages || false }}
```

`@v1` follows every 1.x release, so fixes arrive without any change in the document's repository. Add `.github/dependabot.yml` too, so a new major version (with breaking changes) arrives as a PR:

```yaml
version: 2
updates:
  - package-ecosystem: github-actions
    directory: /
    schedule:
      interval: weekly
    commit-message:
      prefix: ci
```

[`atdr/latex-boilerplate`](https://github.com/atdr/latex-boilerplate) is a template repository with both files in place.

Each build on the default branch is published as a release tagged `build-<short SHA>` with the PDF attached. Its title names the document, the commit and the commit's date, as in `main: Build e1ee835 (2026-12-27)`; a title you change by hand stays as you wrote it. Its notes name the branch, the commit and the TeX Live release that built it, as a year (`TeX Live 2026`) also when `texlive_version` is `latest`. On other branches the PDF is attached to the workflow run as the `pdf` artifact.

### The latest PDF

`https://github.com/<owner>/<repo>/releases/latest/download/main.pdf` always downloads `main.pdf` (or the PDF named after your root file) from the repository's latest release, so it is a link you can share. In a private repository it works only for people with access.

By default the latest release is the last build, even one that compiled with errors. Set `prerelease_on_errors: true` to publish such a build as a prerelease instead, which GitHub never treats as the latest: the link then stays on the newest build without errors. If the release that becomes a prerelease was the latest, because another document published to it first or because its commit was built again, the newest release of this workflow without errors becomes the latest instead. If the latest release is another one, such as one you made yourself, it stays the latest. If several jobs build documents of one repository, set it in each of them, since their PDFs share one release. The PDF is marked "(compiled with errors)" on the release. When a rebuild of the same commit is clean, the release becomes an ordinary one again. Until the first clean build there is no latest release, and the link finds nothing.

With or without it, a build of an older commit that is published after a newer one does not become the latest.

### Deleting old releases

Every build on the default branch adds a release and a tag, and by default none is ever deleted. Set `keep_releases: 20`, for example, to keep the 20 newest releases of each PDF and delete older ones, with their tags, after each build without errors. **A deleted release and its PDF cannot be restored.**

- Only the workflow's own releases are deleted: those tagged `build-<short SHA>` that `github-actions[bot]` made. The latest release and the one just published always stay, and so does the newest other release of each PDF, so `1` keeps two. A release that holds any file other than PDFs stays too.
- To keep a version for good, such as one you submitted, make a release of your own for it and attach the PDF.
- Prereleases do not count towards the number, so with `prerelease_on_errors` builds with errors never push out a clean one. Without it, builds with errors are ordinary releases and do count.
- When several documents share a repository, a release stays as long as it holds one of the newest copies of any PDF. Give each job the same number, since a job with a lower one deletes by that.
- One run deletes at most 50 releases. If there are more, later runs delete the rest.

## The package list

The first run generates `texlive-packages.txt` and commits it. After that, the list is regenerated and committed automatically when the compile is missing a file or program that a TeX Live package provides, or a font loaded by name with `fontspec`. That covers new packages, BibTeX styles, fonts and tools (such as `biber`) in the document, and a new `root_file`.

The list also records what it was generated for, in a comment line such as `# TeX Live 2019, engine -xelatex`, and is regenerated when that no longer matches the build: after a change of `engine`, a change of `texlive_version`, when you turn on `shell_escape`, or, with `latest`, once TeX Live moves to a new release. The release compared is the one actually installed, so a list generated with `latest` in 2026 still matches a later switch to `texlive_version: "2026"`. A list that cannot be installed at all (a package renamed in a new release, for example) is regenerated too, with a warning on the run. A list without that line, as written before this check existed, counts as matching until it is next regenerated, except when `shell_escape` is on. A run whose `texlive_version_override` names a release other than `texlive_version` regenerates the list for that run only, and never commits it.

To drop packages the document no longer uses, run the workflow manually (Actions tab → the workflow → Run workflow) with its `update_packages` input ticked. Automatic regeneration only happens when something above calls for it, so they otherwise stay listed.

Where the branch does not accept direct pushes (a ruleset or branch protection requiring pull requests, as `main` often does), the new list is pushed to a branch of its own instead, `chore/update-texlive-packages-<branch built>-<hash of the list's path>`, and the run's summary links to its pull request, or to the page that opens one. Later runs reuse that branch, replacing the workflow's own commit when the list changes. They never overwrite a commit someone else made there. A list replaced while its pull request is open does not start that pull request's checks, since GitHub starts no workflow for the workflow's own pushes: close and reopen the pull request to run them. Until the pull request is merged, every run regenerates the list again.

To have that pull request opened for you, add a second job to the workflow that calls this one, where `build` is the name of the job that builds the document:

```yaml
  package-list-pull-request:
    needs: build
    # Also when the build failed after pushing the list
    if: ${{ !cancelled() && needs.build.outputs.package_list_branch }}
    uses: atdr/latex-build/.github/workflows/open-pull-request.yml@v1
    permissions:
      contents: read
      pull-requests: write
    with:
      branch: ${{ needs.build.outputs.package_list_branch }}
```

Also turn on "Allow GitHub Actions to create and approve pull requests" in the repository's Settings → Actions → General. While it is off, the run only warns and links to the page that opens one. GitHub does not run the checks of a pull request opened this way by itself: approve them on the pull request if it asks, or close and reopen it. If you close one without merging it, no other is opened for the same commit.

A run triggered by `pull_request` or `pull_request_target` never commits the list: the first builds a merge commit and the second the base branch, not the pull request's own branch. It still builds the PDF with the regenerated list and leaves a notice saying so, but each such run regenerates the list again. To keep it, let a run on the branch itself commit it: a push to the branch, or a manual run with `update_packages` on it.

## Glossaries and nomenclature

latexmk has no rule of its own for a glossary (`glossaries`, `glossaries-extra`) or a nomenclature (`nomencl`). Overleaf adds them, and so does this workflow: it runs `makeglossaries` (which runs `makeindex`, or `xindy` with that package option) and `makeindex` where the document needs them, and puts them in the package list.

A `.latexmkrc` or `latexmkrc` at the root of the repository still applies, and its own rules win. A rule there for `glo` to `gls` or `acn` to `acr` replaces both of the workflow's glossary rules, and one for `nlo` to `nls` replaces its nomenclature rule. `remove_cus_dep` there has no effect on the workflow's rules, which are added after the file is read.

Glossaries that use `xindy` need TeX Live 2021 or later. The `xindy` of earlier releases needs a system library that the runner no longer has, so the PDF is published without the glossary and with a warning.

## Output directory

The workflow needs the PDF and the log at the root of the repository, named after `root_file`. So `$out_dir` and `$aux_dir` in a `.latexmkrc` have no effect, as on Overleaf. A document that names such a directory in its own source, for example as `minted`'s `outputdir`, has to do without it. Other settings that move or rename the PDF, such as `$jobname` or `$do_cd`, fail the build with an error that says so.

## Shell escape

Some packages run other programs while the document compiles: `minted` runs Pygments, `svg` runs Inkscape and `gnuplottex` runs Gnuplot. Overleaf allows this. Here it is off unless you set `shell_escape: true`, together with the programs the document needs:

```yaml
    with:
      shell_escape: true
      system_packages: python3-pygments
```

**With `shell_escape: true`, the document can run any command on the runner.** That includes every `.tex`, `.sty` and `.cls` file in the repository. A command can change what the job's later steps do, and those steps hold a token that can write to the repository. So turn it on only if you trust everyone who can change the document with write access to the repository. This is why it is off by default, unlike on Overleaf.

**Turning it off does not make a document you do not trust safe to build.** latexmk also runs whatever commands a `.latexmkrc` in the repository contains, whether `shell_escape` is on or off. So never call this workflow from one triggered by `pull_request_target` that builds a pull request's own files.

`minted` in recent TeX Live releases works without it, since TeX Live allows the program it runs.

## Checks

Set `lint: true` and `annotate_warnings: true` to have chktex findings and LaTeX log warnings (undefined references, overfull boxes and the like) reported as annotations and in the job summary.

Set `format_check: true` to check, in a separate job, that the document is formatted with [tex-fmt](https://github.com/WGUNDERWOOD/tex-fmt); pair it with tex-fmt's pre-commit hook so files are formatted before they are pushed.

## Inputs

Every input is optional.

| Input                      | Default                | Meaning                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    |
| -------------------------- | ---------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `root_file`                | `main.tex`             | Root `.tex` file, relative to the repository. It may be in a subdirectory: latexmk still runs from the repository root, as Overleaf does, and writes the PDF and log there.                                                                                                                                                                                                                                                                                                                                                                                                |
| `engine`                   | `-pdf`                 | latexmk engine flag: `-pdf` (pdfLaTeX, Overleaf's default), `-xelatex` or `-lualatex`. It overrides any `.latexmkrc`.                                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| `texlive_version`          | `latest`               | TeX Live release year as a string (`"2017"`), from 2016 on, or `latest`. A past year installs from that release's frozen archive.                                                                                                                                                                                                                                                                                                                                                                                                                                          |
| `texlive_version_override` | empty                  | Build once with this release instead. Meant for a manual run's input, as in the example above. A run with another release regenerates the package list for it and never commits it.                                                                                                                                                                                                                                                                                                                                                                                        |
| `update_packages`          | `false`                | Regenerate the package list even if the build passes. Meant for a manual run's input.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| `package_list`             | `texlive-packages.txt` | Path of the package list: TeX Live packages to install, one per line.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| `commit_package_list`      | `true`                 | Commit a regenerated package list to the branch. With `false` the run builds with the new list but does not commit it, so a list that is missing or [no longer matches the build](#the-package-list) is regenerated in every run, which adds about two and a half minutes each time, until a new one is committed.                                                                                                                                                                                                                                                         |
| `publish_release`          | `true`                 | Publish the PDF as a `build-<short SHA>` release on the default branch. With `false`, or on any other branch, the PDF is attached to the run as the `pdf` artifact instead.                                                                                                                                                                                                                                                                                                                                                                                                |
| `prerelease_on_errors`     | `false`                | Publish a PDF that compiled with errors as a prerelease, so that the repository's latest release stays the last clean build (see [The latest PDF](#the-latest-pdf)).                                                                                                                                                                                                                                                                                                                                                                                                       |
| `keep_releases`            | `0`                    | Keep this many of the newest releases of each PDF, and delete older ones the workflow made, with their tags. `0` keeps them all. Read [Deleting old releases](#deleting-old-releases) before you set it.                                                                                                                                                                                                                                                                                                                                                                   |
| `fail_on_errors`           | `false`                | Fail the job instead of publishing a PDF that compiled with errors. Overleaf publishes it, and so does this workflow by default.                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| `lint`                     | `false`                | Run chktex on the root file and the files it inputs, and report its findings as annotations on those lines and in the job summary.                                                                                                                                                                                                                                                                                                                                                                                                                                         |
| `annotate_warnings`        | `false`                | Report the warnings in the final LaTeX log (undefined references and citations, overfull boxes, missing characters, font and package warnings) as annotations on the run and in the job summary.                                                                                                                                                                                                                                                                                                                                                                           |
| `fail_on_warnings`         | `false`                | Fail the job when `lint` or `annotate_warnings` found anything. The PDF is still published first.                                                                                                                                                                                                                                                                                                                                                                                                                                                                          |
| `format_check`             | `false`                | Check, in a separate `format` job, that the tracked `.tex`, `.cls` and `.sty` files under the root file's directory are formatted as tex-fmt would format them, with the repository's `tex-fmt.toml` if there is one. Fails that job, not the build.                                                                                                                                                                                                                                                                                                                       |
| `tex_fmt_version`          | empty                  | tex-fmt release for `format_check` (`"0.5.7"`). Set it to the `rev` of the document's pre-commit hook, since formatting can change between releases. Empty uses the version this workflow pins.                                                                                                                                                                                                                                                                                                                                                                            |
| `system_packages`          | empty                  | Extra apt packages the document needs from the system, separated by spaces: `python3-pygments` for `minted`, `inkscape` for the `svg` package, or a font family such as `fonts-noto-cjk`. Installed on the runner after the defaults (Ghostscript and, unless `system_fonts` is `false`, Microsoft's core fonts and Inconsolata), without their recommended packages. A name that is not a valid apt package name fails the build. The full TeX Live image that regenerates the package list sees the fonts among them, and with `shell_escape` installs the packages too. |
| `system_fonts`             | `true`                 | Install the fonts Overleaf has and TeX Live lacks: Microsoft's core fonts (Arial, Times New Roman and so on) and Inconsolata. Set it to `false` for a document that loads neither by name, such as any pdfLaTeX one, for a faster build that does not depend on SourceForge, where the core fonts are downloaded from until they are in the repository's Actions cache. Ghostscript is installed either way.                                                                                                                                                               |
| `shell_escape`             | `false`                | Let the document run any command on the runner, as `minted`, `svg` and `gnuplottex` need. Read [Shell escape](#shell-escape) before you set it.                                                                                                                                                                                                                                                                                                                                                                                                                            |
| `artifact_suffix`          | empty                  | Appended to the names of the run's artifacts (`pdf`, `run-log`), to keep them apart when one run builds several documents.                                                                                                                                                                                                                                                                                                                                                                                                                                                 |
| `build_ref`                | empty                  | Ref of `atdr/latex-build` whose scripts to run. Empty runs the scripts from the same commit as the workflow. For debugging this repository only.                                                                                                                                                                                                                                                                                                                                                                                                                           |

The calling job needs `permissions: contents: write` whatever the inputs say, even with `publish_release: false` and `commit_package_list: false`. The jobs in `build.yml` request it up front, and GitHub refuses to start a called workflow that asks for more than its caller grants.

## Outputs

Later jobs in the calling workflow read these as `needs.build.outputs.<name>`, with `build` replaced by the calling job's ID. Each comes from whichever job compiled last.

| Output                 | Meaning                                                                                                                                    |
| ---------------------- | ------------------------------------------------------------------------------------------------------------------------------------------ |
| `warnings`             | Number of findings from `lint` and `annotate_warnings`, or empty when neither is on.                                                       |
| `pdf_name`             | File name of the PDF, such as `main.pdf`, or empty when none was built.                                                                    |
| `artifact_name`        | Name of the run artifact holding the PDF (`pdf` plus `artifact_suffix`), or empty when the PDF went to a release instead.                  |
| `release_tag`          | Tag of the release holding the PDF (`build-<short SHA>`), or empty when none was published.                                                |
| `release_url`          | Web page of that release, or empty when none was published.                                                                                |
| `compiled_with_errors` | `true` when the PDF was published although the compile reported errors, otherwise `false`.                                                 |
| `package_list_updated` | `true` when the run regenerated the package list and it differs from the repository's, whether or not it was committed, otherwise `false`. |
| `package_list_branch`  | The branch that holds the new list, where the branch built refuses direct pushes, or empty.                                                |

For example, to link each published PDF from its commit:

```yaml
jobs:
  build:
    uses: atdr/latex-build/.github/workflows/build.yml@v1
    permissions:
      contents: write

  link:
    needs: build
    if: ${{ needs.build.outputs.release_url }}
    runs-on: ubuntu-latest
    permissions:
      contents: write
    steps:
      - name: Comment on the commit
        env:
          GH_TOKEN: ${{ github.token }}
          URL: ${{ needs.build.outputs.release_url }}
          PDF: ${{ needs.build.outputs.pdf_name }}
        run: >-
          gh api "repos/$GITHUB_REPOSITORY/commits/$GITHUB_SHA/comments"
          -f body="[$PDF]($URL)"
```

## Several documents in one repository

Call the workflow once per document, as separate jobs. Give each its own `package_list`, since the list describes one document, and its own `artifact_suffix`, since artifact names must be unique within a run:

```yaml
jobs:
  paper:
    uses: atdr/latex-build/.github/workflows/build.yml@v1
    permissions:
      contents: write
    with:
      root_file: paper/paper.tex
      package_list: paper/texlive-packages.txt
      artifact_suffix: -paper
      update_packages: ${{ inputs.update_packages || false }}

  slides:
    uses: atdr/latex-build/.github/workflows/build.yml@v1
    permissions:
      contents: write
    with:
      root_file: slides/slides.tex
      engine: -xelatex
      package_list: slides/texlive-packages.txt
      artifact_suffix: -slides
      update_packages: ${{ inputs.update_packages || false }}
```

Both PDFs are attached to the same `build-<short SHA>` release, each named after its root file, so give the root files different names. The release's title names every PDF in it, as in `paper, slides: Build e1ee835 (2026-12-27)`; from five on, it names the first three and counts the rest (`cover, cv, letter and 4 more`). The release notes are those of whichever document published last. When both lists change in one run, each job commits its own; where the branch refuses direct pushes, each goes to a branch of its own.

See [AGENTS.md](AGENTS.md) for the build flow and how the package list is generated.
