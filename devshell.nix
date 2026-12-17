{
  pkgs,
  inputs,
  perSystem,
  flake,
  system,
  ...
}:

(import inputs.devshell { nixpkgs = pkgs; }).mkShell {
  packages =
    with pkgs;
    [
      gcc
      mojo-bin
      binutils
      coreutils
      gnumake
      time
      git
      (python3.withPackages (packages: [ packages.pytest ]))
      nushell
      nixf-diagnose
      deadnix
      nixfmt
      flake.formatter.${system}
    ]
    ++ perSystem.self.lama-verifier.nativeBuildInputs
    ++ [ perSystem.self.argmojo ];

  commands = [
    {
      name = "test-all";
      help = "run lab3 suites: test-all [core|functional|negative|regression|performance|stress]";
      command = ''exec ${perSystem.self.test}/bin/test-all "$@"'';
    }
    {
      name = "test-vm";
      help = "run verifier/interpreter tests with Nushell tables: test-vm [core|verifier|negative|testNNN]";
      command = ''exec ${perSystem.self.vm-test}/bin/test-vm "$@"'';
    }
    {
      name = "list-tests";
      help = "collect lab3 correctness tests with pytest";
      command = ''exec ${perSystem.self.test}/bin/list-tests "$@"'';
    }
    {
      name = "list-vm-tests";
      help = "show verifier and interpreter tests in a Nushell table";
      command = ''exec ${perSystem.self.vm-test}/bin/list-vm-tests "$@"'';
    }
    {
      name = "bench";
      help = "measure analyzer CPU and memory: bench [performance|stress|stress-full]";
      command = ''exec ${perSystem.self.test}/bin/bench "$@"'';
    }
    {
      name = "bench-vm";
      help = "compare interpreters and measure verification/execution separately";
      command = ''exec ${perSystem.self.vm-test}/bin/bench-vm "$@"'';
    }
    {
      name = "analyze";
      help = "inspect frequencies: analyze [Sort|test001|file.bc] [--resources]";
      command = ''exec ${perSystem.self.test}/bin/analyze "$@"'';
    }
    {
      name = "lama-freq";
      help = "run the analyzer directly; use --help for options";
      command = ''exec ${perSystem.self.lama-freq}/bin/lama-freq "$@"'';
    }
    {
      name = "lama-verifier";
      help = "verify one bytecode unit without executing it";
      command = ''exec ${perSystem.self.lama-verifier}/bin/lama-verifier "$@"'';
    }
    {
      name = "verify-program";
      help = "verify and annotate a bytecode unit and all reachable imports";
      command = ''exec ${perSystem.self.vm-test}/bin/verify-program "$@"'';
    }
    {
      name = "lama-custom-vm";
      help = "run the checked iterative interpreter from lab2";
      command = ''exec ${perSystem.self.vm-test}/bin/lama-custom-vm "$@"'';
    }
    {
      name = "lama-custom-vm-unc";
      help = "run bytecode annotated by verify-program on the patched unchecked interpreter";
      command = ''exec ${perSystem.self.vm-test}/bin/lama-custom-vm-unc "$@"'';
    }
  ];

  env = [
    {
      name = "LAMA_DIR";
      value = "${pkgs.lama}/share/Lama";
    }
    {
      name = "LAMA_SRC";
      value = "${pkgs.lama.src}";
    }
    {
      name = "TMPDIR";
      eval = ''"$([ -w /tmp ] && echo /tmp || echo /build)"'';
    }
  ];
}
