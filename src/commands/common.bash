# Helpers shared by several commands

# Fail when the account is declared in the Nix layer.
cmd__require_user_account() {
  if ! auth__is_user_account "$1"; then
    die "${EX_CONFIG}" "account '$1' is defined in your Nix configuration" \
      "change it in programs.gitx and switch your Home Manager configuration"
  fi
}
