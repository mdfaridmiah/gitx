# main - the entry point

main() {
  trap 'exit 130' INT
  trap 'exit 143' TERM
  trap run_cleanup EXIT
  if [[ -n ${GITX_DEBUG:-} ]] && util_bool "${GITX_DEBUG}"; then
    OPT_DEBUG=1
  fi
  # The name gitx was started as. The Nix wrapper passes it in GITX_ARGV0
  # (a wrapped bash script's own $0 is its file); never pass it on.
  GITX_PROG=$(basename -- "${GITX_ARGV0:-$0}")
  GITX_SELF=${GITX_ARGV0:-$0}
  if [[ ${GITX_SELF} != /* ]]; then
    GITX_SELF="${PWD%/}/${GITX_SELF#./}"
  fi
  unset GITX_ARGV0
  if ! util_valid_name "${GITX_PROG}"; then
    GITX_PROG="gitx"
  fi
  # A launcher of gitx use (twg) says what it stands for; never pass it on.
  GITX_LAUNCHED_AS=${GITX_LAUNCHED:-}
  unset GITX_LAUNCHED
  # Run by the shell integration (gitx use): shell code goes to fd 3, which
  # the shell evaluates, and everything else (help, errors) to stderr.
  if [[ -n ${GITX_SHELL_PATH+x} ]]; then
    exec 3>&1 1>&2
  fi
  cfg_init_paths
  shell_strip_path "${PATH}"
  PATH=${REPLY}
  # tools that run git with a minimal PATH (Homebrew, GUI apps) start gitx
  # without the user's: still find gh, glab and twg
  GITX_USER_PATH=${PATH}
  self_path_fallback "${PATH}"
  PATH=${REPLY}
  cli_parse_args "$@"
  run_tmpdir
  cli_dispatch
}

# Run main only when executed, not when sourced (tests source this file).
if ! (return 0 2>/dev/null); then
  set -o errexit -o nounset -o pipefail
  umask 077
  main "$@"
fi
