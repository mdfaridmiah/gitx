# End-to-end test of programs.gitx: a fresh HOME, a Home Manager configuration
# with the module, then real `git clone` / `git push` / `git commit` against a
# local smart-HTTP server, with no interactive step. Tokens come from tokenFiles.
#
#   check  runs in the build sandbox (nix flake check). Home Manager's own
#          activate needs the Nix daemon, so the generated home files are
#          linked the way Home Manager links them and the module's activation
#          step runs as generated.
#   app    runs Home Manager's real activate in a throwaway HOME, outside the
#          sandbox: nix run .#e2e-home-manager (make test-hm). Its profiles
#          and GC roots stay inside that HOME.
{
  pkgs,
  self,
  home-manager,
}:
let
  # Known at evaluation time: the host's webUrl and HOME are part of the config.
  port = "47391";
  home = "/tmp/gitx-hm-e2e";
  url = "http://127.0.0.1:${port}";

  hm = home-manager.lib.homeManagerConfiguration {
    inherit pkgs;
    modules = [
      self.homeManagerModules.default
      {
        home.username = "gitx-test";
        home.homeDirectory = home;
        home.stateVersion = "25.11";
        # The test puts home.path on PATH itself; no nix-env profile install.
        submoduleSupport.enable = true;
        submoduleSupport.externalPackageInstall = true;

        programs.git.enable = true;
        programs.gitx = {
          enable = true;
          manageGit = true;
          mutable = false;
          hosts.lab = {
            provider = "gitlab";
            webUrl = url;
          };
          accounts = {
            alice = {
              host = "lab";
              login = "alice";
              tokenFile = "${home}/secrets/alice";
              default = true;
            };
            bob = {
              host = "lab";
              login = "bob";
              tokenFile = "${home}/secrets/bob";
            };
          };
          identities.work = {
            name = "Bob Work";
            email = "bob@acme.example";
          };
          rules = [
            {
              path = "~/bob";
              account = "bob";
              identity = "work";
            }
          ];
        };
      }
    ];
  };

  # A fresh HOME with token files, and the provider side: two tokens and one
  # repository both users may push to.
  prepare = ''
    set -euo pipefail
    export HOME=${home} USER=gitx-test
    rm -rf "$HOME"
    mkdir -p "$HOME/secrets"
    printf 'glpat-alice-token-0123456789\n' >"$HOME/secrets/alice"
    printf 'glpat-bob-token-0123456789ab\n' >"$HOME/secrets/bob"
    chmod 600 "$HOME"/secrets/*
    srv=$(mktemp -d)
    mkdir -p "$srv/git"
    git init -q --bare -b main "$srv/git/proj.git"
    cat >"$srv/state.json" <<EOF
    {"tokens": {"glpat-alice-token-0123456789": {"login": "alice", "id": 1},
                "glpat-bob-token-0123456789ab": {"login": "bob", "id": 2}},
     "repos": {"proj": ["alice", "bob"]}, "git_root": "$srv/git"}
    EOF
    FAKE_SERVER_PORT=${port} python3 ${../../test/support/fake_server.py} \
      "$srv/state.json" "$srv/port" "$srv/log" &
    server=$!
    trap 'kill $server 2>/dev/null || true; rm -rf "$srv" "$HOME"' EXIT
    for _ in $(seq 300); do
      if [ -f "$srv/port" ]; then break; fi
      sleep 0.1
    done
    if [ ! -f "$srv/port" ]; then
      echo "the fake server did not start" >&2
      exit 1
    fi
    cd "$HOME"
  '';

  # After activation: git works with no interactive step.
  verify = ''
    export PATH=${hm.config.home.path}/bin:$PATH
    export GIT_TERMINAL_PROMPT=0 GIT_CONFIG_NOSYSTEM=1

    gitx --no-color doctor
    # gitx by a full path that is not a store path (or by name)
    helpers=$(git config --get-all credential.${url}.helper | tr '\n' '|')
    case $helpers in
      *'/nix/store/'*) echo "store path in the helper: $helpers" >&2; exit 1 ;;
      '|!'*'gitx credential|') ;;
      *) echo "unexpected helpers: $helpers" >&2; exit 1 ;;
    esac

    # the host's default account clones and pushes
    git clone -q ${url}/git/proj.git "$HOME/a"
    git -C "$HOME/a" -c user.name=A -c user.email=a@example.com commit -q --allow-empty -m one
    git -C "$HOME/a" push -q origin HEAD:main
    grep -q 'POST /git/proj alice' "$srv/log"

    # under ~/bob the directory rule picks bob, and its identity signs commits
    mkdir -p "$HOME/bob"
    git -C "$HOME/bob" clone -q ${url}/git/proj.git proj
    git -C "$HOME/bob/proj" commit -q --allow-empty -m two
    test "$(git -C "$HOME/bob/proj" log -1 --format='%an <%ae>')" = "Bob Work <bob@acme.example>"
    git -C "$HOME/bob/proj" push -q origin HEAD:main
    grep -q 'POST /git/proj bob' "$srv/log"

    # mutable = false: runtime changes are refused, the Nix configuration rules
    if gitx account add gitlab extra --no-login 2>/dev/null; then
      echo "expected a read-only gitx configuration" >&2
      exit 1
    fi
    echo "programs.gitx end to end: ok"
  '';

  inputs = with pkgs; [
    coreutils
    git
    gnugrep
    python3
  ];
in
{
  check = pkgs.runCommand "gitx-home-manager-e2e" { nativeBuildInputs = inputs; } ''
    ${prepare}
    # link the generated home files as Home Manager does (symlinks into the store)
    cp -a ${hm.config.home-files}/. "$HOME"/
    chmod -R u+w "$HOME"
    # the module's activation step, exactly as generated
    run() { "$@"; }
    warnEcho() { echo "$@" >&2; }
    ${hm.config.home.activation.gitx.data}
    ${verify}
    touch $out
  '';

  app = pkgs.writeShellApplication {
    name = "gitx-e2e-home-manager";
    runtimeInputs = inputs;
    text = ''
      if ! command -v nix-env >/dev/null; then
        echo "needs Nix on PATH (Home Manager's activation uses it)" >&2
        exit 1
      fi
      ${prepare}
      # profiles and GC roots inside the throwaway HOME
      mkdir -p "$HOME/.local/state/nix/profiles"
      ${hm.activationPackage}/activate
      ${verify}
    '';
  };
}
