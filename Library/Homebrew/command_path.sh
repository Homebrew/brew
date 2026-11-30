# does the quickest output of brew command possible for the basic cases of an
# official Bash or Ruby normal or dev-cmd command.
# HOMEBREW_LIBRARY is set by brew.sh
# shellcheck disable=SC2154
homebrew-command-path() {
  case "$1" in
    # check we actually have command and not e.g. commandsomething
    command) ;;
    command*) return 1 ;;
    *) ;;
  esac

  local first_command
  local -a command_paths=()
  for arg in "$@"
  do
    if [[ -z "${first_command}" && "${arg}" == "command" ]]
    then
      first_command=1
      continue
    elif [[ -f "${HOMEBREW_LIBRARY}/Homebrew/cmd/${arg}.sh" ]]
    then
      command_paths+=("${HOMEBREW_LIBRARY}/Homebrew/cmd/${arg}.sh")
    elif [[ -f "${HOMEBREW_LIBRARY}/Homebrew/dev-cmd/${arg}.sh" ]]
    then
      command_paths+=("${HOMEBREW_LIBRARY}/Homebrew/dev-cmd/${arg}.sh")
    elif [[ -f "${HOMEBREW_LIBRARY}/Homebrew/cmd/${arg}.rb" ]]
    then
      command_paths+=("${HOMEBREW_LIBRARY}/Homebrew/cmd/${arg}.rb")
    elif [[ -f "${HOMEBREW_LIBRARY}/Homebrew/dev-cmd/${arg}.rb" ]]
    then
      command_paths+=("${HOMEBREW_LIBRARY}/Homebrew/dev-cmd/${arg}.rb")
    else
      return 1
    fi
  done

  [[ -n "${command_paths[0]:-}" ]] || return 1
  printf '%s\n' "${command_paths[@]}"
}
