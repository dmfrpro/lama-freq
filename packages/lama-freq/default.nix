{
  pkgs,
  perSystem,
  ...
}:

let
  inherit (pkgs) lib;
  argmojo = perSystem.self.argmojo;
in

pkgs.stdenv.mkDerivation {
  pname = "lama-freq";
  version = "0.1.0";
  src = lib.cleanSource ./.;

  strictDeps = true;

  nativeBuildInputs = [
    pkgs.mojo-bin
    argmojo
    pkgs.lama
  ];

  buildPhase = ''
    runHook preBuild
    export HOME="$TMPDIR"
    mkdir -p build
    mojo build -I src -I ${argmojo}/src src/main.mojo \
      -Xlinker ${pkgs.lama}/lib/liblamadisasm.a -o build/lama-freq
    mojo build -I src -I ${argmojo}/src src/memory_probe.mojo \
      -Xlinker ${pkgs.lama}/lib/liblamadisasm.a -o build/memory-probe
    runHook postBuild
  '';

  doCheck = true;
  checkPhase = ''
    runHook preCheck
    $CC -std=c99 -Wall -Wextra -Werror -I${pkgs.lama}/include/lama \
      test_disasm.c ${pkgs.lama}/lib/liblamadisasm.a -o build/test-disasm
    ./build/test-disasm
    ./build/memory-probe > /dev/null
    ./build/lama-freq --help > /dev/null
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 build/lama-freq "$out/bin/lama-freq"
    install -Dm644 ${argmojo}/share/licenses/argmojo/LICENSE "$out/share/licenses/lama-freq/argmojo.LICENSE"
    install -Dm644 ${pkgs.lama}/share/licenses/lama/LICENSE "$out/share/licenses/lama-freq/lama.LICENSE"
    runHook postInstall
  '';

  meta = {
    description = "Mojo reachable instruction frequency analyzer using Lama's C disassembler";
    mainProgram = "lama-freq";
    platforms = [ "x86_64-linux" ];
  };
}
