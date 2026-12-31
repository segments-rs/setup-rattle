# SPDX-FileCopyrightText: 2026 Andrii Co.
# SPDX-License-Identifier: PolyForm-Small-Business-1.0.0
# shellcheck shell=sh
#
# POSIX sh library for the tools that install a release: which archives this machine can unpack, whether the programs
# that takes really work, and --debug. Source it; do not run it:
#   . /path/to/rattle-unpack.sh
# segments.rs puts it into the install.sh it publishes, and actions/setup-rattle has a copy (actions/publish.sh).
#
# A release is published twice, with the same files:
#   zst   rattle-VERSION-x86_64-linux-tools.tar.zst and rattle-VERSION-x86_64-linux-proofs.tar.zst (dist/zst.sh),
#         about half the size, each under 256 MB. They take zstd, and 512 MB of memory for its window.
#   gz    rattle-VERSION-x86_64-linux.tar.gz, one file, which takes only tar and gzip.
#
# rattle_archive_probe
#   Unpacks two archives of a few bytes with the very commands that rattle_unpack runs, and sets
#     RATTLE_ZST, RATTLE_GZ           yes|no
#     RATTLE_ZST_WHY, RATTLE_GZ_WHY   why not, if no
#   So a program that is missing, broken, too old or short of memory shows up here, before a long download.
#
# rattle_archive_choose SUMS VERSION
#   Sets RATTLE_FORMAT to zst if that works here and the list SUMS (a SHA256SUMS) has both files, else to gz.
#   Returns 1, with RATTLE_FORMAT_WHY set, if this machine can unpack neither.
#
# rattle_archive_names FORMAT VERSION
#   Prints the format's files, one to a line, in the order in which to unpack them.
#
# rattle_unpack FORMAT FOLDER
#   Unpacks one archive from standard input into FOLDER, without its first folder. It fails if any program in it does.
#
# rattle_tool NAME
#   Returns 0 if NAME works, tried on a small case where there is one. Otherwise RATTLE_TOOL_WHY says what is wrong.
#
# rattle_debug TEXT, rattle_run COMMAND..
#   With RATTLE_DEBUG=1, which --debug sets, rattle_debug writes a line to standard error, with the seconds since the
#   start; rattle_run writes the command and how it ended. Without it, they write nothing, and rattle_run just runs
#   the command. A name and password in a URL are left out, and nothing here prints the environment or a key.

RATTLE_DEBUG=${RATTLE_DEBUG:-0}
# The SHA-256 of "ok" and a newline.
_rattle_ok_sum=dc51b8c96c2d745df3bd5590d990230a482fd247123599548e0632fdbf97fc22

rattle_debug() {
    [ "$RATTLE_DEBUG" = 1 ] || return 0
    _rd_now=$(date +%s 2>/dev/null) || _rd_now=0
    : "${_rd_start:=$_rd_now}"
    printf 'debug %4ss  %s\n' "$((_rd_now - _rd_start))" "$*" |
        sed 's|://[^/@[:space:]]*@|://***@|g' >&2
}

rattle_run() {
    rattle_debug "run   $*"
    _rr_rc=0
    "$@" || _rr_rc=$?
    if [ "$_rr_rc" -eq 0 ]; then
        rattle_debug "ok    $*"
    else
        rattle_debug "FAIL  $* (exit $_rr_rc)"
    fi
    return "$_rr_rc"
}

# Where a program is, and the first line that it says about its version.
rattle_debug_tool() {
    [ "$RATTLE_DEBUG" = 1 ] || return 0
    _rd_path=$(command -v "$1" 2>/dev/null) || { rattle_debug "tool  $1: not found"; return 0; }
    _rd_link=$(readlink "$_rd_path" 2>/dev/null) || _rd_link=
    _rd_ver=$("$1" --version 2>&1 < /dev/null) || _rd_ver=
    _rd_ver=$(echo "$_rd_ver" | sed -n '/[^[:space:]]/{p;q;}')
    rattle_debug "tool  $1: $_rd_path${_rd_link:+ -> $_rd_link} (${_rd_ver:-says no version})"
}

# Each try's own message goes to --debug alone.
_rattle_tool_try() {
    case $1 in
        awk) [ "$(echo 'a 41' | awk '{print $2 + 1}')" = 42 ] ;;
        base64) [ "$(echo b2sK | base64 -d)" = ok ] ;;
        curl) curl --proto '=https' --tlsv1.2 --version > /dev/null ;;
        find) [ "$(find / -prune -exec stat -c %F {} +)" = directory ] ;;
        gpgv) gpgv --version > /dev/null ;;
        sed) [ "$(echo no | sed 's/no/ok/')" = ok ] ;;
        sha256sum) [ "$(echo ok | sha256sum | cut -c1-64)" = "$_rattle_ok_sum" ] ;;
        shasum) [ "$(echo ok | shasum -a 256 | cut -c1-64)" = "$_rattle_ok_sum" ] ;;
        stat) [ "$(stat -c %F /)" = directory ] ;;
        wget) wget --https-only --tries=3 --version > /dev/null ;;
        *) return 0 ;;
    esac
}

rattle_tool() {
    RATTLE_TOOL_WHY=
    rattle_debug_tool "$1"
    if ! command -v "$1" > /dev/null 2>&1; then
        RATTLE_TOOL_WHY="$1 isn't installed"
    elif ! _rt_said=$(_rattle_tool_try "$1" 2>&1); then
        RATTLE_TOOL_WHY="$(command -v "$1") is there, but doesn't work"
        rattle_debug "FAIL  $RATTLE_TOOL_WHY: $(echo "$_rt_said" | head -n 1)"
    fi
    [ -z "$RATTLE_TOOL_WHY" ]
}

rattle_archive_names() {
    case $1 in
        zst) printf '%s\n' "rattle-$2-x86_64-linux-tools.tar.zst" "rattle-$2-x86_64-linux-proofs.tar.zst" ;;
        gz) echo "rattle-$2-x86_64-linux.tar.gz" ;;
        *) return 1 ;;
    esac
}

rattle_unpack() {
    case $1 in
        gz) tar -xzf - -C "$2" --strip-components=1 ;;
        # sh has only the last exit code of a pipe, so each program that fails says so in fd 4.
        zst)
            _ru_bad=$({ { zstd -dcq --long=29 || echo zstd >&4; } |
                { { tar -xf - -C "$2" --strip-components=1 && cat > /dev/null; } || echo tar >&4; } >&2; } 4>&1)
            [ -z "$_ru_bad" ] ;;
        *) return 1 ;;
    esac
}

# rattle-sample/ok, which holds "ok", as a .tar.gz and as a .tar.zst that asks for the 512 MB window.
_rattle_sample() {
    case $1 in
        gz) printf '\037\213\010\000\000\000\000\000\002\003\053\112\054\051\311\111\325\055\116\314\055\310\111\325\317\317\146\240\001\060\000\002\063\023\023\060\015\004\350\064\020\030\043\261\201\342\206\206\006\100\345\012\006\014\164\000\245\305\045\211\105\100\353\031\106\046\310\317\346\142\030\005\243\140\024\214\202\121\060\362\000\000\274\114\072\070\000\010\000\000' ;;
        zst) printf '\050\265\057\375\004\230\045\002\000\042\003\013\021\220\115\007\034\040\001\143\146\272\375\246\310\354\357\142\116\001\203\304\156\167\007\276\170\303\231\045\244\367\322\063\115\117\154\040\325\326\171\002\051\010\217\013\011\040\320\017\371\375\144\116\035\220\074\034\140\340\001\203\002\054\114\014\014\204\067\027\073' ;;
    esac
}

# The memory that a program can still get here, in MB: the machine's, or the container's limit if that is lower.
rattle_memory_mb() {
    _rm_mb=$(awk '/^MemAvailable:/ {print int($2 / 1000)}' /proc/meminfo 2>/dev/null) || _rm_mb=
    for _rm_f in /sys/fs/cgroup/memory.max /sys/fs/cgroup/memory/memory.limit_in_bytes; do
        _rm_max=$(cat "$_rm_f" 2>/dev/null) || continue
        case $_rm_max in ''|*[!0-9]*) continue ;; esac
        # Cut to MB as text: "no limit" is more than some shells count to.
        _rm_max=${_rm_max%??????}
        [ "${#_rm_max}" -le 9 ] || continue
        [ -n "$_rm_mb" ] && [ "$_rm_mb" -le "${_rm_max:-0}" ] || _rm_mb=${_rm_max:-0}
    done
    echo "$_rm_mb"
}

# Sets _rs_why to nothing if FORMAT's sample unpacks here.
_rattle_try_sample() {
    _rs_why=
    _rs_dir=$(mktemp -d) || { _rs_why="can't make a temporary folder"; return 0; }
    if ! _rs_said=$(_rattle_sample "$1" | rattle_unpack "$1" "$_rs_dir" 2>&1); then
        _rs_why="can't unpack a sample"
        [ -z "$_rs_said" ] || _rs_why="$_rs_why: $(echo "$_rs_said" | head -n 1)"
    elif [ "$(cat "$_rs_dir/ok" 2>/dev/null)" != ok ]; then
        _rs_why="unpacked a sample wrong"
    fi
    rm -rf "$_rs_dir"
}

rattle_archive_probe() {
    RATTLE_GZ=no RATTLE_GZ_WHY='' RATTLE_ZST=no RATTLE_ZST_WHY=''
    for _rp in tar gzip zstd; do rattle_debug_tool "$_rp"; done
    if ! command -v tar > /dev/null 2>&1; then
        RATTLE_GZ_WHY="tar isn't installed" RATTLE_ZST_WHY="tar isn't installed"
    else
        _rattle_try_sample gz
        if [ -z "$_rs_why" ]; then RATTLE_GZ=yes; else RATTLE_GZ_WHY="tar with gzip $_rs_why"; fi
        if ! command -v zstd > /dev/null 2>&1; then
            RATTLE_ZST_WHY="zstd isn't installed"
        else
            _rp_mb=$(rattle_memory_mb)
            if [ -n "$_rp_mb" ] && [ "$_rp_mb" -lt 700 ]; then
                RATTLE_ZST_WHY="zstd needs 700 MB of free memory, and there is $_rp_mb MB"
            else
                _rattle_try_sample zst
                if [ -z "$_rs_why" ]; then RATTLE_ZST=yes; else RATTLE_ZST_WHY="tar with zstd $_rs_why"; fi
            fi
        fi
    fi
    rattle_debug "probe .tar.zst: $RATTLE_ZST${RATTLE_ZST_WHY:+, $RATTLE_ZST_WHY}"
    rattle_debug "probe .tar.gz: $RATTLE_GZ${RATTLE_GZ_WHY:+, $RATTLE_GZ_WHY}"
}

rattle_archive_choose() {
    RATTLE_FORMAT='' RATTLE_FORMAT_WHY=''
    if [ "$RATTLE_ZST" = yes ]; then
        RATTLE_FORMAT=zst
        for _rc in $(rattle_archive_names zst "$2"); do
            awk -v f="$_rc" '$2 == f || $2 == "*" f {found = 1} END {exit !found}' "$1" && continue
            RATTLE_FORMAT='' RATTLE_FORMAT_WHY="release $2 has no $_rc"
            break
        done
    else
        RATTLE_FORMAT_WHY=$RATTLE_ZST_WHY
    fi
    if [ -z "$RATTLE_FORMAT" ]; then
        if [ "$RATTLE_GZ" = yes ]; then
            RATTLE_FORMAT=gz
        else
            RATTLE_FORMAT_WHY="$RATTLE_FORMAT_WHY, and $RATTLE_GZ_WHY"
            rattle_debug "FAIL  neither archive can be unpacked: $RATTLE_FORMAT_WHY"
            return 1
        fi
    fi
    rattle_debug "chose .tar.$RATTLE_FORMAT${RATTLE_FORMAT_WHY:+: $RATTLE_FORMAT_WHY}"
}
