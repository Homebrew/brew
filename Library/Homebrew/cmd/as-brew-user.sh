# Documentation defined in Library/Homebrew/cmd/as-brew-user.rb

# Route before bin/brew filters the caller's environment.
homebrew-as-brew-user-shim()
{
  local prefix=/opt/homebrew
  [[ "${OSTYPE}" == linux* ]] && prefix=/home/linuxbrew/.linuxbrew

  # Match brew.sh's handling of -v before as-brew-user consumes it.
  [[ "${1:-}" == -v && "$#" -gt 1 ]] && set -- "${@:2}" -v
  homebrew-command-needs-owner "$@" && set -- as-brew-user "$@"
  exec "${HOMEBREW_PREFIX:-${prefix}}/bin/brew" "$@"
}

homebrew-command-needs-owner()
{
  case "${1:-}" in
    install | instal | reinstall | uninstall | uninstal | remove | rm | upgrade | outdated | \
      update | up | update-reset | update-if-needed | cleanup | autoremove | link | ln | unlink | pin | unpin | \
      postinstall | post_install | migrate | tap | untap | trust | untrust | doctor | dr | \
      analytics | completions | developer | bundle | tab | version-install | setup-ruby | vendor-install) ;;
    *) return 1 ;;
  esac

  [[ "$1" == tap && "$#" == 1 ]] && return 1

  local arg relative_path="" end_of_options="" bundle_user=""
  for arg in "${@:2}"
  do
    [[ "$1" != bundle && "${arg#*=}" != /* && -e "${arg#*=}" ]] && relative_path=1
    [[ -z "${end_of_options}" ]] || continue
    case "${arg}" in
      --) end_of_options=1 ;;
      --help | -h | --usage | '-?') return 1 ;;
      --install) bundle_user=owner ;;
      add | check | dump | edit | env | exec | list | remove | sh) bundle_user="${bundle_user:-caller}" ;;
      *) ;;
    esac
  done

  if [[ "$1" == bundle && "${bundle_user}" == caller ]]
  then
    # Even read-only bundle commands normally try to update the prefix.
    export HOMEBREW_NO_AUTO_UPDATE=1
    return 1
  elif [[ "$1" != bundle && -z "${relative_path}" && ("${PWD}" == "${HOME}" || "${PWD}" == "${HOME}/"*) ]]
  then
    # The owner may be unable to enter the caller's home.
    cd / || exit 1
  fi
  return 0
}

homebrew-as-brew-user()
{
  # HOMEBREW_LIBRARY is set by bin/brew.
  # shellcheck disable=SC1091,SC2154
  source "${HOMEBREW_LIBRARY}/Homebrew/utils/as_user.sh"
  homebrew-as-user as-brew-user "$@"
}
