#!/bin/bash
# SPDX-FileCopyrightText: 2026 Andrii Co.
# SPDX-License-Identifier: PolyForm-Small-Business-1.0.0
#
# The steps of prove-rattle (action.yml):
#   prove.sh plan     finds the toolchain and the project, and names the caches
#   prove.sh prove    builds and tests with proofs, then reports (the release's provereport, or report.py before 2026.12.26)
set -euo pipefail
export LC_ALL=C

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
die() { echo "::error title=prove-rattle::$*"; exit 1; }
output() { printf '%s=%s\n' "$1" "$2" >> "$GITHUB_OUTPUT"; }

toolchain() {
    [ -n "${RATTLE_BUNDLE:-}" ] && [ -x "$RATTLE_BUNDLE/bin/rattle" ] ||
        die "there is no Rattle here: run segments-rs/setup-rattle in an earlier step"
    [ -x "$RATTLE_BUNDLE/bin/bazel" ] || die "proofs need the whole release: give setup-rattle profile: proofs"
    # The report: the release's own proved program from 2026.12.26, report.py with python3 for an older release.
    if [ -x "$RATTLE_BUNDLE/libexec/prove-rattle/provereport" ]; then
        provereport=$RATTLE_BUNDLE/libexec/prove-rattle/provereport
    else
        command -v python3 >/dev/null || die "the report needs python3 with a release before 2026.12.26"
        provereport=
    fi
}

# provereport's commands, by report.py for an older release.
report() {
    if [ -n "$provereport" ]; then
        "$provereport" "$@"
    else
        python3 "$here/report.py" "$@"
    fi
}

# A switch's value: true or false, in any case, and nothing else.
switch() {
    case ${2,,} in
        true | false) ;;
        *) die "$1 is true or false, not '$2'" ;;
    esac
}

plan() {
    switch test "${INPUT_TEST:-true}"
    switch allow-unproved "${INPUT_ALLOW_UNPROVED:-false}"
    switch recheck-library "${INPUT_RECHECK:-false}"
    switch cache "${INPUT_CACHE:-true}"
    toolchain
    cd "$GITHUB_WORKSPACE"
    [ -f "$INPUT_DIRECTORY/MODULE.bazel" ] || die "$INPUT_DIRECTORY has no MODULE.bazel: is it the project's folder, and was the repository checked out?"
    # Bazel keys every result by its inputs, the compiler included. These names only decide which cache is fetched.
    local release modules sources
    release=$(sha256sum < "$RATTLE_BUNDLE/MANIFEST.json" | cut -c1-12)
    cd "$INPUT_DIRECTORY"
    sums() { find . \( -name '.git' -o -name 'bazel-*' \) -prune -o -type f \( "$@" \) -print0 | sort -z | xargs -0r sha256sum | sha256sum | cut -c1-16; }
    modules=$(sums -name MODULE.bazel -o -name '*.MODULE.bazel' -o -name .bazelrc)
    sources=$(sums -name '*.rt' -o -name '*.rs' -o -name '*.antt' -o -name BUILD.bazel -o -name BUILD -o -name '*.bzl' -o -name MODULE.bazel -o -name .bazelrc)
    output downloads "$RUNNER_TEMP/prove-rattle/downloads"
    output downloads-prefix "prove-rattle-downloads-$release-"
    output downloads-key "prove-rattle-downloads-$release-$modules"
    output proofs "$RUNNER_TEMP/prove-rattle/proofs"
    output proofs-prefix "prove-rattle-proofs-$release-"
    output proofs-key "prove-rattle-proofs-$release-$sources"
}

prove() {
    toolchain
    INPUT_TEST=${INPUT_TEST,,} INPUT_RECHECK=${INPUT_RECHECK,,} INPUT_ALLOW_UNPROVED=${INPUT_ALLOW_UNPROVED,,}
    local events=$RUNNER_TEMP/prove-rattle/events.json graph=$RUNNER_TEMP/prove-rattle/graph.json
    mkdir -p "$RATTLE_DOWNLOADS" "$RATTLE_PROOFS"
    local -a targets more
    read -ra targets <<< "${INPUT_TARGETS//$'\n'/ }"
    read -ra more <<< "${INPUT_BAZEL_ARGS//$'\n'/ }"
    [ ${#targets[@]} -gt 0 ] || die "targets is empty"

    # A project from rattle-new names the toolchain by its path on the machine that made it, which isn't this one's.
    # Bazel would also keep every download unpacked, which is five times the size.
    local -a common=("--override_module=rattle=$RATTLE_BUNDLE/src/rattle" "--repository_cache=$RATTLE_DOWNLOADS" --repo_contents_cache=)
    # The recorded results are unpacked for each build, 3 GB of them, and a genrule copies the compiler. Both come with
    # the release, so the cache of proofs leaves them out.
    local checked=take disk=$RATTLE_PROOFS command=test
    [ "$INPUT_RECHECK" != true ] || { checked=off; disk=; }
    [ "$INPUT_TEST" = true ] || command=build
    local -a build=("${common[@]}" "--disk_cache=$disk" --modify_execution_info=RattleTake=+no-cache,Genrule=+no-cache
        "--define=checked=$checked" --keep_going --color=no --curses=no --show_progress_rate_limit=30
        "--build_event_json_file=$events" "${more[@]}")
    [ "$command" = build ] || build+=(--test_output=errors)

    cd "$GITHUB_WORKSPACE"
    cd "$INPUT_DIRECTORY"
    local start status=0 token
    start=$(date +%s)
    touch "$RATTLE_PROOFS/.start"
    # What a test prints can't be a command to GitHub's runner.
    token=$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')
    echo "::group::rattle-bazel $command ${targets[*]}"
    echo "::stop-commands::$token"
    # Errors name files from the project's folder; GitHub wants them from the repository's.
    local prefix
    prefix=$(realpath --relative-to="$GITHUB_WORKSPACE" .)
    case $prefix in . | ../* | ..) prefix= ;; *) prefix=$prefix/ ;; esac
    rattle-bazel "$command" "${build[@]}" -- "${targets[@]}" 2>&1 |
        report places "$prefix" || status=${PIPESTATUS[0]}
    echo "::$token::"
    echo "::endgroup::"
    output ran true
    # Bazel's 4: everything was built, and there are no tests.
    [ "$status" -ne 4 ] || status=0

    # What was built, and all below it, with the attributes that say what is proved.
    local queried=0
    report query "$events" > "$graph.query"
    rattle-bazel query "${common[@]}" --output=streamed_jsonproto --consistent_labels "--query_file=$graph.query" > "$graph" 2> "$graph.log" || queried=$?
    [ "$queried" -eq 0 ] || [ "$status" -ne 0 ] || cat "$graph.log"
    rattle-bazel shutdown >/dev/null 2>&1 || true
    # What a whole build didn't use would otherwise stay in the cache for good: Bazel renews the time of what it reads.
    [ "$status" -ne 0 ] || find "$RATTLE_PROOFS" -type f ! -newer "$RATTLE_PROOFS/.start" -delete

    local seconds=$(($(date +%s) - start))
    if [ -n "$provereport" ]; then
        local flags=()
        [ "${INPUT_ALLOW_UNPROVED:-}" != true ] || flags+=(--allow-unproved)
        [ "${INPUT_RECHECK:-}" != true ] || flags+=(--recheck)
        "$provereport" report "$events" "$graph" --status "$status" --query-status "$queried" --seconds "$seconds" \
            --toolchain "$(cat "$RATTLE_BUNDLE/RELEASE")" --summary "${GITHUB_STEP_SUMMARY:-/dev/null}" \
            --output "$GITHUB_OUTPUT" "${flags[@]}"
    else
        BAZEL_STATUS=$status QUERY_STATUS=$queried SECONDS_TAKEN=$seconds python3 "$here/report.py" report "$events" "$graph"
    fi
}

case ${1:-} in
    plan) plan ;;
    prove) prove ;;
    *) echo "usage: prove.sh plan | prove" >&2; exit 2 ;;
esac
