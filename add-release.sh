#!/bin/bash
# SPDX-FileCopyrightText: 2026 Andrii Co.
# SPDX-License-Identifier: PolyForm-Small-Business-1.0.0
#
# Adds a release to releases.tsv, once dist/finish.sh has signed it:
#   actions/setup-rattle/add-release.sh DIST_OUT
# DIST_OUT has the release's SHA256SUMS and SHA256SUMS.asc, whose signature is checked first, and the bundle, whose own
# SHA256SUMS identifies the release inside segments.rs's Docker images (the line `VERSION tree SHA-256`).
set -euo pipefail
export LC_ALL=C
here=$(cd "$(dirname "$0")" && pwd)
die() { echo "add-release.sh: $*" >&2; exit 1; }
[ $# -eq 1 ] || die "usage: add-release.sh DIST_OUT"
sums=$1/SHA256SUMS
gpgv --quiet --keyring "$here/release.gpg" "$sums.asc" "$sums" 2>/dev/null || die "$sums isn't signed by the release key"
full=$(awk '$2 ~ /^rattle-[0-9.]+-x86_64-linux\.tar\.gz$/ {print $1, $2}' "$sums")
[ "$(wc -l <<< "$full")" -eq 1 ] && [ -n "$full" ] || die "$sums doesn't list one bundle"
version=${full#* rattle-}
version=${version%-x86_64-linux.tar.gz}
slim=$(awk -v f="rattle-$version-x86_64-linux-slim.tar.gz" '$2 == f {print $1}' "$sums")
[ -n "$slim" ] || die "$sums lists no slim download: run dist/slim.sh before dist/finish.sh"
# The two .tar.zst files (dist/zst.sh), which releases up to 2026.12.25 don't have.
tools=$(awk -v f="rattle-$version-x86_64-linux-tools.tar.zst" '$2 == f {print $1}' "$sums")
proofs=$(awk -v f="rattle-$version-x86_64-linux-proofs.tar.zst" '$2 == f {print $1}' "$sums")
[ -n "$tools" ] && [ -n "$proofs" ] || die "$sums doesn't list both .tar.zst files: run dist/zst.sh before dist/finish.sh"
! grep -q "^$version"$'\t' "$here/releases.tsv" || die "releases.tsv has $version already"
bundle=$1/rattle-$version-x86_64-linux.tar.gz
[ "$(sha256sum < "$bundle" | cut -c1-64)" = "${full%% *}" ] || die "$bundle isn't the bundle that $sums lists"
tree=$(tar -xzOf "$bundle" "rattle-$version/SHA256SUMS" | sha256sum | cut -c1-64)
{
    grep '^#' "$here/releases.tsv"
    printf '%s\tzst-tools\t%s\n%s\tzst-proofs\t%s\n' "$version" "$tools" "$version" "$proofs"
    printf '%s\tproofs\t%s\n%s\tscript\t%s\n%s\ttree\t%s\n' "$version" "${full%% *}" "$version" "$slim" "$version" "$tree"
    grep -v '^#' "$here/releases.tsv"
} > "$here/releases.tsv.new"
mv "$here/releases.tsv.new" "$here/releases.tsv"
head -9 "$here/releases.tsv"
