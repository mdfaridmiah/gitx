# The gh, glab and bb sources: launchers for the provider CLIs

# shell__launcher <provider>: write the launcher of the provider's CLI and set
# REPLY to its directory.
shell__launcher() {
  local tool run
  case $1 in
    github) tool=gh run='exec gitx gh "$@"' ;;
    gitlab) tool=glab run='exec gitx glab "$@"' ;;
    # twg itself, not `twg bitbucket` like gitx bb
    bitbucket) tool=twg run='GITX_LAUNCHED=twg exec gitx bb "$@"' ;;
    *) return 1 ;;
  esac
  shell__write_launcher "$1" "${tool}" "runs ${tool} as this terminal's account" "${run}"
  REPLY=${REPLY%/*}
}

# The CLI a provider's launcher stands for.
shell__tool() {
  case $1 in
    github) printf 'gh\n' ;;
    gitlab) printf 'glab\n' ;;
    bitbucket) printf 'twg\n' ;;
    *) printf '%s\n' "$1" ;;
  esac
}
