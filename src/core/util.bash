# util_ - small helpers: paths, strings, versions, dates

util_lower() {
  printf '%s\n' "$1" | tr '[:upper:]' '[:lower:]'
}

# Expand a leading "~" to $HOME. Other forms (~user) are left untouched.
# shellcheck disable=SC2088 # matching a literal "~" is the point
util_expand_home() {
  case $1 in
    "~") printf '%s\n' "${HOME}" ;;
    "~/"*) printf '%s\n' "${HOME}/${1#"~/"}" ;;
    *) printf '%s\n' "$1" ;;
  esac
}

# git-style boolean: true/yes/on/1/"" -> 0, false/no/off/0 -> 1, else 2.
util_bool() {
  case $1 in
    "" | [Tt][Rr][Uu][Ee] | [Yy][Ee][Ss] | [Oo][Nn] | 1) return 0 ;;
    [Ff][Aa][Ll][Ss][Ee] | [Nn][Oo] | [Oo][Ff][Ff] | 0) return 1 ;;
    *) return 2 ;;
  esac
}

# True if path equals prefix or lies below it (path-component aware).
util_path_within() {
  local path=$1 prefix=${2%/}
  if [[ -z ${prefix} ]]; then
    return 0
  fi
  case ${path} in
    "${prefix}" | "${prefix}"/*) return 0 ;;
    *) return 1 ;;
  esac
}

# Physical (symlink-free) absolute path of an existing directory.
util_physical_dir() {
  (cd -P -- "$1" 2>/dev/null && pwd -P)
}

# Resolve symlinks of a file path, portable (no readlink -f on old macOS).
util_resolve_file() {
  local path=$1 dir base target hops=0
  while [[ -L ${path} ]]; do
    hops=$((hops + 1))
    if ((hops > 40)); then
      return 1
    fi
    target=$(readlink -- "${path}") || return 1
    case ${target} in
      /*) path=${target} ;;
      *) path="$(dirname -- "${path}")/${target}" ;;
    esac
  done
  dir=$(util_physical_dir "$(dirname -- "${path}")") || return 1
  base=$(basename -- "${path}")
  printf '%s/%s\n' "${dir%/}" "${base}"
}

# Octal permission bits of a file (GNU stat, then BSD stat).
util_file_mode() {
  stat -c '%a' -- "$1" 2>/dev/null || stat -f '%Lp' -- "$1" 2>/dev/null
}

# Path with a leading $HOME shown as "~" (git expands "~/" in include paths
# and gitdir: conditions, so written config stays independent of $HOME).
# shellcheck disable=SC2088 # a literal "~" is the point
util_tilde() {
  local home
  for home in "${HOME%/}" "$(util_physical_dir "${HOME}" || true)"; do
    [[ -n ${home} ]] || continue
    case $1 in
      "${home}")
        printf '~\n'
        return 0
        ;;
      "${home}"/*)
        printf '~/%s\n' "${1#"${home}"/}"
        return 0
        ;;
      *) ;;
    esac
  done
  printf '%s\n' "$1"
}

# Lexically normalize an absolute path: drop "." and empty parts, apply "..".
util_normalize_path() {
  local part out=""
  local -a parts=()
  IFS=/ read -r -a parts <<<"$1"
  for part in ${parts[@]+"${parts[@]}"}; do
    case ${part} in
      "" | .) ;;
      ..) out=${out%/*} ;;
      *) out+="/${part}" ;;
    esac
  done
  printf '%s\n' "${out:-/}"
}

# Quote one word for sh, in single quotes.
util_shell_quote() {
  local q="'\\''"
  printf "'%s'\n" "${1//\'/${q}}"
}

# True if a path lies inside the Nix store (world-readable, garbage collected),
# by its logical or physical (symlink-free) location.
util_in_nix_store() {
  local store=${NIX_STORE:-/nix/store} phys
  store=${store%/}
  if util_path_within "$1" "${store}"; then
    return 0
  fi
  phys=$(util_physical_dir "${store}" || true)
  [[ -n ${phys} && ${phys} != "${store}" ]] && util_path_within "$1" "${phys}"
}

util_valid_name() {
  [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]
}

util_has_cmd() {
  command -v "$1" >/dev/null 2>&1
}

# util_line_in <needle> <newline-separated lines>: exact line match, no pipes.
util_line_in() {
  case $'\n'"$2"$'\n' in
    *$'\n'"$1"$'\n'*) return 0 ;;
    *) return 1 ;;
  esac
}

# Number of non-empty lines.
util_count_lines() {
  local line n=0
  while IFS= read -r line; do
    if [[ -n ${line} ]]; then
      n=$((n + 1))
    fi
  done <<<"$1"
  printf '%s\n' "${n}"
}

# Join non-empty lines with ", ".
util_join_lines() {
  local line out=""
  while IFS= read -r line; do
    if [[ -n ${line} ]]; then
      out+="${out:+, }${line}"
    fi
  done <<<"$1"
  printf '%s\n' "${out}"
}

# Loopback hosts are the only ones that may be reached over plain http.
util_is_loopback() {
  case $1 in
    127.0.0.1 | 127.0.0.1:* | localhost | localhost:* | "[::1]" | "[::1]":*) return 0 ;;
    *) return 1 ;;
  esac
}

# A token may be sent to https URLs, and to http URLs on loopback only.
util_url_allows_token() {
  local rest
  case $1 in
    https://?*) return 0 ;;
    http://?*)
      rest=${1#http://}
      util_is_loopback "${rest%%/*}"
      ;;
    *) return 1 ;;
  esac
}

# Days since 1970-01-01 for a proleptic Gregorian date (pure arithmetic).
util_epoch_days() {
  local y=$1 m=$((10#$2)) d=$((10#$3)) era yoe doy doe
  if ((m <= 2)); then
    y=$((y - 1))
  fi
  era=$(((y >= 0 ? y : y - 399) / 400))
  yoe=$((y - era * 400))
  doy=$(((153 * (m > 2 ? m - 3 : m + 9) + 2) / 5 + d - 1))
  doe=$((yoe * 365 + yoe / 4 - yoe / 100 + doy))
  printf '%s\n' $((era * 146097 + doe - 719468))
}

# util_days_until <YYYY-MM-DD...> -> days from today (UTC); 1 if unparseable.
util_days_until() {
  local target today
  if [[ ! $1 =~ ^([0-9]{4})-([0-9]{2})-([0-9]{2}) ]]; then
    return 1
  fi
  target=$(util_epoch_days "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}")
  today=$(date -u +%Y-%m-%d)
  [[ ${today} =~ ^([0-9]{4})-([0-9]{2})-([0-9]{2}) ]]
  today=$(util_epoch_days "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}")
  printf '%s\n' $((target - today))
}

# util_version_ge <version> <minimum>: dotted numeric comparison.
util_version_ge() {
  local IFS=. i
  local -a got need
  read -r -a got <<<"$1"
  read -r -a need <<<"$2"
  for ((i = 0; i < ${#need[@]}; i++)); do
    if ((10#${got[i]:-0} > 10#${need[i]})); then
      return 0
    fi
    if ((10#${got[i]:-0} < 10#${need[i]})); then
      return 1
    fi
  done
  return 0
}
