# block_ - blocks gitx adds to the user's files (~/.gitconfig, ~/.zshrc)

# block_append <file> <block> <state>: append <block> (ending in a newline) to
# <file> after a backup, and record in <state> what was appended, so
# block_remove can take exactly that out again.
block_append() {
  local target=$1 block=$2 state=$3 lead="" created=false backup=""
  if [[ -e ${target} ]]; then
    backup=$(cfg__backup "${target}") || die "${EX_ERROR}" "could not back up ${target}"
    if [[ -s ${target} ]]; then
      lead=$'\n'
      if [[ $(tail -c 1 -- "${target}" | wc -l | tr -d ' ') == 0 ]]; then
        lead=$'\n\n'
      fi
    fi
  else
    created=true
    mkdir -p -- "$(dirname -- "${target}")"
  fi
  printf '%s%s' "${lead}" "${block}" >>"${target}"
  mkdir -p -- "$(dirname -- "${state}")"
  rm -f -- "${state}"
  git config --file "${state}" setup.file "${target}"
  git config --file "${state}" setup.block "${block}"
  git config --file "${state}" setup.lead "${#lead}"
  git config --file "${state}" setup.created "${created}"
  git config --file "${state}" setup.backup "${backup}"
  if [[ -n ${backup} ]]; then
    log_info "backed up $(util_tilde "${target}") to $(util_tilde "${backup}")"
  fi
}

# block_remove <state> <what>: remove the block recorded in <state> from its
# file: exactly the bytes block_append added when they are still at the end,
# otherwise the block's lines wherever they are (the user edited the file).
# <what> names the block in messages.
block_remove() {
  local state=$1 what=$2 target lead created block full size blen tmp
  target=$(git config --file "${state}" --get setup.file 2>/dev/null || true)
  block=$(git config --file "${state}" --get setup.block 2>/dev/null || true)
  if [[ -z ${target} || -z ${block} || ! -f ${target} ]]; then
    return 0
  fi
  block+=$'\n'
  lead=$(git config --file "${state}" --get setup.lead 2>/dev/null || printf '0')
  created=$(git config --file "${state}" --get setup.created 2>/dev/null || printf 'false')
  full=${block}
  if [[ ${lead} == 1 ]]; then
    full=$'\n'${block}
  elif [[ ${lead} == 2 ]]; then
    full=$'\n\n'${block}
  fi
  run_tmpdir
  tmp="${GITX_TMPDIR}/block-remove"
  size=$(wc -c <"${target}" | tr -d ' ')
  blen=$(printf '%s' "${full}" | wc -c | tr -d ' ')
  cfg__backup "${target}" >/dev/null || die "${EX_ERROR}" "could not back up ${target}"
  if ((size >= blen)) && tail -c "${blen}" -- "${target}" | cmp -s - <(printf '%s' "${full}"); then
    # BSD head rejects -c 0
    if ((size > blen)); then
      head -c "$((size - blen))" -- "${target}" >"${tmp}"
    else
      : >"${tmp}"
    fi
  elif ! GITX_B=${block%$'\n'} awk '
      BEGIN { n = split(ENVIRON["GITX_B"], b, "\n") }
      { line[NR] = $0 }
      END {
        for (i = 1; i + n - 1 <= NR && !at; i++) {
          for (j = 1; j <= n && line[i + j - 1] == b[j]; j++) {}
          if (j > n) at = i
        }
        if (!at) exit 1
        for (i = 1; i <= NR; i++) if (i < at || i >= at + n) print line[i]
      }' "${target}" >"${tmp}"; then
    log_warn "the ${what} is no longer in $(util_tilde "${target}"); leaving the file as it is"
    return 0
  fi
  cat -- "${tmp}" >"${target}"
  if [[ ${created} == true && ! -s ${target} ]]; then
    rm -f -- "${target}"
    log_info "removed $(util_tilde "${target}") (gitx had created it)"
  else
    log_info "removed the ${what} from $(util_tilde "${target}")"
  fi
}
