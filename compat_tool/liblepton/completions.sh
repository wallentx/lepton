#!/bin/bash
# Bash completions for lepton.
#
# Commands that act on a running container complete the names of running
# contexts and of the Steam games they belong to. `start` and `cleanup` also
# game names of running contexts and contexts.

_LEPTON_COMPLETIONS_SOURCE="$(readlink -f -- "${BASH_SOURCE[0]}" 2>/dev/null || printf '%s' "${BASH_SOURCE[0]}")"
LEPTON_DIR=$( cd -- "$( dirname -- "${_LEPTON_COMPLETIONS_SOURCE}" )" &> /dev/null && pwd )

# Print the liblepton directory. `install_completions` copies this file out of
# the compat tool, in which case it is found through the `lepton` alias/command.
function _lepton_find_dir()
{
    local CANDIDATE
    for CANDIDATE in "${LEPTON_DIR}" \
                     "$(dirname -- "${BASH_ALIASES[lepton]:-/nonexistent/x}")/liblepton" \
                     "$(dirname -- "$(readlink -f -- "$(type -P lepton 2>/dev/null)" 2>/dev/null)")/liblepton"; do
        if [[ -f "${CANDIDATE}/liblepton.sh" ]]; then
            printf '%s\n' "${CANDIDATE}"
            return 0
        fi
    done
    return 1
}

# Run "$@" in a subshell with liblepton loaded, errors silenced
function _lepton_lib()
{
    local DIR
    DIR="$(_lepton_find_dir)" || return 1
    (
        LIBLEPTON_STRICT=false
        source "${DIR}/liblepton.sh" >/dev/null 2>&1 || exit 1
        "$@"
    ) 2>/dev/null
}

# Kept for anyone using these from their shell
function list_live_contexts() { _lepton_lib list_live_contexts; }
function list_contexts() { _lepton_lib list_contexts; }
function list_android_games() { _lepton_lib list_android_games; }
function list_live_android_games() { _lepton_lib list_live_android_games "${1:-}"; }
function find_steam_app_dir() { _lepton_lib find_steam_app_dir "$1"; }

# --- Queries, run inside _lepton_lib ---

# Names of the installed Steam games that contain an .apk
function _lepton_q_games()
{
    list_android_games | sed 's/^"//; s/"$//'
}

# Running contexts, then the names of the games running in them
function _lepton_q_live_targets()
{
    local LIVE GAME APPID
    LIVE="$(list_live_contexts)"
    [[ -n "${LIVE}" ]] || return 0
    println "${LIVE}"
    # One pass over the manifests instead of a podman call per game
    while IFS= read -r GAME; do
        APPID="$(grep "\"appid\"" "${GAME}" | cut -d'"' -f4)"
        if grep -Fxq "steamlaunch-${APPID}" <<<"${LIVE}"; then
            grep "\"name\"" "${GAME}" | cut -d'"' -f4
        fi
    done < <(list_appmanifests)
}

# Targets for `start`: running contexts and games
function _lepton_q_start_targets()
{
    list_live_contexts
    _lepton_q_games
}

# Targets for `cleanup`: all contexts, running or stopped, and games
function _lepton_q_cleanup_targets()
{
    list_contexts
    _lepton_q_games
}

# --- Helpers ---

# Undo shell quoting of a (possibly partial) word
function _lepton_dequote()
{
    local IN="$1" OUT="" I C
    case "${IN}" in
        \"*) IN="${IN#\"}"; IN="${IN%\"}"; printf '%s' "${IN//\\\"/\"}"; return ;;
        \'*) IN="${IN#\'}"; printf '%s' "${IN%\'}"; return ;;
    esac
    for (( I = 0; I < ${#IN}; I++ )); do
        C="${IN:I:1}"
        if [[ "${C}" == "\\" ]]; then
            (( I++ ))
            C="${IN:I:1}"
        fi
        OUT+="${C}"
    done
    printf '%s' "${OUT}"
}

# Add each line of stdin starting with $1 to COMPREPLY, once
function _lepton_add_matching()
{
    local PREFIX="$1" LINE EXISTING
    while IFS= read -r LINE; do
        [[ -n "${LINE}" && "${LINE}" == "${PREFIX}"* ]] || continue
        for EXISTING in "${COMPREPLY[@]}"; do
            [[ "${EXISTING}" == "${LINE}" ]] && continue 2
        done
        COMPREPLY+=( "${LINE}" )
    done
}

# Complete directories and .apk files
function _lepton_add_apks_and_dirs()
{
    local PATH_ENTRY
    while IFS= read -r PATH_ENTRY; do
        if [[ -d "${PATH_ENTRY}" || "${PATH_ENTRY}" == *.[aA][pP][kK] ]]; then
            COMPREPLY+=( "${PATH_ENTRY}" )
        fi
    done < <(compgen -f -- "$1")
}

function _lepton_add_dirs()
{
    local PATH_ENTRY
    while IFS= read -r PATH_ENTRY; do
        COMPREPLY+=( "${PATH_ENTRY}" )
    done < <(compgen -d -- "$1")
}

function _lepton_is_apk_or_dir()
{
    [[ -d "$1" || "$1" == *.[aA][pP][kK] ]]
}

_lepton_completions()
{
    local LEPTON_COMMANDS=(
        start
        stop
        kill
        kill_all
        shell
        attach
        run
        exec
        cleanup
        cleanup_all
        logcat
        logsetup
        install_app
        install_completions
        perfetto
        ps
        list_containers
        bootchart
        collect_logs
        help
        unreal_vr_test
        sysbake
        extract
        start_early_debug

        # Debugging commands
        gdb_server
        lldb_server
        gdb_attach
        lldb_attach
        kill_gdb_server
        kill_lldb_server
        adb_pair

        apk_info
        wait_for_prop
        version
    )

    # Re-join words that readline split at '=', so that `--config=x` is one
    # word whether or not '=' is in COMP_WORDBREAKS.
    local -a WORDS=()
    local CWORD=0 I W PREV_RAW=""
    for (( I = 0; I < ${#COMP_WORDS[@]}; I++ )); do
        W="${COMP_WORDS[I]}"
        if (( I > 1 )) && [[ "${W}" == "=" || "${PREV_RAW}" == "=" ]]; then
            WORDS[-1]+="${W}"
        else
            WORDS+=( "${W}" )
        fi
        PREV_RAW="${W}"
        if (( I == COMP_CWORD )); then
            CWORD=$(( ${#WORDS[@]} - 1 ))
        fi
    done

    local RAW_CUR="${WORDS[CWORD]:-}"
    local CUR
    CUR="$(_lepton_dequote "${RAW_CUR}")"
    local CMD="${WORDS[1]:-}"

    COMPREPLY=()
    compopt +o default 2>/dev/null

    if (( CWORD == 1 )); then
        _lepton_add_matching "${CUR}" < <(printf '%s\n' "${LEPTON_COMMANDS[@]}")
        return
    fi

    # Matches are quoted like file names, so game names with spaces work
    compopt -o filenames 2>/dev/null

    case "${CMD}" in
        start)
            if (( CWORD == 2 )); then
                _lepton_add_matching "${CUR}" < <(_lepton_lib _lepton_q_start_targets)
                _lepton_add_apks_and_dirs "${CUR}"
            elif (( CWORD == 3 )); then
                # The .apk to launch if the game has more than one
                local GAME GAME_DIR APK
                GAME="$(_lepton_dequote "${WORDS[2]}")"
                if ! _lepton_is_apk_or_dir "${GAME}" && GAME_DIR="$(_lepton_lib find_steam_app_dir "${GAME}")"; then
                    _lepton_add_matching "${CUR}" < <(
                        for APK in "${GAME_DIR}"/*.apk; do
                            [[ -e "${APK}" ]] && basename -- "${APK}"
                        done
                    )
                fi
            fi
            ;;
        cleanup)
            if (( CWORD == 2 )); then
                _lepton_add_matching "${CUR}" < <(_lepton_lib _lepton_q_cleanup_targets)
                _lepton_add_apks_and_dirs "${CUR}"
            fi
            ;;
        apk_info)
            if (( CWORD == 2 )); then
                _lepton_add_apks_and_dirs "${CUR}"
            fi
            ;;
        install_app)
            if (( CWORD == 2 )); then
                _lepton_add_matching "${CUR}" < <(_lepton_lib _lepton_q_live_targets)
            elif (( CWORD == 3 )); then
                _lepton_add_apks_and_dirs "${CUR}"
            elif [[ "--wait-for-debugger" == "${CUR}"* ]]; then
                COMPREPLY=( "--wait-for-debugger" )
            fi
            ;;
        extract)
            if (( CWORD == 2 )); then
                _lepton_add_matching "${CUR}" < <(_lepton_lib _lepton_q_live_targets)
            elif (( CWORD == 4 )); then
                # Destination directory
                _lepton_add_dirs "${CUR}"
            fi
            ;;
        perfetto)
            # lepton perfetto [--config=<name|file>] <context>
            local CONTEXT_POS=2
            if [[ "${WORDS[2]:-}" == --config=* ]] && (( CWORD > 2 )); then
                CONTEXT_POS=3
            fi
            if (( CWORD == 2 )) && [[ "${RAW_CUR}" == --config=* ]]; then
                compopt +o filenames 2>/dev/null
                local VALUE="${RAW_CUR#--config=}" REPLY_PREFIX="--config="
                # readline only replaces the part after '=' if it splits there
                if [[ "${COMP_WORDBREAKS}" == *=* ]]; then
                    REPLY_PREFIX=""
                fi
                local CFG
                while IFS= read -r CFG; do
                    CFG="$(basename -- "${CFG}" .cfg)"
                    [[ "${CFG}" == "${VALUE}"* ]] && COMPREPLY+=( "${REPLY_PREFIX}${CFG}" )
                done < <(compgen -G "$(_lepton_find_dir)/perfetto/*.cfg")
            elif (( CWORD == CONTEXT_POS )); then
                _lepton_add_matching "${CUR}" < <(_lepton_lib _lepton_q_live_targets)
                if (( CWORD == 2 )) && [[ "--config=" == "${CUR}"* ]]; then
                    COMPREPLY+=( "--config=" )
                    # Only offered on its own when nothing else matches
                    if (( ${#COMPREPLY[@]} == 1 )); then
                        compopt +o filenames -o nospace 2>/dev/null
                    fi
                fi
            fi
            ;;
        shell|attach|run|exec|stop|kill|logcat|logsetup|wait_for_prop|\
        gdb_server|lldb_server|gdb_attach|lldb_attach|kill_gdb_server|kill_lldb_server|\
        adb_pair)
            if (( CWORD == 2 )); then
                _lepton_add_matching "${CUR}" < <(_lepton_lib _lepton_q_live_targets)
            fi
            ;;
    esac
}
complete -F _lepton_completions lepton

# Only when sourced from the compat tool itself, not from an installed copy
if [[ -f "${LEPTON_DIR}/liblepton.sh" ]]; then
    alias lepton="$(dirname "${LEPTON_DIR}")/lepton"
    alias cdf="cd \"$(dirname "${LEPTON_DIR}")\""
fi
