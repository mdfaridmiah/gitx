# self_ - where this gitx is installed, for programs that run it (git)

# The path this gitx was started by, absolute (set by main; the Nix wrapper
# passes it in GITX_ARGV0).
GITX_SELF=""
# PATH as gitx got it, before self_path_fallback widened gitx's own: what the
# user's shell finds (doctor reports on it).
GITX_USER_PATH=""

# True when a file looks like this gitx (the script or its Nix wrapper).
self_is_gitx() {
  local real
  real=$(util_resolve_file "$1" 2>/dev/null || printf '%s' "$1")
  head -c 8192 -- "${real}" 2>/dev/null | grep -q -e 'one CLI for multiple Git hosting accounts' -e '\.gitx-wrapped'
}

# A directory holding gitx that survives upgrades: a Nix profile instead of a
# store path (which changes with every build).
self_stable_bin() {
  local dir
  dir=$(dirname -- "$1")
  if util_in_nix_store "${dir}"; then
    for dir in "${HOME}/.nix-profile/bin" "/etc/profiles/per-user/${USER:-$(id -un)}/bin" \
      "${XDG_STATE_HOME:-${HOME}/.local/state}/nix/profile/bin" /run/current-system/sw/bin; do
      if [[ -x ${dir}/gitx ]]; then
        printf '%s\n' "${dir}"
        return 0
      fi
    done
    dir="${HOME}/.nix-profile/bin"
  fi
  printf '%s\n' "${dir}"
}

# PATH with the usual homes of gh, glab, twg and the like appended (REPLY),
# for when git runs gitx with a minimal PATH (Homebrew, GUI apps). Appended,
# never prepended: whatever the user's PATH finds wins. GITX_FALLBACK_PATH
# replaces the list (tests keep it empty, to not depend on the machine).
self_path_fallback() {
  local path=$1 dir
  local -a dirs
  if [[ -n ${GITX_FALLBACK_PATH+x} ]]; then
    IFS=: read -r -a dirs <<<"${GITX_FALLBACK_PATH}"
  else
    dirs=("${HOME}/.nix-profile/bin" "/etc/profiles/per-user/${USER:-$(id -un)}/bin"
      "${XDG_STATE_HOME:-${HOME}/.local/state}/nix/profile/bin" /run/current-system/sw/bin
      /opt/homebrew/bin /usr/local/bin)
  fi
  for dir in ${dirs[@]+"${dirs[@]}"}; do
    if [[ -n ${dir} && -d ${dir} && ":${path}:" != *":${dir}:"* ]]; then
      path+="${path:+:}${dir}"
    fi
  done
  REPLY=${path}
}

# The gitx that git runs as its credential helper (REPLY), by a full path:
# tools such as Homebrew run git with a minimal PATH that lacks gitx. The
# gitx on PATH, else this one, in a directory that survives upgrades; never
# a Nix store path. Empty when there is no such path.
self_helper_path() {
  local path
  REPLY=""
  path=$(PATH=${GITX_USER_PATH:-${PATH}} command -v gitx 2>/dev/null || true)
  if [[ ${path} != /* ]] || ! self_is_gitx "${path}"; then
    path=${GITX_SELF}
  fi
  if [[ ${path} != /* ]]; then
    return 0
  fi
  if util_in_nix_store "${path}"; then
    path="$(self_stable_bin "${path}")/gitx"
  fi
  if util_in_nix_store "${path}" || [[ ! -x ${path} ]]; then
    return 0
  fi
  REPLY=${path}
}
