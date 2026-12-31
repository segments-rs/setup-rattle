#!/bin/bash
# SPDX-FileCopyrightText: 2026 Andrii Co.
# SPDX-License-Identifier: PolyForm-Small-Business-1.0.0
#
# The steps of setup-rattle (action.yml):
#   setup.sh plan      checks the runner, and says which file to install, with its SHA-256, and where
#   setup.sh install   downloads it unless the cache had it, checks it, unpacks it and puts it on the PATH
#
# What it trusts: the hashes in releases.tsv and the key in release.gpg, which come with the action, so a workflow
# that pins the action by its commit pins them too. It trusts neither the server, a mirror nor GitHub's cache.
set -euo pipefail
export LC_ALL=C

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# Where segments.rs's Docker images have the release; tests set another.
IMAGE_DIR=${RATTLE_IMAGE_DIR:-/opt/rattle}
# The key's fingerprint, as https://segments.rs/keys shows it.
RELEASE_FPR=E9544B154F39D88C08FA56B2A0414659C0DE5EA1

# Which archives this runner can unpack, tried on samples, and rattle_debug: dist/lib/rattle-unpack.sh of the source.
[ "${INPUT_DEBUG:-}" != true ] && [ "${RUNNER_DEBUG:-}" != 1 ] || export RATTLE_DEBUG=1
# shellcheck source=/dev/null
. "$here/rattle-unpack.sh"

die() { echo "::error title=setup-rattle::$*"; exit 1; }
output() { printf '%s=%s\n' "$1" "$2" >> "$GITHUB_OUTPUT"; }
get() { rattle_run curl --proto '=https' --tlsv1.2 -fsSL --retry 3 --retry-connrefused -o "$2" "$1"; }

file_of() {
    case $2 in
        proofs) echo "rattle-$1-x86_64-linux.tar.gz" ;;
        script) echo "rattle-$1-x86_64-linux-slim.tar.gz" ;;
        zst-tools) echo "rattle-$1-x86_64-linux-tools.tar.zst" ;;
        zst-proofs) echo "rattle-$1-x86_64-linux-proofs.tar.zst" ;;
    esac
}
listed() { awk -F '\t' -v v="$1" -v p="$2" '!/^#/ && $1 == v && $2 == p {print $3; exit}' "$here/releases.tsv"; }

# The SHA-256s of a release that releases.tsv doesn't have, "SHA-256  FILE" each: its SHA256SUMS, if our key signed that.
signed_sums() {
    command -v gpgv >/dev/null || die "release $1 is newer than this action, and checking its signature needs gpgv: install gnupg, or use a newer version of the action"
    local t status
    t=$(mktemp -d)
    get "$INPUT_MIRROR/$1/SHA256SUMS" "$t/SHA256SUMS" && get "$INPUT_MIRROR/$1/SHA256SUMS.asc" "$t/SHA256SUMS.asc" ||
        die "there is no release $1 at $INPUT_MIRROR"
    status=$(gpgv --status-fd 1 --keyring "$here/release.gpg" "$t/SHA256SUMS.asc" "$t/SHA256SUMS" 2>/dev/null) &&
        grep -q "^\[GNUPG:\] VALIDSIG .* $RELEASE_FPR\$" <<< "$status" ||
        die "release $1 isn't signed by Andrii Co.'s release key, $RELEASE_FPR"
    cat "$t/SHA256SUMS"
    rm -rf "$t"
}
sum_in() { awk -v f="$2" '$2 == f || $2 == "*" f {print $1}' <<< "$1"; }

# A switch's value: true or false, in any case, and nothing else.
switch() {
    case ${2,,} in
        true | false) ;;
        *) die "$1 is true or false, not '$2'" ;;
    esac
}

# Options that only a switch reads, given without it, would be passed over without a word.
unused() {
    local switch=$1 name value default
    shift
    while [ $# -ge 3 ]; do
        name=$1 value=$2 default=$3
        shift 3
        [ "${value,,}" = "${default,,}" ] || die "$name is for $switch, which is off: set $switch: true, or leave $name out"
    done
}

# The profile, if none is given: proofs for prove or proved scripts, the small download for scripts alone, unless one
# of them asks to be proved in its header. Never the small one where an earlier step installed the whole release.
choose_profile() {
    local prove=${INPUT_PROVE,,} check=${INPUT_CHECK_SCRIPTS,,} proved=${INPUT_SCRIPTS_PROVED,,} asks
    [ -z "$INPUT_PROFILE" ] || return 0
    if [ "$prove" = true ] || [ "$proved" = true ] || [ "$check" != true ]; then
        INPUT_PROFILE=proofs
        return 0
    fi
    INPUT_PROFILE=script
    if git -C "$GITHUB_WORKSPACE" rev-parse --is-inside-work-tree > /dev/null 2>&1; then
        asks=$(INPUT_FILES=${INPUT_SCRIPTS:-} bash "$here/check.sh" list "$RUNNER_TEMP/setup-rattle.scripts" | tail -n 1) || asks=no
        if [ "$asks" = yes ]; then
            INPUT_PROFILE=proofs
            echo "A script asks to be proved in its header (mode = \"proved\"), so the whole release is installed"
        fi
    fi
    if [ "$INPUT_PROFILE" = script ] && [ -n "${RATTLE_BUNDLE:-}" ] && [ -x "$RATTLE_BUNDLE/bin/bazel" ]; then
        INPUT_PROFILE=proofs
        echo "The whole release is installed already, so it is kept"
    fi
}

plan() {
    local s
    for s in prove check-scripts cache test allow-unproved recheck-library scripts-proved require-signature paranoid debug; do
        local var=INPUT_${s//-/_}
        var=${var^^}
        switch "$s" "${!var:-false}"
    done
    [ "${INPUT_PROVE,,}" = true ] || unused prove targets "${INPUT_TARGETS:-//...}" //... working-directory \
        "${INPUT_WORKING_DIRECTORY:-.}" . test "${INPUT_TEST:-true}" true allow-unproved "${INPUT_ALLOW_UNPROVED:-false}" false \
        recheck-library "${INPUT_RECHECK_LIBRARY:-false}" false bazel-args "${INPUT_BAZEL_ARGS:-}" ""
    [ "${INPUT_CHECK_SCRIPTS,,}" = true ] || unused check-scripts scripts "${INPUT_SCRIPTS:-}" "" \
        scripts-proved "${INPUT_SCRIPTS_PROVED:-false}" false require-signature "${INPUT_REQUIRE_SIGNATURE:-false}" false \
        paranoid "${INPUT_PARANOID:-false}" false trust-keys "${INPUT_TRUST_KEYS:-}" "" key-files "${INPUT_KEY_FILES:-}" "" \
        key-text "${INPUT_KEY_TEXT:-}" "" key-urls "${INPUT_KEY_URLS:-}" "" key-emails "${INPUT_KEY_EMAILS:-}" "" \
        key-github-users "${INPUT_KEY_GITHUB_USERS:-}" "" key-dns "${INPUT_KEY_DNS:-}" "" key-servers "${INPUT_KEY_SERVERS:-}" "" \
        trust "${INPUT_TRUST:-}" ""
    if [ "${RUNNER_OS:-}" != Linux ] || [ "${RUNNER_ARCH:-}" != X64 ]; then
        die "Rattle runs only on x86-64 Linux, and this runner is ${RUNNER_OS:-unknown} ${RUNNER_ARCH:-}. Use runs-on: ubuntu-latest."
    fi
    local flags f missing=
    flags=$(grep -m1 '^flags' /proc/cpuinfo || true)
    for f in avx avx2 bmi1 bmi2 f16c fma abm movbe xsave; do
        case " $flags " in *" $f "*) ;; *) missing="$missing $f" ;; esac
    done
    [ -z "$missing" ] || die "Rattle's programs need an x86-64-v3 processor, and this runner's lacks:$missing"

    choose_profile
    case $INPUT_PROFILE in
        proofs | script) ;;
        *) die "profile is proofs or script, not '$INPUT_PROFILE'" ;;
    esac
    output profile "$INPUT_PROFILE"
    # Bazel and the recorded proofs are only in the whole release.
    [ "${INPUT_PROVE,,}" != true ] || [ "$INPUT_PROFILE" = proofs ] ||
        die "prove: true needs profile: proofs (or no profile), since profile: script has no Bazel and no recorded proofs"
    INPUT_MIRROR=${INPUT_MIRROR%/}
    [[ $INPUT_MIRROR =~ ^https://[A-Za-z0-9._:/-]+$ ]] || die "mirror has to be an https:// address"

    local version=$INPUT_VERSION
    if [ -z "$version" ]; then
        version=$(awk -F '\t' -v p="$INPUT_PROFILE" '!/^#/ && $2 == p {print $1; exit}' "$here/releases.tsv")
        [ -n "$version" ] || die "this version of the action lists no release with profile: $INPUT_PROFILE yet"
    fi
    [[ $version =~ ^[0-9]+(\.[0-9]+)*$ ]] || die "'$version' isn't a release, such as 2026.12.17"

    local file sum how sums= tools= proofs=
    file=$(file_of "$version" "$INPUT_PROFILE")
    sum=$(listed "$version" "$INPUT_PROFILE")
    how="its hash is in this action"
    if [ -z "$sum" ] && grep -q "^$version"$'\t' "$here/releases.tsv"; then
        die "release $version has no profile: $INPUT_PROFILE. Its small download, with rattle-script, came with the release after 2026.12.17."
    elif [ -z "$sum" ]; then
        sums=$(signed_sums "$version") || { echo "$sums"; exit 1; }
        sum=$(sum_in "$sums" "$file")
        how="its hash is signed by $RELEASE_FPR"
    fi
    [[ $sum =~ ^[0-9a-f]{64}$ ]] || die "release $version has no $file"

    local dir=$RUNNER_TOOL_CACHE/rattle/$version-$INPUT_PROFILE/x64
    output version "$version"
    # In one of segments.rs's Docker images (container: dist.segments.rs/rattle), the release is in /opt/rattle: its
    # SHA256SUMS must be the one releases.tsv lists for the version, and the compiler and Bazel must match it. Then
    # nothing is downloaded or cached.
    local tree
    tree=$(listed "$version" tree)
    if [ -n "$tree" ] && [ -f "$IMAGE_DIR/SHA256SUMS" ] && [ "$(sha256sum < "$IMAGE_DIR/SHA256SUMS" | cut -c1-64)" = "$tree" ] &&
        { [ "$INPUT_PROFILE" = script ] || [ -x "$IMAGE_DIR/bin/bazel" ]; }; then
        (cd "$IMAGE_DIR" && grep -E '  \./(src/rattle/build/rattle|bin/[a-z-]+)$' SHA256SUMS | sha256sum -c --quiet -) ||
            die "$IMAGE_DIR has release $version's list of files, but its programs don't match it"
        output sha256 "$tree"
        output dir "$IMAGE_DIR"
        output installed true
        output image true
        echo "Rattle $version is in this container's image already, at $IMAGE_DIR: nothing to download"
        return
    fi
    # The whole release comes twice, with the same files: as one .tar.gz, and as two .tar.zst of half the size.
    local checked=$sum files="$sum $file"
    if [ "$INPUT_PROFILE" = proofs ]; then
        rattle_archive_probe
        if [ -n "$sums" ]; then
            tools=$(sum_in "$sums" "$(file_of "$version" zst-tools)")
            proofs=$(sum_in "$sums" "$(file_of "$version" zst-proofs)")
        else
            tools=$(listed "$version" zst-tools)
            proofs=$(listed "$version" zst-proofs)
        fi
        if [ -z "$tools" ] || [ -z "$proofs" ]; then
            rattle_debug "chose .tar.gz: release $version has no .tar.zst"
        elif [ "$RATTLE_ZST" != yes ]; then
            echo "Taking the .tar.gz, since $RATTLE_ZST_WHY: with tar and zstd the download is half the size"
        else
            checked="$tools $proofs"
            files="$tools $(file_of "$version" zst-tools) $proofs $(file_of "$version" zst-proofs)"
            rattle_debug "chose the two .tar.zst"
        fi
    fi
    output sha256 "$checked"
    output release "$sum"
    output files "$files"
    output gz "$sum $file"
    output url "$INPUT_MIRROR/$version"
    output archive "$RUNNER_TEMP/setup-rattle-$version-$INPUT_PROFILE"
    output dir "$dir"
    output key "setup-rattle-$version-$INPUT_PROFILE-${checked:0:16}"
    # A self-hosted runner keeps its tools between jobs.
    if [ "$(cat "$dir.complete" 2>/dev/null)" = "$sum" ]; then
        output installed true
        echo "Rattle $version ($INPUT_PROFILE) is on this runner already"
    else
        output installed false
        # shellcheck disable=SC2086
        set -- $files
        while [ $# -ge 2 ]; do
            echo "Rattle $version ($INPUT_PROFILE): $2, sha256 $1 ($how)"
            shift 2
        done
        [ ! -f "$IMAGE_DIR/RELEASE" ] || echo "::notice title=setup-rattle::this container's image has $(cut -d' ' -f1 "$IMAGE_DIR/RELEASE"), not release $version with profile: $INPUT_PROFILE, so $version is downloaded"
    fi
}

is_right() { [ -f "$1" ] && [ "$(sha256sum < "$1" | cut -c1-64)" = "$2" ]; }

# fetch_and_unpack SHA-256 FILE..: every file into $RATTLE_ARCHIVE, from the cache or the mirror, and once all of them
# have the right hashes, into $RATTLE_DIR. 1: one can't be had, or can't be unpacked. Other bytes end the job.
fetch_and_unpack() {
    local all=("$@") file format
    mkdir -p "$RATTLE_ARCHIVE"
    while [ $# -ge 2 ]; do
        file=$RATTLE_ARCHIVE/$2
        if is_right "$file" "$1"; then
            echo "$2 came from the cache, and its hash is right"
        else
            [ ! -f "$file" ] || echo "::warning title=setup-rattle::the cached download has the wrong hash, so it is downloaded again"
            get "$RATTLE_URL/$2" "$file" || { echo "can't download $RATTLE_URL/$2"; return 1; }
            is_right "$file" "$1" || { rm -f "$file"; die "$RATTLE_URL/$2 doesn't have the SHA-256 $1, so it wasn't installed"; }
        fi
        shift 2
    done
    rm -rf "$RATTLE_DIR" "$RATTLE_DIR.complete"
    mkdir -p "$RATTLE_DIR"
    set -- "${all[@]}"
    while [ $# -ge 2 ]; do
        case $2 in *.zst) format=zst ;; *) format=gz ;; esac
        rattle_run rattle_unpack "$format" "$RATTLE_DIR" < "$RATTLE_ARCHIVE/$2" || { echo "can't unpack $2"; return 1; }
        shift 2
    done
}

unpack() {
    local need=300
    [ "$RATTLE_PROFILE" = script ] || need=5300
    mkdir -p "$(dirname "$RATTLE_DIR")"
    local free
    free=$(df -Pm "$(dirname "$RATTLE_DIR")" | awk 'NR == 2 {print $4}')
    [ "$free" -ge "$need" ] || die "this runner has $free MB of free disk, and Rattle needs $need MB to install with profile: $RATTLE_PROFILE"

    # shellcheck disable=SC2086
    if ! fetch_and_unpack $RATTLE_FILES; then
        [ "$RATTLE_FILES" != "$RATTLE_GZ_FILE" ] || die "can't install release $RATTLE_VERSION from $RATTLE_URL"
        echo "::warning title=setup-rattle::the .tar.zst files didn't install, so the .tar.gz is taken"
        # What is kept in the cache would be the .tar.zst's, by its key.
        output fallback true
        rm -rf "$RATTLE_ARCHIVE"
        fetch_and_unpack $RATTLE_GZ_FILE || die "can't install release $RATTLE_VERSION from $RATTLE_URL"
    fi
    # The commands, by the names that install.sh gives them: Bazel 9.3.1 is rattle-bazel.
    mkdir "$RATTLE_DIR/path"
    local b
    for b in rattle antt antt-core rattle-new rattle-try rattlings rattle-script rattle-script-signed seg; do
        [ ! -e "$RATTLE_DIR/bin/$b" ] || ln -s "../bin/$b" "$RATTLE_DIR/path/$b"
    done
    [ ! -e "$RATTLE_DIR/bin/bazel" ] || ln -s ../bin/bazel "$RATTLE_DIR/path/rattle-bazel"
    echo "$RATTLE_RELEASE" > "$RATTLE_DIR.complete"
}

install() {
    if [ "${RATTLE_IMAGE:-}" = true ]; then
        # The image's PATH has the release already, and in front of it the bazel that starts a first project warm.
        # GitHub gives a job's container another HOME, so rattle-script would miss the image's warm builds: point it
        # at them, where they are the job's own (root's).
        if [ "$(id -u)" = 0 ] && [ "$HOME" != /root ] && [ -z "${XDG_CACHE_HOME:-}" ] && [ -O /root/.cache/rattle-script ]; then
            echo "XDG_CACHE_HOME=/root/.cache" >> "$GITHUB_ENV"
        fi
        # prove runs Bazel as rattle-bazel, the name install.sh gives it; the image calls it bazel.
        if ! command -v rattle-bazel > /dev/null && command -v bazel > /dev/null; then
            mkdir -p "$RUNNER_TEMP/setup-rattle-path"
            ln -sf "$(command -v bazel)" "$RUNNER_TEMP/setup-rattle-path/rattle-bazel"
            echo "$RUNNER_TEMP/setup-rattle-path" >> "$GITHUB_PATH"
        fi
    else
        [ "$(cat "$RATTLE_DIR.complete" 2>/dev/null)" = "$RATTLE_RELEASE" ] || unpack
        echo "$RATTLE_DIR/path" >> "$GITHUB_PATH"
    fi
    echo "RATTLE_BUNDLE=$RATTLE_DIR" >> "$GITHUB_ENV"
    output compiler-sha256 "$(sha256sum < "$RATTLE_DIR/src/rattle/build/rattle" | cut -c1-64)"
    # Rattle's errors then show on the lines of a pull request, whichever step prints them.
    echo "::add-matcher::$here/problem-matcher.json"
    if [ "$RATTLE_PROFILE" = proofs ]; then
        command -v gcc >/dev/null || echo "::warning title=setup-rattle::there is no gcc here: Bazel stops without a C compiler"
        local gib
        gib=$(($(awk '/^MemTotal:/ {print $2}' /proc/meminfo) / 1048576))
        [ "$gib" -ge 14 ] || echo "::notice title=setup-rattle::this runner has $gib GiB of memory. Proofs of larger crates need 16 GiB."
    fi
    echo "Installed $(cat "$RATTLE_DIR/RELEASE")"
}

case ${1:-} in
    plan) plan ;;
    install) install ;;
    *) echo "usage: setup.sh plan | install" >&2; exit 2 ;;
esac
