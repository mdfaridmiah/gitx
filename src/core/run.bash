# run_ - external commands, the scratch directory, cleanup

GITX_TMPDIR=""
GITX_ROLLBACK_ACCOUNT=""
RUN_OUT=""
RUN_ERR=""
RUN_RC=0

# Private scratch directory (0700), removed on exit. Created by main so that
# command substitutions never create stray copies.
run_tmpdir() {
  if [[ -z ${GITX_TMPDIR} ]]; then
    GITX_TMPDIR=$(mktemp -d "${TMPDIR:-/tmp}/gitx.XXXXXX") || die "${EX_ERROR}" "cannot create a temporary directory"
  fi
}

# run_capture <cmd...>: run a command, capturing RUN_OUT, RUN_ERR, RUN_RC.
# Used for API calls only; token values never go through it.
run_capture() {
  run_tmpdir
  RUN_RC=0
  "$@" >"${GITX_TMPDIR}/out" 2>"${GITX_TMPDIR}/err" || RUN_RC=$?
  RUN_OUT=$(<"${GITX_TMPDIR}/out")
  RUN_ERR=$(<"${GITX_TMPDIR}/err")
  : >"${GITX_TMPDIR}/out"
  : >"${GITX_TMPDIR}/err"
  return 0
}

# Run a command from / so repository context never changes its behaviour.
run_in_root() {
  (cd / && exec "$@")
}

# Undo a half-finished `account add`, remove scratch files. Runs on EXIT and
# before exec (where EXIT traps do not fire).
run_cleanup() {
  local alias=${GITX_ROLLBACK_ACCOUNT}
  GITX_ROLLBACK_ACCOUNT=""
  if [[ -n ${alias} ]]; then
    cfg_invalidate
    cfg_load
    secret_delete "${alias}" >/dev/null 2>&1 || true
    git config --file "${GITX_CFG_FILE}" --remove-section "account.${alias}" >/dev/null 2>&1 || true
    log_info "account '${alias}' was not added"
  fi
  if [[ -n ${GITX_TMPDIR} ]]; then
    rm -rf -- "${GITX_TMPDIR}"
    GITX_TMPDIR=""
  fi
}

# Fail with a helpful message when a required external command is missing.
run_require() {
  local cmd=$1 why=${2:-}
  if ! util_has_cmd "${cmd}"; then
    die "${EX_ERROR}" "required command '${cmd}' not found${why:+ (${why})}" \
      "install it, or run 'gitx doctor' once available"
  fi
}
