# lama-freq

Counts reachable Lama bytecode instructions and adjacent instruction pairs.

## Run

```sh
docker run dmfrpro/lama-freq
analyze Sort --limit 8
lama-freq --help
lama-freq-mojo --help
```

## Build

```sh
nix build .#lama-freq
```

## Tests

```sh
test-all core    # fast correctness suite
test-all stress  # resource-conscious tests
test-all         # everything
```

## Benchmarks

```sh
bench performance
bench stress
bench stress-full             # all 2-GiB inputs
bench stress-full dense_2gib  # one input
```

Reports CPU time and peak memory. Inputs are cached in `tmp/bench`.
Use `--work DIR` to change the cache or `--regenerate` to recreate them

## Algorithm

1. Decode one instruction at a time through Lama's checked C disassembler, called directly
from either analyzer. The Mojo analyzer keeps flow and stack semantics in `isa.mojo`.
C owns operand decoding and upstream disassembly formatting. Mojo renders the frequency report
2. Traverse the reachable CFG from public entries (optionally offset zero),
joining function-owner and stack-depth contexts and validating instructions and targets
3. Intern instruction identities and count consecutive instructions and pairs
while streaming fallthrough paths, then subtract pairs invalidated by newly discovered
jump labels. Captures and fallback mode use raw instruction bytes
4. Spill signed counts to external merge sort when the memory budget is exceeded.
Report nonzero counts by descending frequency, then encoded key bytes. Both in-memory and
external results stream through the same C `FILE *` output path

## Memory limits

```text
C = code bytes; B = C//5; W = ceil(C/64)
CFG   = 16W + max(16B, 4W + 8(B+1))
Reach = 4C
Owned = page-rounded code/string mappings + max(CFG, Reach)
        + 3 page-rounded bitsets + 520 MiB counters/helpers
Process = Owned + 3 GiB runtime/FFI reserve
```

`B` bounds branches by their five-byte encoding

`W` is the number of 64-bit bitset words. In CFG, `16W`
is two 8-byte-word bitsets; `16B` is a 4-byte target
list with capacity at most `2B`, plus its old buffer during growth

`4W` is 4-byte rank checkpoints

and `8(B+1)` is a 4-byte depth and work offset per label, plus the function entry

`max` selects between non-overlapping target-scan and label-walk phases

CFG and reachability storage have disjoint lifetimes. `--stats`
validates actual usage, only the runtime reservation is empirical

## Benchmark results

```shell
stress-full
╭───┬────────────────┬───────────┬──────────┬───────────┬───────────┬───────────────────┬─────────────────────┬─────────┬──────────────────╮
│ # │   benchmark    │  status   │ input_mb │  cpu_ms   │ memory_mb │ owned_bound_bytes │ process_bound_bytes │ cfg_gib │ reachability_gib │
├───┼────────────────┼───────────┼──────────┼───────────┼───────────┼───────────────────┼─────────────────────┼─────────┼──────────────────┤
│ 0 │ cfg_limit_2gib │ completed │  4294.97 │ 206120.00 │   5142.43 │       14235475964 │         17456701436 │    6.90 │             8.00 │
│ 1 │ sparse_2gib    │ completed │  2147.48 │  90730.00 │   2994.54 │       12087992316 │         15309217788 │    6.90 │             8.00 │
│ 2 │ near_zero_2gib │ completed │  2147.48 │ 130930.00 │   2989.95 │       12087992316 │         15309217788 │    6.90 │             8.00 │
│ 3 │ dense_2gib     │ completed │  2147.48 │  96310.00 │   2988.18 │       12087992316 │         15309217788 │    6.90 │             8.00 │
│ 4 │ variables_2gib │ completed │  2147.48 │  74370.00 │   2988.10 │       12087992316 │         15309217788 │    6.90 │             8.00 │
│ 5 │ calls_2gib     │ completed │  2147.48 │  51630.00 │   2986.20 │       12087992316 │         15309217788 │    6.90 │             8.00 │
│ 6 │ closures_2gib  │ completed │  2147.48 │  55190.00 │   2986.06 │       12087992316 │         15309217788 │    6.90 │             8.00 │
│ 7 │ shuffled_2gib  │ completed │  2147.48 │  62220.00 │   3881.37 │       12087992316 │         15309217788 │    6.90 │             8.00 │
╰───┴────────────────┴───────────┴──────────┴───────────┴───────────┴───────────────────┴─────────────────────┴─────────┴──────────────────╯
```
