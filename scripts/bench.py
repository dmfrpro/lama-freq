#!/usr/bin/env python3

import argparse
import os
from pathlib import Path
import shutil
import sys

from verified_program import verify_program
from vm_report import (
    ROOT,
    Result,
    diagnostic,
    display_result,
    executable,
    normalize,
    render_report,
    run_measurement,
    verified_pipeline_result,
)

VM_ORDER = ("custom-vm", "lab2-vm", "lab2-unc-vm", "lamavm", "ocaml-s", "ocaml-i")
CORRECTNESS_VMS = ("custom-vm", "lab2-vm", "lab2-unc-vm", "lamavm", "ocaml-s")
OUTPUT_NAMES = {
    "custom-vm": "custom",
    "lab2-vm": "lab2",
    "lab2-unc-vm": "lab2-unc",
    "lamavm": "lamavm",
    "ocaml-s": "ocaml",
    "ocaml-i": "ocaml-i",
}


class Benchmark:
    def __init__(self, work: Path, timeout: int):
        self.work = work
        self.timeout = timeout
        self.lama_dir = os.environ.get("LAMA_DIR")
        if not self.lama_dir:
            raise SystemExit("LAMA_DIR is not set; run 'nix develop' first")
        self.lama_dir = Path(self.lama_dir)
        self.lamac = executable(os.environ.get("LAMAC") or "lamac", "lamac")
        self.custom = executable(
            os.environ.get("ITER") or os.environ.get("LAB2_UNC_ITER"),
            "unchecked lab2 VM",
        )
        self.verifier = executable(os.environ.get("VERIFIER") or "lama-verifier", "lama-verifier")
        self.lab2 = executable(os.environ.get("LAB2_ITER"), "checked lab2 VM")
        self.lab2_unc = executable(os.environ.get("LAB2_UNC_ITER"), "unchecked lab2 VM")
        self.reference = executable(os.environ.get("REF") or "lamavm", "lamavm")

    def compile(self, source: Path, name: str) -> None:
        shutil.copyfile(source, self.work / f"{name}.lama")
        result = run_measurement(
            [
                self.lamac,
                "-I",
                str(self.lama_dir / "runtime"),
                "-I",
                str(self.lama_dir / "stdlib/x64"),
                "-b",
                f"{name}.lama",
            ],
            self.work / f"{name}.compile.log",
            timeout=self.timeout,
            cwd=self.work,
        )
        if result.returncode:
            message = diagnostic(result.stderr) or display_result(result)
            raise SystemExit(f"cannot compile {name}:\n{message}")

    def verify(self, name: str) -> Result:
        verified_dir = self.work / f"{name}.verified-program"
        shutil.rmtree(verified_dir, ignore_errors=True)
        result, _ = verify_program(
            self.verifier,
            self.work / f"{name}.bc",
            verified_dir,
            [self.lama_dir / "stdlib/x64"],
            self.work / f"{name}.verification.out",
            self.timeout,
        )
        return result

    def commands(self, source: Path, name: str) -> dict[str, list[str]]:
        include = ["-I", str(self.lama_dir / "stdlib/x64")]
        bytecode = str(self.work / f"{name}.bc")
        verified_dir = self.work / f"{name}.verified-program"
        verified_include = ["-I", str(verified_dir), *include]
        verified_bytecode = str(verified_dir / f"{name}.bc")
        return {
            "custom-vm": [self.custom, *verified_include, verified_bytecode],
            "lab2-vm": [self.lab2, *include, bytecode],
            "lab2-unc-vm": [self.lab2_unc, *include, bytecode],
            "lamavm": [self.reference, *include, bytecode],
            "ocaml-s": [
                self.lamac,
                "-I",
                str(self.lama_dir / "runtime"),
                *include,
                "-s",
                str(source),
            ],
            "ocaml-i": [
                self.lamac,
                "-I",
                str(self.lama_dir / "runtime"),
                *include,
                "-i",
                str(source),
            ],
        }

    def run(self, source: Path, repeat: int) -> tuple[list[dict], list[dict], str]:
        name = source.stem
        self.compile(source, name)
        commands = self.commands(source, name)
        samples = {vm: [] for vm in VM_ORDER}
        matches = {vm: True for vm in VM_ORDER}
        for repetition in range(repeat):
            verification = self.verify(name)
            repetition_results = {}
            for vm, command in commands.items():
                output_name = OUTPUT_NAMES[vm]
                output_path = self.work / f"{name}.{output_name}.r{repetition}.out"
                if vm == "custom-vm":
                    execution = None
                    if not verification.returncode:
                        execution = run_measurement(
                            command,
                            output_path,
                            timeout=self.timeout,
                        )
                    result = verified_pipeline_result(verification, execution)
                else:
                    result = run_measurement(
                        command,
                        output_path,
                        timeout=self.timeout,
                    )
                samples[vm].append(result)
                repetition_results[vm] = result
            expected = normalize(repetition_results["custom-vm"].stdout)
            for vm, result in repetition_results.items():
                matches[vm] = matches[vm] and normalize(result.stdout) == expected

        results = {
            vm: sorted(vm_samples, key=lambda result: result.time_ns)[repeat // 2] for vm, vm_samples in samples.items()
        }
        passed = all(matches[vm] and all(result.returncode == 0 for result in samples[vm]) for vm in CORRECTNESS_VMS)
        status = "PASS" if passed else "FAIL"
        baseline = results["custom-vm"].time_ns
        unchecked_baseline = results["lab2-unc-vm"].time_ns
        rows = []
        performance = []
        for vm in VM_ORDER:
            result = results[vm]
            vm_passed = matches[vm] and all(sample.returncode == 0 for sample in samples[vm])
            if vm != "custom-vm":
                result.stats.update(verification_ns=0, execution_ns=0)
            rows.append(
                {
                    "benchmark": name,
                    "vm": vm,
                    "status": "PASS" if vm_passed else "FAIL",
                    "time_ns": result.time_ns,
                    "vs_custom": f"{result.time_ns / baseline:.2f}x" if baseline else None,
                    "delta_vs_unchecked_ns": result.time_ns - unchecked_baseline,
                    "vs_unchecked": (f"{result.time_ns / unchecked_baseline:.2f}x" if unchecked_baseline else None),
                    "output": display_result(result),
                }
            )
            performance.append(
                {
                    "benchmark": name,
                    "vm": vm,
                    **result.stats,
                }
            )
        return rows, performance, status


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("benchmark", nargs="?")
    parser.add_argument("--list", "-l", action="store_true")
    parser.add_argument("--repeat", type=int, default=3)
    args = parser.parse_args()
    if args.repeat < 1:
        parser.error("--repeat must be positive")

    sources = sorted((ROOT / "bench").glob("*.lama"))
    names = {source.stem: source for source in sources}
    if args.list:
        print("\n".join(names))
        return 0
    if args.benchmark and args.benchmark not in names:
        parser.error(f"unknown benchmark: {args.benchmark}")

    work = Path(os.environ.get("WORK", ROOT / "build" / "bench"))
    work.mkdir(parents=True, exist_ok=True)
    timeout = int(os.environ.get("BENCH_TIMEOUT", "90"))
    benchmark = Benchmark(work, timeout)
    selected = [names[args.benchmark]] if args.benchmark else sources
    results = []
    performance = []
    statuses = []
    for source in selected:
        rows, counters, status = benchmark.run(source, args.repeat)
        results.extend(rows)
        performance.extend(counters)
        statuses.append(status)

    sections = [
        {
            "title": f"Benchmarks (median of {args.repeat} runs)",
            "results": results,
            "performance": performance,
        }
    ]
    summary = {
        "passed": statuses.count("PASS"),
        "failed": statuses.count("FAIL"),
        "ocaml-i failed": sum(row["vm"] == "ocaml-i" and row["status"] == "FAIL" for row in results),
    }
    render_report(sections, summary)
    return int("FAIL" in statuses)


if __name__ == "__main__":
    sys.exit(main())
