# Changelog

## [1.6.0](https://github.com/atdr/latex-build/compare/v1.5.0...v1.6.0) (2027-01-02)


### Features

* name the documents in release titles ([#107](https://github.com/atdr/latex-build/issues/107)) ([0228e23](https://github.com/atdr/latex-build/commit/0228e23ab12d52656381838762841dcb268abb49))


### Bug Fixes

* correct the package list's pull request link for branch names with # or % ([#106](https://github.com/atdr/latex-build/issues/106)) ([6aa4a8b](https://github.com/atdr/latex-build/commit/6aa4a8b0bbc40d4f11708d5a7f71ec2f803ba5a5))
* do not publish an old PDF from the repository when the build makes none ([#118](https://github.com/atdr/latex-build/issues/118)) ([89fcc20](https://github.com/atdr/latex-build/commit/89fcc208725da254ef24b2c8a9b74ff9a9066640))
* install Metafont when a document uses a font that needs it, such as bbm ([#108](https://github.com/atdr/latex-build/issues/108)) ([a5947c4](https://github.com/atdr/latex-build/commit/a5947c40f590c778620488e7d58de460e697d2c0))
* put the PDF at the root when a .latexmkrc sets an output directory ([#119](https://github.com/atdr/latex-build/issues/119)) ([0cbe8ff](https://github.com/atdr/latex-build/commit/0cbe8ff6106ae0583a7a5df6b81bcac8b8a5bd96))

## [1.5.0](https://github.com/atdr/latex-build/compare/v1.4.0...v1.5.0) (2026-12-28)


### Features

* add a workflow that opens the pull request for a new package list ([#100](https://github.com/atdr/latex-build/issues/100)) ([aa02b18](https://github.com/atdr/latex-build/commit/aa02b188d9220a63eee8c17ac31f48cb842d0b3e))
* add keep_releases input, to delete old build releases ([#98](https://github.com/atdr/latex-build/issues/98)) ([a63ff53](https://github.com/atdr/latex-build/commit/a63ff534333e6e0cc9d01d0d56481bd186d5920c))
* add prerelease_on_errors input, so Latest stays on the last clean build ([#92](https://github.com/atdr/latex-build/issues/92)) ([4154f20](https://github.com/atdr/latex-build/commit/4154f20bd19a4a594f25b250ba6bafef6fa097c0))
* add shell_escape input, for minted, svg and gnuplottex ([#93](https://github.com/atdr/latex-build/issues/93)) ([5fa1f21](https://github.com/atdr/latex-build/commit/5fa1f21daba7b39516fe85d2cd218600ad776d5f))
* add system_fonts input, cache core fonts and use system fonts in list updates ([#87](https://github.com/atdr/latex-build/issues/87)) ([ac909eb](https://github.com/atdr/latex-build/commit/ac909eb2b31fcc9f562aa5a57c74ef4caeb798d9))
* build glossaries and nomenclature with Overleaf's latexmk rules ([#88](https://github.com/atdr/latex-build/issues/88)) ([5493c03](https://github.com/atdr/latex-build/commit/5493c037a0fa81edc7ee44da2aeab91b1960130e))
* reuse one branch for package list updates on protected branches ([#90](https://github.com/atdr/latex-build/issues/90)) ([466347b](https://github.com/atdr/latex-build/commit/466347bc5f6e4295f2f8004d321b7da62a927cd5))


### Bug Fixes

* bump actions/download-artifact from 8.0.1 to 8.0.2 ([#96](https://github.com/atdr/latex-build/issues/96)) ([c4d2b07](https://github.com/atdr/latex-build/commit/c4d2b079ba5edd7806f0c6864464a2bc209a2443))
* bump googleapis/release-please-action from 5.0.2 to 5.0.4 ([#95](https://github.com/atdr/latex-build/issues/95)) ([7a525e5](https://github.com/atdr/latex-build/commit/7a525e5c907e14d2be11406e451e6ca78265a564))
* keep unrelated packages out of the list when a font is not found ([#104](https://github.com/atdr/latex-build/issues/104)) ([7cbcf09](https://github.com/atdr/latex-build/commit/7cbcf0909caa17600ceebb3e6ec574ae1d9cb103))
* retry the build scripts and tex-fmt downloads when GitHub fails ([#99](https://github.com/atdr/latex-build/issues/99)) ([592a12f](https://github.com/atdr/latex-build/commit/592a12f1e4968af9412ca9f953366dceef216b2b))
* retry the full TeX Live image download when Docker Hub fails ([#97](https://github.com/atdr/latex-build/issues/97)) ([a4931ea](https://github.com/atdr/latex-build/commit/a4931ea9aac8543169ecebc60c9b5ec7acd2c367))

## [1.4.0](https://github.com/atdr/latex-build/compare/v1.3.3...v1.4.0) (2026-12-20)


### Features

* add a system_packages input for extra apt packages ([#78](https://github.com/atdr/latex-build/issues/78)) ([71d9247](https://github.com/atdr/latex-build/commit/71d9247faa2c750ae89dcda9dc086e58dd9536f4))
* expose the release, PDF and package list results as workflow outputs ([#79](https://github.com/atdr/latex-build/issues/79)) ([1320de2](https://github.com/atdr/latex-build/commit/1320de26db02e878349aa48571afa2d3cee996c1))
* name the actual TeX Live year in build release notes ([#83](https://github.com/atdr/latex-build/issues/83)) ([c5bdd68](https://github.com/atdr/latex-build/commit/c5bdd6858660f17a98b95c31e07b9a63e0878cc9))
* regenerate the package list when the TeX Live release or engine changes ([#82](https://github.com/atdr/latex-build/issues/82)) ([76bb812](https://github.com/atdr/latex-build/commit/76bb81289c9fc73bb289e82b44e5ea716e5ff886))

## [1.3.3](https://github.com/atdr/latex-build/compare/v1.3.2...v1.3.3) (2026-12-19)


### Bug Fixes

* bump googleapis/release-please-action from 5.0.0 to 5.0.2 ([#72](https://github.com/atdr/latex-build/issues/72)) ([4955442](https://github.com/atdr/latex-build/commit/49554429fb9e4e9c894498c0e30a0466af911ad2))
* bump the github-boilerplate group with 4 updates ([#71](https://github.com/atdr/latex-build/issues/71)) ([18c5192](https://github.com/atdr/latex-build/commit/18c519212d67939feb96d73a23a389c5b6ada9be))
* list epstopdf for EPS figures under pdfLaTeX ([#68](https://github.com/atdr/latex-build/issues/68)) ([49be876](https://github.com/atdr/latex-build/commit/49be876de9e62364f1ec9832b4512d9cc98ec8b9))
* pin actions and the tex-fmt download to immutable versions ([#61](https://github.com/atdr/latex-build/issues/61)) ([aa6a7d3](https://github.com/atdr/latex-build/commit/aa6a7d3331dd9d23d685099b773ee92d547c0a2c)), closes [#39](https://github.com/atdr/latex-build/issues/39)
* retry the Microsoft core fonts install when it fails transiently ([#60](https://github.com/atdr/latex-build/issues/60)) ([d2b62e2](https://github.com/atdr/latex-build/commit/d2b62e20cda91f33c86698e13e4df3988374976a))
* skip the package list commit on pull request runs ([#70](https://github.com/atdr/latex-build/issues/70)) ([e1a1aed](https://github.com/atdr/latex-build/commit/e1a1aed1f364c801bce5b8974b543f35d0479e57))
* stop a failed probe from selecting the wrong TeX Live source ([#62](https://github.com/atdr/latex-build/issues/62)) ([e9aca14](https://github.com/atdr/latex-build/commit/e9aca14e5fd0f179a6de08fc95a8768d3998073a))

## [1.3.2](https://github.com/atdr/latex-build/compare/v1.3.1...v1.3.2) (2026-11-28)


### Bug Fixes

* bump the github-boilerplate group with 4 updates ([#50](https://github.com/atdr/latex-build/issues/50)) ([0bcd685](https://github.com/atdr/latex-build/commit/0bcd6856e4de048b462a22f722064b67ef8c2d18))
* bump the github-boilerplate group with 4 updates ([#51](https://github.com/atdr/latex-build/issues/51)) ([e95055b](https://github.com/atdr/latex-build/commit/e95055bfdc175ee534035afa280aaade509fb815))
* keep package listing scratch files out of the caller's checkout ([#54](https://github.com/atdr/latex-build/issues/54)) ([3fe411e](https://github.com/atdr/latex-build/commit/3fe411ec5816adbf1dadc967c104c91dcddc95f5))
* publish the PDF when a missing file is not a TeX Live package ([#56](https://github.com/atdr/latex-build/issues/56)) ([13d3a12](https://github.com/atdr/latex-build/commit/13d3a123dddda5a3e82f1961d80163a0ecddc9f7))
* regenerate the package list for missing fonts, styles and programs ([#57](https://github.com/atdr/latex-build/issues/57)) ([9fcbb94](https://github.com/atdr/latex-build/commit/9fcbb941e3ddd6af1439f1db5f1edc0cd5de98a3))
* skip rungs setup when xdvipdfmx is not installed ([#53](https://github.com/atdr/latex-build/issues/53)) ([c4e8919](https://github.com/atdr/latex-build/commit/c4e8919d5f17469266363ba20412277ec0373e06)), closes [#33](https://github.com/atdr/latex-build/issues/33)

## [1.3.1](https://github.com/atdr/latex-build/compare/v1.3.0...v1.3.1) (2026-11-15)


### Bug Fixes

* bound each build job's runtime and read-only token by default ([#27](https://github.com/atdr/latex-build/issues/27)) ([3b137f9](https://github.com/atdr/latex-build/commit/3b137f9c237b125ca41849f2e9782edb8bbdcad8))

## [1.3.0](https://github.com/atdr/latex-build/compare/v1.2.2...v1.3.0) (2026-11-07)


### Features

* push the package list to a new branch where the branch is protected ([#25](https://github.com/atdr/latex-build/issues/25)) ([5554edd](https://github.com/atdr/latex-build/commit/5554edd4e9e1768da8115e749c48a103f06dd7c5))

## [1.2.2](https://github.com/atdr/latex-build/compare/v1.2.1...v1.2.2) (2026-10-31)


### Bug Fixes

* replay the package list commit when the branch moved during the build ([#23](https://github.com/atdr/latex-build/issues/23)) ([697e13e](https://github.com/atdr/latex-build/commit/697e13e91b8634c596dbcb42e893da4255f9a4d6))

## [1.2.1](https://github.com/atdr/latex-build/compare/v1.2.0...v1.2.1) (2026-10-30)


### Bug Fixes

* update the release when another run on the commit created it first ([#21](https://github.com/atdr/latex-build/issues/21)) ([54e90da](https://github.com/atdr/latex-build/commit/54e90da71856b73809a6dda81cf8b3ca82b86165))

## [1.2.0](https://github.com/atdr/latex-build/compare/v1.1.3...v1.2.0) (2026-09-29)


### Features

* add an optional tex-fmt format check ([#15](https://github.com/atdr/latex-build/issues/15)) ([750fe4c](https://github.com/atdr/latex-build/commit/750fe4c9bcdcc1accd0ee48c85270aaca7639d63))
* annotate chktex findings and LaTeX log warnings ([#14](https://github.com/atdr/latex-build/issues/14)) ([bfa2977](https://github.com/atdr/latex-build/commit/bfa2977eb15ac315df1d51798123daa0a1c59906))


### Bug Fixes

* regenerate the package list when overriding the TeX Live version ([#18](https://github.com/atdr/latex-build/issues/18)) ([666f1b9](https://github.com/atdr/latex-build/commit/666f1b9616e97e5ed7263b4be63492e27f0971b2))

## [1.1.3](https://github.com/atdr/latex-build/compare/v1.1.2...v1.1.3) (2026-09-29)


### Bug Fixes

* install Ghostscript on the runner for EPS figures ([#12](https://github.com/atdr/latex-build/issues/12)) ([78c7c6d](https://github.com/atdr/latex-build/commit/78c7c6de977160cc6f017c3a337ba31c2df2c500))

## [1.1.2](https://github.com/atdr/latex-build/compare/v1.1.1...v1.1.2) (2026-09-29)


### Bug Fixes

* stop registering TeX Live's Type 1 fonts with fontconfig ([#10](https://github.com/atdr/latex-build/issues/10)) ([ae2a4be](https://github.com/atdr/latex-build/commit/ae2a4be3c2b4daa50d33a3d9162196e587395c0d))

## [1.1.1](https://github.com/atdr/latex-build/compare/v1.1.0...v1.1.1) (2026-09-29)


### Bug Fixes

* provide Ubuntu's Inconsolata, as Overleaf does ([#8](https://github.com/atdr/latex-build/issues/8)) ([fc692bd](https://github.com/atdr/latex-build/commit/fc692bd36b816187663594f86fe4fe590012d23f))

## [1.1.0](https://github.com/atdr/latex-build/compare/v1.0.0...v1.1.0) (2026-09-29)


### Features

* publish a moving major version tag for callers ([#5](https://github.com/atdr/latex-build/issues/5)) ([30348ee](https://github.com/atdr/latex-build/commit/30348eef7052e4b67d220729ef0a6c56f847c1b5))


### Bug Fixes

* fetch scripts at the workflow's own commit ([#6](https://github.com/atdr/latex-build/issues/6)) ([8dc1680](https://github.com/atdr/latex-build/commit/8dc16801c1fa894863cb4da90b2b4648ad6e2297))

## 1.0.0 (2026-09-29)


### Features

* reusable workflow to build LaTeX documents ([a9ab33f](https://github.com/atdr/latex-build/commit/a9ab33fb57bf477219cf35804645c47bb585b04d))


### Bug Fixes

* install Microsoft's core fonts on the runner, not in the container ([#3](https://github.com/atdr/latex-build/issues/3)) ([1bf0021](https://github.com/atdr/latex-build/commit/1bf00216afbff4cecf26a70e2d53e6d7a937ce42))
