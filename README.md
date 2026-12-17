# Lama bytecode tools

Reachable instruction/pair frequency analysis and standalone control-flow verification.

## Example usage with Nix devShell

```sh
nix develop
analyze Sort --limit 8
lama-freq --help
lama-verifier --stats fib.bc
lama-verifier --output annotated.bc fib.bc

lama-verifier --output fib.verified.bc fib.bc  # verify one bytecode unit
verify-program --output-dir fib.verified -I "$LAMA_DIR/stdlib/x64" fib.bc
lama-custom-vm-unc -I fib.verified -I "$LAMA_DIR/stdlib/x64" fib.verified/fib.bc
lama-custom-vm fib.bc                              # checked iterative interpreter
```

## Build

```sh
nix build .#lama-freq
nix build .#lama-verifier
nix build .#vm-test
```

## Tests

```sh
test-all core
test-all stress
test-vm core
test-vm negative
test-vm test001
```

## Benchmarks

```sh
bench performance
bench stress
bench stress-full             # all 2-GiB inputs
bench stress-full dense_2gib  # one input
bench-vm fib                  # median phase timings from three runs
bench-vm --repeat 5 fib       # compare against more samples
```
