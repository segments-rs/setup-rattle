# shellcheck shell=bash
# SPDX-FileCopyrightText: 2026 Andrii Co.
# SPDX-License-Identifier: PolyForm-Small-Business-1.0.0
#
# The keys whose script signatures check.sh trusts, besides segments.rs's own, from the sources its inputs name. It is
# read by check.sh, which defines die, data, output and count, and calls trust_keys once the job's trust store is its own.
#
# The inputs, from the environment, each a list with one entry per line (# starts a comment):
#   INPUT_TRUST_KEYS        whole fingerprints (40 hex digits, spaces allowed inside, 0x allowed before), or any
#   INPUT_KEY_FILES         key files in the repository, binary or ASCII-armored, one name per line
#   INPUT_TRUST             the earlier name of key-files, its names separated by any whitespace
#   INPUT_KEY_TEXT          ASCII-armored keys, such as a repository variable's value
#   INPUT_KEY_URLS          https:// addresses of key files
#   INPUT_KEY_EMAILS        email addresses, looked up in their domain's Web Key Directory
#   INPUT_KEY_GITHUB_USERS  GitHub accounts, whose registered GPG keys GitHub serves at github.com/NAME.gpg
#   INPUT_KEY_DNS           email addresses, looked up as OPENPGPKEY records (RFC 7929) that a resolver validated
#   INPUT_KEY_SERVERS       https:// keyservers (HKP), asked by fingerprint only
#   INPUT_CACHE             whether to keep, in GitHub's cache, what keyservers gave
#
# What is trusted:
#   - Fingerprints: exactly those keys. Each is looked for in the other sources, then on the keyservers, and has to be
#     found. A copy that GitHub's cache kept is used only when no keyserver can be reached.
#   - any: every key that the sources other than keyservers give. Keyservers are refused: anyone can put a key on one.
#   - Nothing: every key of key-files and key-text, which are in the repository or its settings. The sources on the
#     network need trust-keys, fingerprints or any, since whoever runs that server would choose the keys.
# A short key ID is refused, as keys that match one are easy to make.
#
# What reads the keys is rattle-script's own proved code (scriptcheck take-key): armor, key rings, fingerprints, user
# IDs, and each key's binding signatures. Only the fetching is here, in curl: https:// only, one retry, and a User-Agent
# that names the action and nothing about the repository.

KEYS_AGENT=segments-rs-setup-rattle/1.1
# Where some sources live. Only the tests point them elsewhere, at a server of their own.
KEYS_GITHUB=${KEYS_GITHUB_BASE:-https://github.com}
KEYS_DOH=${KEYS_DOH:-https://cloudflare-dns.com/dns-query}
KEYS_WKD=${KEYS_WKD_BASE:-}
# What keyservers gave, by fingerprint, for GitHub's cache.
key_cache=${XDG_CACHE_HOME:-$HOME/.cache}/check-rattle-scripts-keys

# The entries of a list: one a line, without spaces round them, comments or empty lines.
entries() {
    local line
    while IFS= read -r line || [ -n "$line" ]; do
        line=${line#"${line%%[![:space:]]*}"}
        line=${line%"${line##*[![:space:]]}"}
        [ -z "$line" ] || [ "${line:0:1}" = "#" ] || printf '%s\n' "$line"
    done <<< "${1:-}"
}

# fetch URL FILE [ACCEPT]: the HTTP status, 000 if there was no answer. The file is written afresh, also on a retry.
fetch() {
    local -a accept=()
    [ -z "${3:-}" ] || accept=(-H "Accept: $3")
    curl --proto '=https' --tlsv1.2 -sS -L --max-redirs 3 --max-time 60 --retry 1 --retry-max-time 120 -A "$KEYS_AGENT" \
        "${accept[@]}" -o "$2" -w '%{http_code}' -- "$1" 2> "$2.err" || echo 000
}

# get URL FILE SOURCE: the file at an https:// address, or the job stops.
get() {
    [[ $1 == https://* ]] || die "$(data "$1"): only https:// addresses are used"
    local status
    status=$(fetch "$1" "$2")
    [ "$status" = 200 ] || die "$(data "$3"): $(if [ "$status" = 000 ]; then data "$(tail -n 1 "$2.err")"; else echo "HTTP $status"; fi)"
}

# A URL's form of the local part of an address.
url_part() {
    local s=$1 out='' c i
    for ((i = 0; i < ${#s}; i++)); do
        c=${s:i:1}
        case $c in [A-Za-z0-9._~-]) out+=$c ;; *) out+=$(printf '%%%02X' "'$c") ;; esac
    done
    printf '%s' "$out"
}

is_address() { [[ $1 =~ ^[^@[:space:]]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]] || die "$(data "$1") is no email address"; }

# What rattle-script said, without its name.
said() { sed 's/^rattle-script: //' "$1" | tr '\n' ' ' | sed 's/ $//'; }

# The sources, as files: key_files[i] came from key_sources[i], and has to have key_addresses[i] in a user ID if that
# isn't empty.
key_files=() key_sources=() key_addresses=()
add_file() { key_files+=("$1"); key_sources+=("$2"); key_addresses+=("${3:-}"); }

# The keys of the sources other than keyservers, into DIR.
gather() {
    local dir=$1 n=0 name address user domain hu url status found errors check=$2
    while IFS= read -r name; do
        [ -n "$name" ] || continue
        [ -f "$name" ] || die "key-files: $(data "$name") isn't a file here"
        add_file "$name" "the file $name"
    done < <(given_files)
    if [ -n "${INPUT_KEY_TEXT//[[:space:]]/}" ]; then
        printf '%s\n' "$INPUT_KEY_TEXT" > "$dir/text.asc"
        add_file "$dir/text.asc" "key-text"
    fi
    while IFS= read -r url; do
        n=$((n + 1))
        get "$url" "$dir/url-$n" "$url"
        add_file "$dir/url-$n" "$url"
    done < <(entries "${INPUT_KEY_URLS:-}")
    while IFS= read -r address; do
        is_address "$address"
        n=$((n + 1))
        user=${address%@*} domain=${address##*@}
        domain=${domain,,}
        hu=$("$check" wkd-hash "$user")
        local -a urls
        if [ -n "$KEYS_WKD" ]; then
            urls=("$KEYS_WKD/$domain/hu/$hu?l=$(url_part "$user")")
        else
            urls=("https://openpgpkey.$domain/.well-known/openpgpkey/$domain/hu/$hu?l=$(url_part "$user")"
                "https://$domain/.well-known/openpgpkey/hu/$hu?l=$(url_part "$user")")
        fi
        found='' errors=''
        for url in "${urls[@]}"; do
            status=$(fetch "$url" "$dir/wkd-$n")
            if [ "$status" = 200 ]; then found=1; break; fi
            errors+="${errors:+; }$url: $(if [ "$status" = 000 ]; then tail -n 1 "$dir/wkd-$n.err"; else echo "HTTP $status"; fi)"
        done
        [ -n "$found" ] || die "$(data "$address"): not in its domain's Web Key Directory ($(data "$errors"))"
        add_file "$dir/wkd-$n" "the Web Key Directory of $domain" "$address"
    done < <(entries "${INPUT_KEY_EMAILS:-}")
    while IFS= read -r name; do
        [[ $name =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,37}[A-Za-z0-9])?$ ]] || die "$(data "$name") is no GitHub account name"
        n=$((n + 1))
        get "$KEYS_GITHUB/$name.gpg" "$dir/github-$n" "the GitHub account $name"
        grep -q -- '-----BEGIN PGP PUBLIC KEY BLOCK-----' "$dir/github-$n" || die "the GitHub account $name has no GPG key"
        add_file "$dir/github-$n" "the GitHub account $name"
    done < <(entries "${INPUT_KEY_GITHUB_USERS:-}")
    while IFS= read -r address; do
        is_address "$address"
        n=$((n + 1))
        user=${address%@*} domain=${address##*@}
        name=$("$check" openpgpkey-name "$user")._openpgpkey.${domain,,}
        get "$KEYS_DOH?name=$name&type=61" "$dir/dns-$n.json" "the OPENPGPKEY record of $address"
        # The resolver's flag that DNSSEC validated the answer is believed here. A validator of our own comes later.
        "$check" openpgpkey-answer "$dir/dns-$n.json" > "$dir/dns-$n" 2> "$dir/dns-$n.err" ||
            die "$(data "$address"): $(said "$dir/dns-$n.err" | sed 's/OPENPGPKEY record/& at '"$name"'/')"
        add_file "$dir/dns-$n" "the OPENPGPKEY record of $address" "$address"
    done < <(entries "${INPUT_KEY_DNS:-}")
}

# The names of key-files, one a line, and those of trust, its earlier name, which may be separated by any whitespace.
given_files() {
    local -a words
    entries "${INPUT_KEY_FILES:-}"
    read -ra words -d '' <<< "${INPUT_TRUST:-}" || true
    [ ${#words[@]} -eq 0 ] || printf '%s\n' "${words[@]}"
}

# trust: the fingerprints of trust-keys, in capitals, one a line; `any`; or nothing.
wanted() {
    local line joined word any='' fprs=''
    while IFS= read -r line; do
        if [ "${line,,}" = any ]; then any=1; continue; fi
        joined=${line//[[:space:]]/}
        joined=${joined#0[xX]}
        if [[ $joined =~ ^[0-9A-Fa-f]{40}$ ]]; then
            fprs+=${joined^^}$'\n'
            continue
        fi
        for word in $line; do
            word=${word#0[xX]}
            [[ ! $word =~ ^([0-9A-Fa-f]{8}|[0-9A-Fa-f]{16})$ ]] ||
                die "$word is a short key ID, which a key made for it can match: give the whole fingerprint"
            [[ ! $word =~ ^[0-9A-Fa-f]{64}$ ]] || die "$word is a version 6 fingerprint, and rattle-script takes version 4 keys only"
            [[ $word =~ ^[0-9A-Fa-f]{40}$ ]] || die "$(data "$word") is no fingerprint: trust-keys takes fingerprints of 40 hex digits, or any"
            fprs+=${word^^}$'\n'
        done
    done < <(entries "${INPUT_TRUST_KEYS:-}")
    [ -z "$any" ] || [ -z "$fprs" ] || die "trust-keys is any or fingerprints, not both"
    if [ -n "$any" ]; then trust=any; else trust=$(printf '%s' "$fprs" | awk '!seen[$0]++'); fi
}

# import FILE SOURCE [--fingerprint F | --address A]...: takes the file's keys that the options name into the job's
# trust store, and says which.
import() {
    local file=$1 source=$2 err=$dir/import.err fpr
    shift 2
    "$check" take-key "$@" "$file" > "$dir/lines" 2> "$err" || die "$(data "$source"): $(said "$err")"
    # A key of a ring that rattle-script can't use, skipped.
    while IFS= read -r line; do echo "$source: ${line#rattle-script: }"; done < "$err"
    rattle-script trust import "$@" "$file" > /dev/null 2> "$err" || die "$(data "$source"): $(said "$err")"
    while read -r _ _ fpr _; do
        echo "Trusts ${fpr^^}, from $source"
    done < <(awk '!seen[$3]++' "$dir/lines")
}

trust_keys() {
    local check=$RATTLE_BUNDLE/libexec/rattle-script/scriptcheck trust servers network files_given dir i fpr server status
    files_given=$(given_files)
    network=$(entries "${INPUT_KEY_URLS:-}"; entries "${INPUT_KEY_EMAILS:-}"; entries "${INPUT_KEY_GITHUB_USERS:-}"; entries "${INPUT_KEY_DNS:-}")
    servers=$(entries "${INPUT_KEY_SERVERS:-}")
    [ -n "$files_given$network$servers${INPUT_KEY_TEXT//[[:space:]]/}$(entries "${INPUT_TRUST_KEYS:-}")" ] || return 0

    # Before 2026.12.26, rattle-script took one binary key file at a time, and nothing more.
    if ! "$check" wkd-hash x > /dev/null 2>&1; then
        [ -z "$network$servers${INPUT_KEY_TEXT//[[:space:]]/}$(entries "${INPUT_TRUST_KEYS:-}")" ] ||
            die "trust-keys, key-text, key-urls, key-emails, key-github-users, key-dns and key-servers need Rattle 2026.12.26 or later: give setup-rattle a newer version"
        local name
        while IFS= read -r name; do
            [ -f "$name" ] || die "key-files: $(data "$name") isn't a file here"
            rattle-script trust import "$name" > /dev/null || die "rattle-script refused the key in $(data "$name")"
            echo "Trusts the keys of the file $name"
        done <<< "$files_given"
        return 0
    fi

    wanted
    if [ -z "$trust" ] || [ "$trust" = any ]; then
        [ -z "$servers" ] || die "key-servers need the keys' fingerprints in trust-keys: anyone can put a key on a keyserver"
        [ -z "$network" ] || [ "$trust" = any ] ||
            die "key-urls, key-emails, key-github-users and key-dns need trust-keys: the keys' fingerprints, or any to take every key they give"
    fi
    dir=$RUNNER_TEMP/check-rattle-scripts-keys
    rm -rf "$dir"
    mkdir -p "$dir"
    gather "$dir" "$check"

    if [ -z "$trust" ] || [ "$trust" = any ]; then
        for i in "${!key_files[@]}"; do
            if [ -n "${key_addresses[i]}" ]; then
                import "${key_files[i]}" "${key_sources[i]}" --address "${key_addresses[i]}"
            else
                import "${key_files[i]}" "${key_sources[i]}"
            fi
        done
        rm -rf "$dir"
        return 0
    fi

    local found reached errors cached
    while IFS= read -r fpr; do
        found='' errors=''
        for i in "${!key_files[@]}"; do
            local -a also=()
            [ -z "${key_addresses[i]}" ] || also=(--address "${key_addresses[i]}")
            # Every copy of the key: two exports of it may each have subkeys that the other hasn't.
            if "$check" take-key --fingerprint "$fpr" "${also[@]}" "${key_files[i]}" > /dev/null 2>&1; then
                import "${key_files[i]}" "${key_sources[i]}" --fingerprint "$fpr" "${also[@]}"
                found=1
            fi
        done
        [ -z "$found" ] || continue
        # The keyservers, in turn. Their answer is believed only as far as the fingerprint goes.
        reached=''
        while IFS= read -r server; do
            [ -n "$server" ] || continue
            server=${server%/}
            [[ $server == https://* ]] || die "$(data "$server"): only https:// addresses are used"
            status=$(fetch "$server/pks/lookup?op=get&options=mr&search=0x$fpr" "$dir/server")
            case $status in
                000 | 5??) errors+="${errors:+; }the keyserver $server can't be reached ($(if [ "$status" = 000 ]; then tail -n 1 "$dir/server.err"; else echo "HTTP $status"; fi))"; continue ;;
            esac
            reached=1
            if [ "$status" != 200 ]; then
                errors+="${errors:+; }the keyserver $server has no key with that fingerprint"
                continue
            fi
            if ! "$check" take-key --fingerprint "$fpr" "$dir/server" > /dev/null 2> "$dir/server.why"; then
                # keys.openpgp.org gives a key without its user IDs until their address is verified there.
                errors+="${errors:+; }the keyserver $server has a copy that rattle-script can't take ($(said "$dir/server.why")): if the key has no user ID there, verify its address on that keyserver"
                continue
            fi
            import "$dir/server" "the keyserver $server" --fingerprint "$fpr"
            found=1
            if [ "${INPUT_CACHE,,}" = true ]; then
                mkdir -p "$key_cache"
                cp "$dir/server" "$key_cache/$fpr.gpg"
                output keys_new true
            fi
            break
        done <<< "$servers"
        [ -z "$found" ] || continue
        # The copy that GitHub's cache kept, only when no keyserver answered at all. A damaged one is no copy.
        cached=$key_cache/$fpr.gpg
        if [ -z "$reached" ] && [ -n "$servers" ] && [ "${INPUT_CACHE,,}" = true ] && [ -f "$cached" ] &&
            "$check" take-key --fingerprint "$fpr" "$cached" > /dev/null 2>&1; then
            import "$cached" "GitHub's cache, from a keyserver" --fingerprint "$fpr"
            continue
        fi
        die "the key $fpr wasn't found: $(data "${errors:-no source named in the inputs has it}")"
    done <<< "$trust"
    rm -rf "$dir"
}
