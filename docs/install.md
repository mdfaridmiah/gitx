# Installing gitx

gitx is a single bash script. Every channel installs the same file.

## Requirements

| Needed | For |
|---|---|
| bash 3.2 or newer | everything (the stock macOS bash is fine) |
| git 2.30 or newer, jq, curl | everything |
| `gh` 2.40 or newer | GitHub accounts: gitx reads their tokens from gh's logins |
| `glab` | GitLab: `gitx auth login/status/import`, `gitx glab`, `ssh keygen --upload` |
| `twg` (Atlassian's Teamwork Graph CLI) | Bitbucket: `gitx bb` only |
| `ssh`, `ssh-keygen` | the `gitx ssh` commands |
| `secret-tool` (libsecret) | the OS keyring on Linux (macOS uses the Keychain) |

`git push` through gitx needs none of the provider CLIs when tokens come from a
`tokenFile` or the keyring. `gitx doctor` checks all of the above.

## With Nix

```sh
nix run github:mdfaridmiah/gitx -- version      # try it without installing
nix profile install github:mdfaridmiah/gitx     # install
```

The package wraps gitx with its hard dependencies (jq, curl, coreutils, and
libsecret on Linux), so they need not be on your `PATH`. git and OpenSSH come
too, but your own git and ssh win when they are on your `PATH`, since they read
your `~/.gitconfig` and `~/.ssh/config` (Apple's ssh, with `UseKeychain`). gh and
glab are not bundled, because you only need the ones for your providers and
probably manage them already. To bundle them:

```nix
inputs.gitx.packages.${system}.default.override { withGh = true; withGlab = true; }
```

### Home Manager

```nix
# flake.nix of your dotfiles
inputs.gitx = {
  url = "github:mdfaridmiah/gitx";
  inputs.nixpkgs.follows = "nixpkgs";
};

# your Home Manager configuration
imports = [ inputs.gitx.homeManagerModules.default ];
programs.git.enable = true;
programs.gitx = {
  enable = true;      # installs gitx
  manageGit = true;   # git asks gitx for credentials
  # accounts, hosts, identities, rules: see configuration.md
};
```

`home-manager switch` then installs gitx, writes
`~/.config/gitx/declarative.config` (validated at build time), and wires git.
See [configuration.md](configuration.md#home-manager) for every option.

## Without Nix

```sh
curl -fsSLo ~/.local/bin/gitx https://raw.githubusercontent.com/mdfaridmiah/gitx/main/gitx
chmod +x ~/.local/bin/gitx
gitx version
```

Any directory on your `PATH` works. Install git, jq and curl with your package
manager. A checksum-verified installer and a Homebrew tap are planned for
v1.0.0.

> The Homebrew cask `gitx` (the GitX macOS GUI) installs a different program
> with the same name. If `gitx version` does not print this project's URL, run
> `which -a gitx`; `gitx doctor` reports it too.

## A shorter name

Run gitx under another name too, e.g. `gx`. The alias runs gitx itself; help,
hints and messages then show `gx`, and git keeps using `gitx credential`.

```sh
gitx alias add gx                                   # link in ~/.local/bin, recorded in the config
```

Or write the names in `~/.config/gitx/config` and apply them, the same way
for adding and removing:

```ini
[gitx]
	alias = gx
```

```sh
gitx alias sync     # links new names, deletes the links of names you removed
```

```nix
programs.gitx.aliases = [ "gx" ];                   # Home Manager
inputs.gitx.packages.${system}.default.override { aliases = [ "gx" ]; }   # the package
```

gitx refuses a name another command already has (`gs` is Ghostscript) unless
you pass `--force`, never overwrites a file, and deletes only links it made
(recorded in `~/.local/state/gitx/aliases`). `gitx doctor` checks that every
alias still runs gitx.

## Shell integration and completion

```sh
gitx shell setup                 # adds one line to ~/.zshrc or ~/.bashrc, after a backup
```

It loads `gitx shell init`, which gives you `gitx gh use <account>`,
`gitx git use <account>` and so on (accounts per terminal, see the README) and completion, for gitx and every alias. zsh
completion needs `compinit` before that line. To write the line yourself:

```sh
eval "$(gitx shell init zsh)"    # in ~/.zshrc
eval "$(gitx shell init bash)"   # in ~/.bashrc (works with bash 3.2)
```

With Home Manager, `programs.gitx` loads it for you (`enableZshIntegration`,
`enableBashIntegration`), and gitx does not edit a startup file Nix manages.
For completion only: `eval "$(gitx completion zsh)"`. The Nix package installs
both completions, so Home Manager and NixOS shells have completion either way.

## First steps

```sh
gitx account add github personal          # runs gh auth login (or --login <user> to adopt one)
gitx account add gitlab company --with-token < token.txt
gitx git setup                            # git asks gitx for HTTPS credentials
gitx doctor                               # everything in order?
cd ~/src/some-repo && gitx account current
```

## Uninstalling

```sh
gitx git rollback                 # removes the include from your git config
gitx shell rollback               # removes the line from ~/.zshrc or ~/.bashrc
gitx auth logout <alias> --purge  # for each account: deletes the tokens gitx stores
nix profile remove gitx           # or delete the script
rm -rf ~/.config/gitx ~/.local/state/gitx ~/.local/share/gitx
```

With Home Manager, remove `programs.gitx` and switch; the include goes with it.
