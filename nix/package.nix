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
}:

let
  versionLine = lib.findFirst (
    line: lib.hasPrefix "GITX_VERSION=" line
  ) (throw "GITX_VERSION not found in gitx") (lib.splitString "\n" (builtins.readFile ../gitx));
  version = lib.removeSuffix "\"" (lib.removePrefix "GITX_VERSION=\"" versionLine);

  runtimeDeps = [
    coreutils
    gawk
    gnugrep
    gnused
    git
    jq
    curl
    openssh
  ]
  ++ lib.optional stdenvNoCC.hostPlatform.isLinux libsecret
  ++ lib.optional withGh gh
  ++ lib.optional withGlab glab;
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
      --bash <(bash gitx completion bash) \
      --zsh <(bash gitx completion zsh)
    install -Dm644 LICENSE $out/share/licenses/gitx/LICENSE
    runHook postInstall
  '';

  # After patchShebangs (fixupPhase), so the wrapped script keeps the fixed
  # shebang. --prefix keeps gitx's own tool versions first; the user's gh/glab
  # are still found on their PATH.
  postFixup = ''
    wrapProgram $out/bin/gitx --prefix PATH : ${lib.makeBinPath runtimeDeps}
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    $out/bin/gitx version | grep -F "gitx ${version}"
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
