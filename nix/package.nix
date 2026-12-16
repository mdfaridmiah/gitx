{
  lib,
  stdenvNoCC,
  makeWrapper,
  installShellFiles,
  bash,
  coreutils,
  curl,
  gawk,
  git,
  gnugrep,
  gnused,
  jq,
  openssh,
  libsecret,
  gh,
  glab,
  # Provider CLIs are not bundled by default: you only need the ones for the
  # providers you use, and you probably manage them yourself already.
  withGh ? false,
  withGlab ? false,
  # Extra command names, e.g. [ "gx" ]: each runs gitx and has completion.
  aliases ? [ ],
}:

assert lib.assertMsg (lib.all (
  a: builtins.match "[A-Za-z0-9][A-Za-z0-9._-]*" a != null && a != "gitx"
) aliases) "gitx: aliases must be command names (letters, digits, . _ -), not \"gitx\"";

let
  versionLine = lib.findFirst (
    line: lib.hasPrefix "GITX_VERSION=" line
  ) (throw "GITX_VERSION not found in gitx") (lib.splitString "\n" (builtins.readFile ../gitx));
  version = lib.removeSuffix "\"" (lib.removePrefix "GITX_VERSION=\"" versionLine);
  nameFlags = lib.concatMapStringsSep " " (a: "--name ${lib.escapeShellArg a}") aliases;

  runtimeDeps = [
    coreutils
    gawk
    gnugrep
    gnused
    jq
    curl
  ]
  ++ lib.optional stdenvNoCC.hostPlatform.isLinux libsecret
  ++ lib.optional withGh gh
  ++ lib.optional withGlab glab;
  # git and ssh read the user's own ~/.gitconfig and ~/.ssh/config and run in
  # the user's terminal, so gitx must use the same ones: these are only a
  # fallback. (Nix's OpenSSH rejects Apple's UseKeychain, for one.)
  userDeps = [
    git
    openssh
  ];
in
stdenvNoCC.mkDerivation {
  pname = "gitx";
  inherit version;

  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ../gitx
      ../LICENSE
    ];
  };

  nativeBuildInputs = [
    makeWrapper
    installShellFiles
  ];
  # patchShebangs points #!/usr/bin/env bash at this bash.
  buildInputs = [ bash ];

  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall
    install -Dm755 gitx $out/bin/gitx
    installShellCompletion --cmd gitx \
      --bash <(bash gitx completion bash ${nameFlags}) \
      --zsh <(bash gitx completion zsh ${nameFlags})
    ${lib.concatMapStrings (a: ''
      ln -s gitx $out/bin/${a}
      # bash-completion loads completions by command name
      installShellCompletion --cmd ${a} --bash <(bash gitx completion bash ${nameFlags})
    '') aliases}
    install -Dm644 LICENSE $out/share/licenses/gitx/LICENSE
    runHook postInstall
  '';

  # After patchShebangs (fixupPhase), so the wrapped script keeps the fixed
  # shebang. --prefix keeps gitx's own tool versions first; the user's gh/glab
  # are still found on their PATH, and their git and ssh come before ours.
  postFixup = ''
    # A bash script's $0 is its own path, so the wrapper passes on the name
    # it was started as (gitx or an alias); gitx unsets it right away.
    wrapProgram $out/bin/gitx --prefix PATH : ${lib.makeBinPath runtimeDeps} \
      --suffix PATH : ${lib.makeBinPath userDeps} \
      --run 'export GITX_ARGV0="$0"'
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    $out/bin/gitx version | grep -F "gitx ${version}"
    ${lib.concatMapStrings (a: ''
      $out/bin/${a} help | grep -F "Usage: ${a} [flags]"
    '') aliases}
    runHook postInstallCheck
  '';

  meta = {
    description = "One CLI for multiple Git hosting accounts (GitHub, GitLab, Bitbucket)";
    homepage = "https://github.com/mdfaridmiah/gitx";
    license = lib.licenses.mit;
    mainProgram = "gitx";
    platforms = lib.platforms.unix;
  };
}
