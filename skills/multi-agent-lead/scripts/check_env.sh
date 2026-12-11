#!/usr/bin/env bash

usage() {
    printf '%s\n' \
        'Usage: check_env.sh [--repo <DIR>] [--strict] [--json] [--check-auth] [--require-agents-md]' \
        '       check_env.sh -h|--help'
}

usage_error() {
    printf 'Invalid arguments.\n' >&2
    usage >&2
    exit 2
}

strict=false
json_output=false
auth_checked=false
require_agents_md=false
target_repo_arg=''

while [[ $# -gt 0 ]]; do
    case "$1" in
        --strict) strict=true; shift ;;
        --json) json_output=true; shift ;;
        --check-auth) auth_checked=true; shift ;;
        --require-agents-md) require_agents_md=true; shift ;;
        --repo)
            [[ $# -ge 2 && -n "$2" ]] || usage_error
            target_repo_arg="$2"
            shift 2
            ;;
        -h|--help)
            [[ $# -eq 1 && "$strict" == false && "$json_output" == false && "$auth_checked" == false && "$require_agents_md" == false && -z "$target_repo_arg" ]] || usage_error
            usage
            exit 0
            ;;
        *) usage_error ;;
    esac
done

export LC_ALL=C

pass_count=0
warn_count=0
fail_count=0
checks_json=''
repo_root=''

json_string() {
    local value="$1" index character
    printf '"'
    for ((index = 0; index < ${#value}; index++)); do
        character=${value:index:1}
        case "$character" in
            '"'|'\') printf '\\%s' "$character" ;;
            [[:cntrl:]]) printf '\\u%04x' "'$character" ;;
            *) printf '%s' "$character" ;;
        esac
    done
    printf '"'
}

record_check() {
    local id="$1" status="$2" reason="$3" version="${4-}"
    local line_count="${5-}" byte_count="${6-}" entry

    case "$status" in
        PASS) pass_count=$((pass_count + 1)) ;;
        WARN) warn_count=$((warn_count + 1)) ;;
        FAIL) fail_count=$((fail_count + 1)) ;;
    esac

    if [[ $json_output == true ]]; then
        entry=$(
            printf '{"id":"%s","status":"%s","reason":' "$id" "$status"
            json_string "$reason"
            if [[ -n $version ]]; then
                printf ',"version":'
                json_string "$version"
            fi
            if [[ -n $line_count ]]; then
                printf ',"line_count":%s,"byte_count":%s' "$line_count" "$byte_count"
            fi
            printf '}'
        )
        checks_json=${checks_json:+$checks_json,}$entry
    else
        printf '[%s] %s - %s' "$status" "$id" "$reason"
        if [[ -n $version ]]; then
            printf ' (version=%s)' "$version"
        fi
        if [[ -n $line_count ]]; then
            printf ' (lines=%s, bytes=%s)' "$line_count" "$byte_count"
        fi
        printf '\n'
    fi
}

git_probe() (
    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
        GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM \
        GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_CONFIG_NOSYSTEM
    command git "$@" </dev/null 2>/dev/null
)

normalize_component() {
    local component="$1"
    component=${component#"${component%%[!0]*}"}
    printf '%s' "${component:-0}"
}

# Match numbers at token boundaries and allow Git's dotted vendor suffixes.
version_prefix='(^|[^[:alnum:]_.+-])[vV]?([0-9]+)\.([0-9]+)'
tool_version_pattern=$version_prefix'(\.([0-9]+))?($|[^[:alnum:]_.]|\.[[:alpha:]])'
codex_version_pattern=$version_prefix'\.([0-9]+)(-[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?(\+[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?($|[^[:alnum:]_.+-])'

normalize_version() {
    local major minor patch
    major=$(normalize_component "$1")
    minor=$(normalize_component "$2")
    patch=$(normalize_component "$3")
    printf '%s.%s.%s' "$major" "$minor" "$patch"
}

check_git() {
    local output version
    if ! output=$(git_probe --version); then
        record_check git FAIL 'Git is missing or git --version failed. Check your Git installation and PATH.'
    elif [[ $output =~ $tool_version_pattern ]]; then
        version=$(normalize_version "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" "${BASH_REMATCH[5]}")
        record_check git PASS 'Git version detected.' "$version"
    else
        record_check git WARN 'Unable to recognize the output of git --version.'
    fi
}

check_agy() {
    local output version
    local desktop_note='Antigravity 2.0 Desktop App can still act as orchestrator without the agy CLI.'

    if ! output=$(command agy --version </dev/null 2>/dev/null); then
        record_check agy WARN "agy is missing or agy --version failed. $desktop_note"
    elif [[ $output =~ $tool_version_pattern ]]; then
        version=$(normalize_version "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" "${BASH_REMATCH[5]}")
        record_check agy PASS 'Antigravity CLI version detected.' "$version"
    else
        record_check agy WARN "Unable to recognize the output of agy --version. $desktop_note"
    fi
}

check_codex() {
    local output major minor patch prerelease version
    if ! output=$(command codex --version </dev/null 2>/dev/null); then
        record_check codex FAIL 'Codex is missing or codex --version failed. Check your Codex installation and PATH.'
        return
    fi
    if [[ ! $output =~ $codex_version_pattern ]]; then
        record_check codex WARN 'Unable to recognize the output of codex --version. Codex 0.174.0 or later is needed.'
        return
    fi

    major=$(normalize_component "${BASH_REMATCH[2]}")
    minor=$(normalize_component "${BASH_REMATCH[3]}")
    patch=$(normalize_component "${BASH_REMATCH[4]}")
    prerelease=${BASH_REMATCH[5]}
    version=$major.$minor.$patch$prerelease${BASH_REMATCH[7]}

    # Only compare the minor component arithmetically when it fits in three digits.
    if [[ $major != 0 || ${#minor} -gt 3 ]] || (( minor > 174 )) ||
        { (( minor == 174 )) && [[ $patch != 0 || -z $prerelease ]]; }; then
        record_check codex PASS 'Codex meets the minimum version of 0.174.0.' "$version"
    else
        record_check codex WARN 'Update Codex to 0.174.0 or later.' "$version"
    fi
}

check_git_checkout() {
    local target_dir="${target_repo_arg:-$PWD}" resolved_dir root inside_work_tree

    if resolved_dir=$(CDPATH= cd -P -- "$target_dir" 2>/dev/null && pwd -P) &&
        root=$(git_probe -C "$resolved_dir" rev-parse --show-toplevel) &&
        inside_work_tree=$(git_probe -C "$resolved_dir" rev-parse --is-inside-work-tree) &&
        [[ -n $root && $inside_work_tree == true ]]; then
        repo_root=$root
        record_check git_checkout PASS 'Target path is inside a Git working tree.'
    else
        record_check git_checkout FAIL 'Target directory is not a non-bare Git working tree. Run from inside a repo or pass --repo <DIR>.'
    fi
}

check_git_compat() {
    local common_dir config_file format_values format_status extension_status include_status conditional_include_status

    if [[ -z $repo_root ]] ||
        ! common_dir=$(git_probe -C "$repo_root" rev-parse --git-common-dir) || [[ -z $common_dir ]]; then
        record_check git_compat FAIL 'Unable to locate the shared Git config.'
        return
    fi
    if [[ $common_dir != /* ]]; then
        common_dir=$repo_root/$common_dir
    fi
    config_file=$common_dir/config
    if [[ ! -f $config_file || ! -r $config_file ]]; then
        record_check git_compat FAIL 'The shared Git config must be a readable regular file.'
        return
    fi

    format_values=$(git_probe config --file "$config_file" --no-includes --type=int --get-all core.repositoryformatversion)
    format_status=$?
    git_probe config --file "$config_file" --no-includes --get-all extensions.worktreeConfig >/dev/null
    extension_status=$?
    git_probe config --file "$config_file" --no-includes --get-all include.path >/dev/null
    include_status=$?
    # Git lowercases the section name when matching config keys.
    git_probe config --file "$config_file" --no-includes --get-regexp '^includeif\..*\.path$' >/dev/null
    conditional_include_status=$?

    if (( format_status > 1 || extension_status > 1 || include_status > 1 || conditional_include_status > 1 )); then
        record_check git_compat FAIL 'Unable to parse the shared Git config or read core.repositoryformatversion as an integer.'
    elif (( format_status == 0 )) && [[ $format_values != 0 ]]; then
        record_check git_compat FAIL 'The shared Git config must declare exactly one core.repositoryformatversion value of 0.'
    elif (( extension_status == 0 )); then
        record_check git_compat FAIL 'The shared Git config declares extensions.worktreeConfig, which Antigravity does not support.'
    elif (( include_status == 0 || conditional_include_status == 0 )); then
        record_check git_compat WARN 'The shared Git config has unexpanded includes. Review them for Git settings that affect Antigravity.'
    elif (( format_status == 1 )); then
        record_check git_compat WARN 'The shared Git config has no explicit core.repositoryformatversion.'
    else
        record_check git_compat PASS 'The shared Git config declares repository format 0 and has no worktreeConfig or includes.'
    fi
}

check_agents_md() {
    local agents_file="$repo_root/AGENTS.md" line_count byte_count
    local count_pattern='^(0|[1-9][0-9]*)$'

    if [[ -z $repo_root ]]; then
        record_check agents_md FAIL 'Unable to locate AGENTS.md without a Git checkout root.'
    elif [[ ! -e $agents_file ]]; then
        if [[ $require_agents_md == true ]]; then
            record_check agents_md FAIL 'AGENTS.md is missing at the checkout root (required by --require-agents-md).'
        else
            record_check agents_md WARN 'No AGENTS.md found at the checkout root. Optional for new repos, but recommended (<=150 lines, <=32 KiB) for shared rules.'
        fi
    elif [[ ! -f $agents_file || ! -r $agents_file ]]; then
        record_check agents_md FAIL 'AGENTS.md exists but is not a readable regular file.'
    elif ! line_count=$(awk 'END { print NR }' "$agents_file" 2>/dev/null) ||
        ! byte_count=$(wc -c 2>/dev/null < "$agents_file"); then
        record_check agents_md FAIL 'Unable to count lines and bytes in AGENTS.md.'
    else
        byte_count=${byte_count//[[:space:]]/}
        if [[ ! $line_count =~ $count_pattern || ! $byte_count =~ $count_pattern ]]; then
            record_check agents_md FAIL 'Unable to count lines and bytes in AGENTS.md.'
        elif (( line_count > 150 || byte_count > 32768 )); then
            record_check agents_md FAIL 'AGENTS.md exceeds the Codex truncation limits of 150 lines and 32 KiB.' '' "$line_count" "$byte_count"
        else
            record_check agents_md PASS 'AGENTS.md is within the Codex truncation limits.' '' "$line_count" "$byte_count"
        fi
    fi
}

check_git
check_agy
check_codex
check_git_checkout
check_git_compat
check_agents_md

if [[ $auth_checked == true ]]; then
    if command codex login status </dev/null >/dev/null 2>&1; then
        record_check codex_auth PASS 'Codex login confirmed.'
    else
        record_check codex_auth WARN 'Unable to confirm Codex login status. Run codex login or check config permissions.'
    fi
elif [[ $json_output == false ]]; then
    printf 'Codex auth check skipped. Use --check-auth to run it.\n'
fi

exit_code=0
if (( fail_count > 0 )) || { [[ $strict == true ]] && (( warn_count > 0 )); }; then
    exit_code=1
fi

if [[ $json_output == true ]]; then
    printf '{"summary":{"pass":%d,"warn":%d,"fail":%d},"exit_code":%d,"auth_checked":%s,"checks":[%s]}\n' \
        "$pass_count" "$warn_count" "$fail_count" "$exit_code" "$auth_checked" "$checks_json"
else
    printf 'Summary: PASS=%d WARN=%d FAIL=%d\n' "$pass_count" "$warn_count" "$fail_count"
fi

exit "$exit_code"
