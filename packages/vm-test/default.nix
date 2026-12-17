{
  pkgs,
  perSystem,
  ...
}:

let
  python = pkgs.python3;
  lamaVm = perSystem.lamavm.lama-vm.overrideAttrs (oldAttrs: {
    makeFlags = map (
      flag: if pkgs.lib.hasPrefix "LAMA_DIR=" flag then "LAMA_DIR=${pkgs.lama}/share/Lama" else flag
    ) (oldAttrs.makeFlags or [ ]);
    patches = (oldAttrs.patches or [ ]) ++ [
      ./patches/0001-begin-stack-depth.patch
      ./patches/0002-gc-safe-closure-references.patch
    ];
  });
  lamaVmUnc = perSystem.lamavm.lama-vm-unc.overrideAttrs (oldAttrs: {
    makeFlags = map (
      flag: if pkgs.lib.hasPrefix "LAMA_DIR=" flag then "LAMA_DIR=${pkgs.lama}/share/Lama" else flag
    ) (oldAttrs.makeFlags or [ ]);
    patches = (oldAttrs.patches or [ ]) ++ [
      ./patches/0001-begin-stack-depth.patch
      ./patches/0002-gc-safe-closure-references.patch
      ./patches/0003-unchecked-stack-capacity.patch
    ];
  });
  scriptRoot = ./.;
  projectRoot = pkgs.linkFarm "lama-lab4-project" [
    {
      name = "scripts";
      path = ../../scripts;
    }
    {
      name = "bench";
      path = ../../bench;
    }
  ];
  runtimeInputs = with pkgs; [
    coreutils
    nushell
    python
    pkgs.lama
    perSystem.self.lama-verifier
    lamaVm
    lamaVmUnc
  ];
  environment = ''
    export LAB4_ROOT=${projectRoot}
    export VM_TEST_ROOT=${scriptRoot}
    export LAMA_DIR=${pkgs.lama}/share/Lama
    export LAMA_SRC=${pkgs.lama.src}
    export LAMAC=${pkgs.lama}/bin/lamac
    export REF=${pkgs.lama}/bin/lamavm
    export VERIFIER=${perSystem.self.lama-verifier}/bin/lama-verifier
    export VERIFIER_GENERATOR=${scriptRoot}/verifier_cases.py
    export SYNTHETIC_GENERATOR=${scriptRoot}/synthetic_cases.py
    export ITER=${lamaVmUnc}/bin/lama-custom-vm-unc
    export CHECKED_ITER=${lamaVm}/bin/lama-custom-vm
    export LAB2_ITER=${perSystem.lamavm.lama-vm}/bin/lama-custom-vm
    export LAB2_UNC_ITER=${perSystem.lamavm.lama-vm-unc}/bin/lama-custom-vm-unc
    export NEGATIVE_GENERATOR=${scriptRoot}/make_bad_bc.py
    export NU=${pkgs.nushell}/bin/nu
    export PYTHONPATH=${scriptRoot}
    export TABLE_RENDERER=${projectRoot}/scripts/render_tables.nu
  '';
  testApp = pkgs.writeShellApplication {
    name = "test-vm";
    inherit runtimeInputs;
    text = ''
      ${environment}
      exec ${python}/bin/python3 ${projectRoot}/scripts/test.py "$@"
    '';
  };
  benchApp = pkgs.writeShellApplication {
    name = "bench-vm";
    inherit runtimeInputs;
    text = ''
      ${environment}
      export WORK=''${WORK:-$PWD/build/vm-bench}
      exec ${python}/bin/python3 ${projectRoot}/scripts/bench.py "$@"
    '';
  };
  verifyProgramApp = pkgs.writeShellApplication {
    name = "verify-program";
    inherit runtimeInputs;
    text = ''
      ${environment}
      exec ${python}/bin/python3 ${projectRoot}/scripts/verified_program.py \
        --verifier ${perSystem.self.lama-verifier}/bin/lama-verifier "$@"
    '';
  };
  listTestsApp = pkgs.writeShellApplication {
    name = "list-vm-tests";
    inherit runtimeInputs;
    text = ''
      if [[ $# -ne 0 ]]; then
        echo "usage: list-vm-tests" >&2
        exit 2
      fi

      ${environment}
      ${python}/bin/python3 ${scriptRoot}/list_tests.py \
        | ${pkgs.nushell}/bin/nu --stdin -c "\$in | from json | table --width 120"
    '';
  };
in

pkgs.buildEnv {
  name = "lama-vm-test-tools";
  paths = [
    testApp
    benchApp
    verifyProgramApp
    listTestsApp
    lamaVm
    lamaVmUnc
  ];
  meta = {
    description = "Run verifier/interpreter correctness suites and benchmarks";
    mainProgram = "test-vm";
    platforms = [ "x86_64-linux" ];
  };
}
