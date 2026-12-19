# latex-build

[![GitHub release](https://img.shields.io/github/v/release/atdr/latex-build?style=flat-square&label=release)](https://github.com/atdr/latex-build/releases)
[![GitHub last commit](https://img.shields.io/github/last-commit/atdr/latex-build.svg?style=flat-square)](https://github.com/atdr/latex-build)
[![CI](https://img.shields.io/github/actions/workflow/status/atdr/latex-build/ci.yml?branch=main&style=flat-square&label=ci)](https://github.com/atdr/latex-build/actions/workflows/ci.yml)

A reusable GitHub Actions workflow that compiles a LaTeX document to PDF on every push and publishes it as a GitHub release, much as Overleaf would build it.

- Installs only the TeX Live packages the document uses, from any TeX Live release since 2016 or the latest one, and works out that list itself.
- Loads fonts by name through `fontspec`, both those TeX Live ships and Microsoft's core fonts such as Arial.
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

Each build on the default branch is published as a release tagged `build-<short SHA>` with the PDF attached. On other branches the PDF is attached to the workflow run as the `pdf` artifact.

## The package list

The first run generates `texlive-packages.txt` and commits it. After that, the list is regenerated and committed automatically when the compile is missing a file or program that a TeX Live package provides, or a font loaded by name with `fontspec`. That covers new packages, BibTeX styles, fonts and tools (such as `biber`) in the document, a new `root_file` and a new `engine`.

Run the workflow manually (Actions tab → the workflow → Run workflow) with its `update_packages` input ticked after changing `texlive_version`: package names differ between releases, so installing the old list can fail before anything compiles.

A manual run also drops packages the document no longer uses; automatic regeneration only happens on a failure, so they otherwise stay listed.

Where the branch does not accept direct pushes (a ruleset or branch protection requiring pull requests, as `main` often does), the new list is pushed to a new branch instead, and the run's summary links to open the pull request that merges it.

A run triggered by `pull_request` or `pull_request_target` never commits the list: the first builds a merge commit and the second the base branch, not the pull request's own branch. It still builds the PDF with the regenerated list and leaves a notice saying so, but each such run regenerates the list again. To keep it, let a run on the branch itself commit it: a push to the branch, or a manual run with `update_packages` on it.

Set `lint: true` and `annotate_warnings: true` to have chktex findings and LaTeX log warnings (undefined references, overfull boxes and the like) reported as annotations and in the job summary.

Set `format_check: true` to check, in a separate job, that the document is formatted with [tex-fmt](https://github.com/WGUNDERWOOD/tex-fmt); pair it with tex-fmt's pre-commit hook so files are formatted before they are pushed.

Set `system_packages` to extra apt packages, separated by spaces, that the document needs from the system: for example `python3-pygments` for `minted`, `inkscape` for the `svg` package, or a font family such as `fonts-noto-cjk`. They are installed on the runner after the defaults (Ghostscript, Microsoft's core fonts and Inconsolata), without their recommended packages, and a name that is not a valid apt package name fails the build. A font package added this way is visible to the build on the runner, but not yet to the full TeX Live image that regenerates the package list, so a font loaded by name may be reported missing there; [#42](https://github.com/atdr/latex-build/issues/42) closes that gap.

See [AGENTS.md](AGENTS.md) for the inputs, the build flow and how the package list is generated.
