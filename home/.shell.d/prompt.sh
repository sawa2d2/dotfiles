# Toggle timestamps in this shell; the flag is intentionally not exported.
ptime() {
    if (($# != 0)); then
        printf 'Usage: ptime\n' >&2
        return 2
    fi

    if [[ ${_PROMPT_SHOW_TIME:-0} == 1 ]]; then
        _PROMPT_SHOW_TIME=0
    else
        _PROMPT_SHOW_TIME=1
    fi
}
