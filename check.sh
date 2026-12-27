#!/bin/bash
# SPDX-FileCopyrightText: 2026 Andrii Co.
# SPDX-License-Identifier: PolyForm-Small-Business-1.0.0
#
# The steps of check-rattle-scripts (action.yml):
#   check.sh plan     finds the scripts, and names the cache
#   check.sh check    checks and builds each with `rattle-script --check`, which runs none of them, then reports
#   check.sh list FILE  for setup.sh: lists the scripts into FILE, and says whether one asks to be proved
set -euo pipefail
export LC_ALL=C

die() { echo "::error title=check-rattle-scripts::$*"; exit 1; }
output() { printf '%s=%s\n' "$1" "$2" >> "$GITHUB_OUTPUT"; }
# Many lines, between marks that nothing in them can hold.
output_lines() {
    local mark
    mark=$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')
    printf '%s<<%s\n%s\n%s\n' "$1" "$mark" "$2" "$mark" >> "$GITHUB_OUTPUT"
}
# A value in one of the runner's commands, and one of its properties.
data() { local s=${1//'%'/%25}; s=${s//$'\r'/%0D}; printf '%s' "${s//$'\n'/%0A}"; }
property() { local s; s=$(data "$1"); s=${s//:/%3A}; printf '%s' "${s//,/%2C}"; }

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
cache=${XDG_CACHE_HOME:-$HOME/.cache}/rattle-script
# shellcheck source=keys.sh
. "$here/keys.sh"

# A switch's value: true or false, in any case, and nothing else.
switch() {
    case ${2,,} in
        true | false) ;;
        *) die "$1 is true or false, not '$(data "$2")'" ;;
    esac
}

# The scripts, NUL after each, into FILE: those that the pathspecs in INPUT_FILES name, or every tracked file with
# rattle-script in its #! line or a rattle-script header.
list_scripts() {
    local list=$1 f first second
    local -a specs
    read -ra specs <<< "${INPUT_FILES//$'\n'/ }"
    if [ ${#specs[@]} -gt 0 ]; then
        git ls-files -z -- "${specs[@]}" > "$list"
        [ -s "$list" ] || die "no tracked file matches: $(data "$INPUT_FILES")"
        while IFS= read -r -d '' f; do
            [ -f "$f" ] || die "$(data "$f") is tracked, but it isn't a file here: was it left out of the checkout?"
        done < "$list"
    else
        while IFS= read -r -d '' f; do
            [ -f "$f" ] && [ ! -L "$f" ] || continue
            first='' second=''
            { IFS= read -r first && IFS= read -r second; } < "$f" 2>/dev/null || true
            if [[ $first =~ ^#!.*[/\ ]rattle-script(-signed)?([[:space:]]|$) ]] ||
                [ "$first" = "// ---rattle-script v1" ] || [ "$second" = "// ---rattle-script v1" ]; then
                printf '%s\0' "$f"
            fi
        done < <(git grep -zlIF -e rattle-script || true) > "$list"
        [ -s "$list" ] || die "no tracked file has rattle-script in its #! line or a rattle-script header: name the scripts with files"
    fi
}

# `list FILE`, for setup.sh: whether a script in the list asks to be proved (mode = "proved" in its header), as yes or no.
asks_proofs() {
    local f
    while IFS= read -r -d '' f; do
        if awk 'NR <= 2 && $0 == "// ---rattle-script v1" {h = 1; next} h && $0 == "// ---" {exit} h && $0 ~ /^\/\/ *mode *= *"proved" *$/ {found = 1; exit} END {exit !found}' "$f"; then
            echo yes
            return
        fi
    done < "$1"
    echo no
}

plan() {
    switch proved "${INPUT_PROVED:-false}"
    switch require-signature "${INPUT_REQUIRE_SIGNATURE:-false}"
    switch paranoid "${INPUT_PARANOID:-false}"
    switch cache "${INPUT_CACHE:-true}"
    INPUT_PROVED=${INPUT_PROVED,,}
    [ -n "${RATTLE_BUNDLE:-}" ] && [ -x "$RATTLE_BUNDLE/bin/rattle" ] ||
        die "there is no Rattle here: run segments-rs/setup-rattle in an earlier step"
    [ -x "$RATTLE_BUNDLE/bin/rattle-script" ] || die "this Rattle release has no rattle-script, which came after 2026.12.17"
    [ "$INPUT_PROVED" != true ] || [ -x "$RATTLE_BUNDLE/bin/bazel" ] || die "proofs need the whole release: give setup-rattle profile: proofs"
    cd "$GITHUB_WORKSPACE"
    git rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "$GITHUB_WORKSPACE is no git repository: run actions/checkout first"

    local list=$RUNNER_TEMP/check-rattle-scripts.list
    list_scripts "$list"

    # rattle-script wants its cache to be the user's alone, and a cache that is restored would make it with other rights.
    mkdir -p "$(dirname "$cache")"
    [ -d "$cache" ] || mkdir -m 700 "$cache"
    local release sum
    release=$(sha256sum < "$RATTLE_BUNDLE/MANIFEST.json" | cut -c1-12)
    sum=$(xargs -0 sha256sum < "$list" | sha256sum | cut -c1-16)
    output list "$list"
    output prefix "check-rattle-scripts-$release-"
    output key "check-rattle-scripts-$release-$INPUT_PROVED-$sum"
    # Not bazel/, where proofs unpack the release's recorded results: that is 3 GB, and quick to make again.
    output_lines paths "$cache/objects"$'\n'"$cache/src"$'\n'"$cache/store"
    # Keys from keyservers, under the fingerprints and servers asked for, if the cache is used.
    if [ -n "${INPUT_KEY_SERVERS//[[:space:]]/}" ] && [ "${INPUT_CACHE,,}" = true ]; then
        output keys_path "$key_cache"
        output keys_key "check-rattle-scripts-keys-$(printf '%s\n%s' "${INPUT_TRUST_KEYS:-}" "$INPUT_KEY_SERVERS" | sha256sum | cut -c1-16)"
    fi
}

check() {
    cd "$GITHUB_WORKSPACE"
    INPUT_PROVED=${INPUT_PROVED,,} INPUT_REQUIRE_SIGNATURE=${INPUT_REQUIRE_SIGNATURE,,} INPUT_PARANOID=${INPUT_PARANOID:-false}
    INPUT_PARANOID=${INPUT_PARANOID,,}
    local -a options=(--check)
    [ "$INPUT_PROVED" != true ] || options+=(--proved)
    [ "$INPUT_REQUIRE_SIGNATURE" != true ] || options+=(--require-signature)
    [ "$INPUT_PARANOID" != true ] || options+=(--paranoid)
    # A trust store of this check's own, so that the keys it takes aren't trusted by later steps of the job. It starts
    # with what the job's own store and policy have.
    local config=${XDG_CONFIG_HOME:-$HOME/.config}/rattle-script own=$RUNNER_TEMP/check-rattle-scripts-config
    rm -rf "$own"
    mkdir -p "$own/rattle-script"
    for f in policy signers; do [ ! -f "$config/$f" ] || cp "$config/$f" "$own/rattle-script/$f"; done
    export XDG_CONFIG_HOME=$own
    trust_keys

    local log=$RUNNER_TEMP/check-rattle-scripts.log token f status start checked=0 failed='' rows='' text
    # What a script's build prints can't be a command to GitHub's runner.
    token=$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')
    local shown
    while IFS= read -r -d '' f; do
        checked=$((checked + 1))
        # A line of its own in a file's name can't be a command either.
        shown=${f//[$'\n\r']/?}
        start=$(date +%s%N)
        status=0
        rattle-script "${options[@]}" -- "$f" > "$log" 2>&1 < /dev/null || status=$?
        local ms=$((($(date +%s%N) - start) / 1000000))
        if [ "$status" -eq 0 ]; then
            echo "ok    $shown ($ms ms)"
            # Such as a cached build that --paranoid found changed, and built again.
            while IFS= read -r text; do
                echo "::warning file=$(property "$f"),title=check-rattle-scripts::$(data "$text")"
            done < <(grep -E '^rattle-script: warning: ' "$log" || true)
            rows+="| \`$shown\` | ok | |"$'\n'
            continue
        fi
        echo "FAIL  $shown"
        # The compiler read a copy: name the script itself. setup-rattle's matchers then put each error on its line.
        local name=${shown//\\/\\\\}
        name=${name//&/\\&}
        echo "::stop-commands::$token"
        sed -E "s#^( *--> )([^ ].*/script\.rt|src/main\.rt)(:[0-9]+:[0-9]+)\$#\\1${name//#/\\#}\\3#" "$log" | tee "$log.named"
        echo "::$token::"
        text=$(grep -m1 -E '^(error|rattle-script): ' "$log.named" || tail -n 1 "$log.named")
        if ! grep -qE '^ *--> [^/].*:[0-9]+:[0-9]+$|^rattle-script: .+:[0-9]+:[0-9]+: ' "$log.named"; then
            echo "::error file=$(property "$f"),title=check-rattle-scripts::$(data "$text")"
        fi
        failed+=$shown$'\n'
        text=${text//|/\\|}
        rows+="| \`$shown\` | **failed** | ${text//$'\n'/ } |"$'\n'
    done < "$RATTLE_SCRIPTS"

    output ran true
    output checked "$checked"
    output_lines failed "${failed%$'\n'}"
    local bad
    bad=$(printf '%s' "$failed" | grep -c . || true)
    {
        echo "### Rattle scripts: $((checked - bad)) of $checked passed"
        echo
        [ "$INPUT_PROVED" != true ] || echo "Each was proved."
        [ "$INPUT_REQUIRE_SIGNATURE" != true ] || echo "Each needs a signature by a trusted key."
        [ "$INPUT_PARANOID" != true ] || echo "Each cached build was hashed again."
        echo
        printf '| Script | Result | Why |\n|---|---|---|\n%s' "$rows"
    } >> "${GITHUB_STEP_SUMMARY:-/dev/null}"

    # Builds of scripts that have changed since pile up, so start afresh now and then.
    mkdir -p "$cache/objects" "$cache/src" "$cache/store"
    if [ "$(du -sm "$cache/objects" | cut -f1)" -gt 300 ]; then rm -rf "$cache/objects" "$cache/src" && mkdir "$cache/objects" "$cache/src"; fi
    [ "$bad" -eq 0 ] || die "$bad of $checked scripts failed"
    echo "$checked scripts passed"
}

case ${1:-} in
    plan) plan ;;
    check) check ;;
    list)
        cd "$GITHUB_WORKSPACE"
        list_scripts "$2"
        asks_proofs "$2"
        ;;
    *) echo "usage: check.sh plan | check | list FILE" >&2; exit 2 ;;
esac
