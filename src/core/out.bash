# out_ - output helpers: the program name in text, tables, JSON, results

# Rewrite "gitx <command>" in user-facing text (stdin) to the invoked name.
# Never touches "!gitx credential", paths or config keys.
out_prog() {
  if [[ ${GITX_PROG} == gitx ]]; then
    cat
    return 0
  fi
  # -u: pass each line on as it is written. Buffered, a piped or redirected
  # stdout would come out after every warning gitx wrote to stderr.
  sed -u -E \
    -e "s/(^|[^!./A-Za-z0-9_-])gitx( +)(${GITX_SUBCOMMANDS})([^A-Za-z0-9_-]|\$)/\1${GITX_PROG}\2\3\4/g" \
    -e "s/(^|[^!./A-Za-z0-9_-])gitx( +)([-[<])/\1${GITX_PROG}\2\3/g"
}

# Same, for one string -> REPLY.
out_prog_text() {
  if [[ ${GITX_PROG} == gitx ]]; then
    REPLY=$1
    return 0
  fi
  REPLY=$(printf '%s\n' "$1" | out_prog)
}

out_json_errors_extra() {
  if ! util_has_cmd jq; then
    printf '{}\n'
    return 0
  fi
  printf '%s\n' ${CFG_ERRORS[@]+"${CFG_ERRORS[@]}"} | jq -cRn '{errors: [inputs]}'
}

# Print tab-separated rows as aligned columns (first row is the header).
out_table() {
  awk -F '\t' '
    { rows[NR] = $0; for (i = 1; i <= NF; i++) if (length($i) > w[i]) w[i] = length($i); if (NF > nf) nf = NF }
    END {
      for (r = 1; r <= NR; r++) {
        n = split(rows[r], f, "\t"); line = ""
        for (i = 1; i <= n; i++) line = line (i < n ? sprintf("%-" w[i] "s  ", f[i]) : f[i])
        sub(/[ ]+$/, "", line); print line
      }
    }'
}

out_require_json() {
  run_require jq "needed for --json output"
}

# out_done <message> <json-object>: report a completed change.
out_done() {
  if [[ ${OPT_JSON} == 1 ]]; then
    printf '%s\n' "$2"
  elif [[ ${OPT_QUIET} != 1 ]]; then
    out_prog_text "$1"
    printf '%s\n' "${REPLY}"
  fi
}

# Print a file indented, for previews.
out_indent() {
  local line
  while IFS= read -r line || [[ -n ${line} ]]; do
    printf '    %s\n' "${line}"
  done <"$1"
}
