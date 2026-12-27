_final: prev: {
  lama = prev.lama.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [
      ./patches/0001-single-instruction-disassembler.patch

      # Conflicts with https://github.com/PLTools/Lama/pull/46
      ./patches/0002-gc-munmap-byte-sizes.patch
    ];

    postBuild = (old.postBuild or "") + ''
      for source in disasm opcodes bytecode memory; do
        $CC -std=c99 -O2 -fPIC -Ivirtual_machine \
          -c "virtual_machine/$source.c" -o "$source.disasm.o"
      done
      $AR rcs liblamadisasm.a \
        disasm.disasm.o opcodes.disasm.o bytecode.disasm.o memory.disasm.o
    '';

    postInstall = (old.postInstall or "") + ''
      install -Dm644 liblamadisasm.a "$out/lib/liblamadisasm.a"
      for header in bytecode.h reader.h disasm.h opcodes.h memory.h; do
        install -Dm644 "virtual_machine/$header" "$out/include/lama/$header"
      done
      install -Dm644 LICENSE "$out/share/licenses/lama/LICENSE"
    '';
  });
}
