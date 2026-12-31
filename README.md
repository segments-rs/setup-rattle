<!-- SPDX-FileCopyrightText: 2026 Andrii Co. -->
<!-- SPDX-License-Identifier: PolyForm-Small-Business-1.0.0 -->
# Setup Rattle by segments.rs

Installs a pinned [Rattle](https://segments.rs) release on a GitHub runner, and puts its commands on the `PATH`.

```yaml
permissions:
  contents: read
jobs:
  prove:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
      - uses: segments-rs/setup-rattle@v1
      - uses: segments-rs/prove-rattle@v1
```

To check or run scripts without proofs, take the small download (about 60 MB, then from GitHub's cache):

```yaml
      - uses: segments-rs/setup-rattle@v1
        with:
          profile: script
      - run: ./tools/report.rt
```

## Prove and check scripts in the same step

`prove` and `check-scripts` run [Prove Rattle code](https://github.com/marketplace/actions/prove-rattle-code) and
[Check Rattle scripts](https://github.com/marketplace/actions/check-rattle-scripts) right after the install, so one step
does it all:

```yaml
      - uses: segments-rs/setup-rattle@v1
        with:
          prove: true
          check-scripts: true
```

Only proofs need the whole release. Without `prove: true` (and without `scripts-proved: true`), `check-scripts` makes the
action take the small download: about 60 MB instead of 830, and 4 GB less on disk, as `profile: script` does. Name a
`profile` to choose it yourself; `prove: true` with `profile: script` is refused, since the small download has no Bazel
and no recorded proofs.

Scripts can be required to be signed, as `rattle-script --require-signature` does. rattle-script's own OpenPGP verifier,
not `gpg`, checks the signature in the script's comments against segments.rs's keys and the ones you name. Keys can come
from files in the repository, key text, `https://` URLs, a Web Key Directory, GitHub accounts, DNS `OPENPGPKEY` records
or keyservers, pinned by their fingerprints in `trust-keys` or not. [Check Rattle scripts](https://github.com/marketplace/actions/check-rattle-scripts)
says how each is trusted; the inputs here have the same names and pass through.

```yaml
      - uses: segments-rs/setup-rattle@v1
        with:
          check-scripts: true
          require-signature: true
          trust-keys: E9544B154F39D88C08FA56B2A0414659C0DE5EA1
          key-servers: https://keys.openpgp.org
```

`prove` and `check-scripts` are this action's own steps, from the same scripts as the other two actions, so one tag
of this repository pins all of it. The script check still runs after a failed proof, so one run reports both. Without a
`profile`, the small download is taken when only `check-scripts` asks for Rattle and no script's header asks to be
proved, and never in place of a whole release that an earlier step installed. A switch is `true` or `false`, and an
input of `prove` or `check-scripts` given without its switch stops the job, rather than being passed over.

## Inputs

| Name | Default | |
|---|---|---|
| `version` | the newest that this version of the action lists | The release, such as `2026.12.25` |
| `profile` | `script` with only `check-scripts`, else `proofs` | `proofs`: the whole release, 4.3 GB on disk. It is about 860 MB to download, or 390 MB where `tar` and `zstd` work, as on GitHub's runners (releases after 2026.12.25). `script`: `rattle`, `rattle-try` and `rattle-script` only, about 60 MB to download. |
| `cache` | `true` | Keep the download, and the other two actions' builds and proofs, in GitHub's cache |
| `mirror` | `https://dist.segments.rs` | Where to download from |
| `debug` | `false` | Say each step of the installation and how it ended. It is on too when a job is run again with debug logging. |
| `prove` | `false` | Then prove and test the project, as prove-rattle does |
| `targets` | `//...` | For `prove`: the Bazel targets |
| `working-directory` | `.` | For `prove`: the project's folder, where its `MODULE.bazel` is |
| `test` | `true` | For `prove`: run the tests too |
| `allow-unproved` | `false` | For `prove`: pass although a rule says `proved = False` or leaves modules `unproved` |
| `recheck-library` | `false` | For `prove`: check the library's recorded proofs again instead of taking them |
| `bazel-args` | | For `prove`: more arguments for `bazel test` |
| `check-scripts` | `false` | Then check and build the repository's rattle-script files, as check-rattle-scripts does; runs none of them |
| `scripts` | every tracked file with `rattle-script` in its `#!` line, or a rattle-script header | For `check-scripts`: git pathspecs |
| `scripts-proved` | `false` | For `check-scripts`: prove every script too, which needs the whole release |
| `require-signature` | `false` | For `check-scripts`: refuse a script that isn't signed by a trusted key |
| `trust-keys` | | For `check-scripts`: fingerprints of the keys to trust, one per line, or `any` |
| `key-files`, `key-text`, `key-urls`, `key-emails`, `key-github-users`, `key-dns`, `key-servers` | | For `check-scripts`: where the keys come from, as Check Rattle scripts takes them |
| `trust` | | For `check-scripts`: the earlier name of `key-files` |
| `paranoid` | `false` | For `check-scripts`: hash each cached build again, and build it afresh if it isn't what was built |

Releases up to 2026.12.17 have no `rattle-script`, so they have no `profile: script` either.

## Proofs in a job's container: nothing to download

Every minute of a job costs someone money. For proofs, the cheapest job runs in one of segments.rs's Docker images,
which have the release in `/opt/rattle` and caches warmed by proving a first project:

```yaml
jobs:
  prove:
    runs-on: ubuntu-latest
    container: andriico/rattle:2026.12.25    # or dist.segments.rs/rattle:2026.12.25: the same image
    steps:
      - uses: actions/checkout@v7
      - uses: segments-rs/setup-rattle@v1
      - uses: segments-rs/prove-rattle@v1
```

`setup-rattle` then finds the release in the image, by the SHA-256 of its list of files, which `releases.tsv` has
(the `tree` line), checks the compiler and the other programs against that list, and downloads nothing. A new
project's first proof takes about 17 s there, against a 830 MB download and about a minute without the image. GitHub
gives the container another `HOME`; as root, which a job's container is by default, `rattle-script` is pointed at the
image's warm builds with `XDG_CACHE_HOME`. The image is pulled in each job, 1.1 GB with zstd; pin it by its digest from
the release's signed [`docker/IMAGES`](https://dist.segments.rs/2026.12.25/docker/IMAGES). If the image has another
release than the one asked for, the action downloads that one, and says so.

To spend less on every run, whatever the runner:

- `concurrency:` with `cancel-in-progress: true`, so a new push stops the run it replaces.
- `paths:` on the trigger, so a change to the docs proves nothing.
- `timeout-minutes:`, so a stuck job stops early.
- Leave `prove-rattle`'s `recheck-library` to a scheduled run.

## Outputs

`version`, `path` (the release's folder), `sha256` (of the download, or of its two files, with a space
between them), `compiler-sha256` (as
[segments.rs/rebuild](https://segments.rs/rebuild) lists it), `cache-hit` and `profile` (the one installed). With
`prove`, also prove-rattle's `result`, `proved`, `unproved` and `axioms`; with `check-scripts`, check-rattle-scripts'
`checked` and `failed`.

Later steps also get `RATTLE_BUNDLE`, the release's folder. Bazel 9.3.1 comes with `profile: proofs` and is called
`rattle-bazel`, so the runner's own `bazel` stays as it is.

## What it needs

- An x86-64 Linux runner with AVX2, such as `ubuntu-latest`. There is no Rattle for ARM, macOS or Windows runners.
- For proofs: 5.3 GB of free disk, `gcc`, and 16 GB of memory for larger crates. GitHub's standard runners have 16 GB in
  public repositories and 8 GB in private ones.

## What it trusts

The action carries the SHA-256 of each release it lists (`releases.tsv`) and Andrii Co.'s release key
(`release.gpg`). A download is installed only if its hash is the listed one or, for a release newer than the action,
if that key signed it. The server, a mirror and GitHub's cache aren't trusted. Pin the action by its commit, and you pin
the hashes and the key too.

## Errors on the lines of a pull request

The action registers a problem matcher, so errors of `rattle`, `rattle-try` and `rattle-script` in any later step show
on the lines they are about.

## License and help

The [PolyForm Small Business License 1.0.0](LICENSE): free for small companies as it defines them. A larger company needs a
commercial license, from [license@andrii.net](mailto:license@andrii.net). This is source-available, not open source.

- A bug: open an issue here. [Getting help](https://github.com/segments-rs/.github/blob/main/SUPPORT.md) has the rest.
- A security problem: report it privately, as the
  [security policy](https://github.com/segments-rs/.github/blob/main/SECURITY.md) says.
