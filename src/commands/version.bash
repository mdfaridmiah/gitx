# gitx version

# gitx help version
help_version() {
  printf 'Usage: gitx version\n\nShow the gitx version.\n'
}

cmd_version() {
  if [[ ${OPT_JSON} == 1 ]]; then
    out_require_json
    jq -n --arg version "${GITX_VERSION}" --argjson schema "${GITX_SCHEMA_VERSION}" \
      --arg bash "${BASH_VERSION}" --arg homepage "${GITX_HOMEPAGE}" \
      '{version: $version, schemaVersion: $schema, bash: $bash, homepage: $homepage}'
    return 0
  fi
  if [[ ${OPT_QUIET} == 1 ]]; then
    printf '%s\n' "${GITX_VERSION}"
    return 0
  fi
  printf 'gitx %s (%s)\n' "${GITX_VERSION}" "${GITX_HOMEPAGE}"
}
