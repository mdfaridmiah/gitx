# cli_ - global flags and argument helpers

# cli_value <flag> <next-arg-count> <value>: guard for "--flag value".
cli_value() {
  if (($2 < 2)) || [[ -z $3 ]]; then
    die "${EX_USAGE}" "$1 needs a value"
  fi
}

# cli_dry_run <command> <args...>: accept only --dry-run (sets REPLY to 0/1).
cli_dry_run() {
  local what=$1
  shift
  REPLY=0
  while (($# > 0)); do
    case $1 in
      --dry-run | -n) REPLY=1 ;;
      *) die "${EX_USAGE}" "unexpected argument '$1'" "usage: gitx ${what} [--dry-run]" ;;
    esac
    shift
  done
}

CLI_ARGS=()
CLI_HELP=0

# Split global flags from the command line. Global flags are accepted
# anywhere, except after a passthrough command (gh, glab, bb, exec) and
# after a literal "--".
cli_parse_args() {
  local cmd_seen=0 passthrough=0
  CLI_ARGS=()
  while (($# > 0)); do
    if ((passthrough)); then
      CLI_ARGS+=("$@")
      break
    fi
    case $1 in
      --)
        shift
        CLI_ARGS+=("$@")
        break
        ;;
      -a | --account)
        if (($# < 2)) || [[ -z $2 ]]; then
          die "${EX_USAGE}" "$1 needs an account alias"
        fi
        OPT_ACCOUNT=$2
        shift
        ;;
      --account=*) OPT_ACCOUNT=${1#--account=} ;;
      --json) OPT_JSON=1 ;;
      -q | --quiet) OPT_QUIET=1 ;;
      -v | --verbose) OPT_VERBOSE=1 ;;
      --debug) OPT_DEBUG=1 ;;
      --no-input) OPT_NO_INPUT=1 ;;
      -y | --yes) OPT_YES=1 ;;
      --no-color) OPT_COLOR=never ;;
      --color=always | --color=never | --color=auto) OPT_COLOR=${1#--color=} ;;
      -h | --help) CLI_HELP=1 ;;
      --version)
        if ((cmd_seen == 0)); then
          CLI_ARGS+=(version)
          cmd_seen=1
        else
          CLI_ARGS+=("$1")
        fi
        ;;
      -*)
        if ((cmd_seen == 0)); then
          die "${EX_USAGE}" "unknown flag '$1'" "run: gitx help"
        fi
        CLI_ARGS+=("$1")
        ;;
      *)
        CLI_ARGS+=("$1")
        if ((cmd_seen == 0)); then
          cmd_seen=1
          case $1 in
            gh | glab | bb | exec) passthrough=1 ;;
            *) ;;
          esac
        fi
        ;;
    esac
    shift
  done
}

cli_no_args() {
  local what=$1
  shift
  if (($# > 0)); then
    die "${EX_USAGE}" "gitx ${what} takes no arguments (got '$1')"
  fi
}
