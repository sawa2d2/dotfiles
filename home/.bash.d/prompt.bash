#!/usr/bin/env bash

# Minimal Bash prompt with Git integration.

# Load Git prompt support if available.
if ! declare -F __git_ps1 > /dev/null; then
  for file in \
    /usr/lib/git-core/git-sh-prompt \
    /usr/share/git/completion/git-prompt.sh \
    /etc/bash_completion.d/git-prompt; do
    if [[ -f "$file" ]]; then
      source "$file"
      break
    fi
  done
fi

# Prompt colors are generated from theme/colors.sh.
source "$DOTPATH/theme/generated/bash-prompt.bash"

# Abbreviate the working directory to its last two components.
_prompt_path() {
  local path="$PWD"
  local relative

  # Display HOME as ~.
  if [[ "$path" == "$HOME" ]]; then
    printf '~'
    return
  fi

  if [[ "$path" == "$HOME/"* ]]; then
    path="~${path#"$HOME"}"
  fi

  # Preserve root.
  if [[ "$path" == "/" ]]; then
    printf '/'
    return
  fi

  # Count directory components, ignoring the root or home prefix.
  relative="${path#\~/}"
  relative="${relative#/}"

  local current="${relative##*/}"
  local parent="${relative%/*}"

  if [[ "$parent" == "$relative" || "$parent" != */* ]]; then
    printf '%s' "$path"
  else
    printf '.../%s/%s' "${parent##*/}" "$current"
  fi
}

# Build the prompt.
_prompt_command() {
  local status=$?

  #history -a
  #history -n

  local path branch="" dirty="" staged="" divergence="" ahead=0 behind=0
  local status_output line upstream="" upstream_ab=""
  local git_color

  path="$(_prompt_path)"

  # Detect Git branch and working tree state with one Git process.
  # --no-optional-locks keeps the prompt from contending for index.lock;
  # untracked files are ignored, and the upstream is never fetched.
  if status_output=$(git --no-optional-locks status --porcelain=v2 --branch \
    --untracked-files=no 2> /dev/null); then
    while IFS= read -r line; do
      case $line in
      "# branch.head "*) branch=${line#"# branch.head "} ;;
      "# branch.upstream "*) upstream=${line#"# branch.upstream "} ;;
      "# branch.ab "*)
        upstream_ab=1
        read -r ahead behind <<< "${line#"# branch.ab "}"
        ahead=${ahead#+}
        behind=${behind#-}
        ;;
      # Changed entries: X is the staged state, Y the unstaged state.
      [12u]" "*)
        [[ ${line:2:1} != . ]] && staged="+"
        [[ ${line:3:1} != . ]] && dirty="*"
        ;;
      esac
    done <<< "$status_output"
    if [[ $branch == "(detached)" ]]; then
      branch=$(git rev-parse --short HEAD 2> /dev/null)
    fi
    ((ahead > 0)) && divergence="+$ahead"
    ((behind > 0)) && divergence+="-$behind"
  fi

  # Choose Git color based on status.
  if [[ -n "$upstream" && -z "$upstream_ab" ]]; then
    git_color="$_PROMPT_GIT_GONE"
  elif [[ -n "$dirty" && -n "$staged" ]]; then
    git_color="$_PROMPT_GIT_MIXED"
  elif [[ -n "$dirty" ]]; then
    git_color="$_PROMPT_GIT_DIRTY"
  elif [[ -n "$staged" ]]; then
    git_color="$_PROMPT_GIT_STAGED"
  else
    git_color="$_PROMPT_GIT_CLEAN"
  fi

  # Optionally prepend native local time, then the previous command status.
  PS1=""
  if [[ ${_PROMPT_SHOW_TIME:-0} == 1 ]]; then
    PS1="${_PROMPT_TIME}[\\t]${_PROMPT_RESET} "
  fi

  if ((status != 0)); then
    PS1+="${_PROMPT_GIT_MIXED}✘${_PROMPT_RESET} "
  fi

  PS1+="${path}"

  if [[ -n "$branch" ]]; then
    PS1+=" ${git_color}(${branch}${divergence:+ ${divergence}}"
    [[ -n "$dirty" ]] && PS1+=" *"
    [[ -n "$staged" ]] && PS1+=" +"
    PS1+=")${_PROMPT_RESET}"
  fi

  # $ for regular users, # for root.
  [[ -n "$branch" ]] && PS1+=" "
  PS1+="${_PROMPT_RESET}\\\$ "
}

PROMPT_COMMAND=_prompt_command
