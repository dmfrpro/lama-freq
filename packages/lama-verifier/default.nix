{
  pkgs,
  ...
}:

let
  inherit (pkgs) lib;
in

pkgs.stdenv.mkDerivation {
  pname = "lama-verifier";
  version = "0.1.0";
  src = lib.cleanSource ./.;

  strictDeps = true;

  nativeBuildInputs = [ pkgs.lama ];

  makeFlags = [ "LAMA_PREFIX=${pkgs.lama}" ];

  doCheck = true;
  checkTarget = "check";

  installPhase = ''
    runHook preInstall
    install -Dm755 build/lama-verifier "$out/bin/lama-verifier"
    install -Dm644 ${pkgs.lama}/share/licenses/lama/LICENSE "$out/share/licenses/lama-verifier/lama.LICENSE"
    runHook postInstall
  '';

  meta = {
    description = "Control-flow and operand-stack verifier for Lama bytecode";
    mainProgram = "lama-verifier";
    platforms = [ "x86_64-linux" ];
  };
}
