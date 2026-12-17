#!/usr/bin/env python3

import argparse
import os
from pathlib import Path
import runpy
import shutil
import struct
import sys
import tempfile
from dataclasses import dataclass, field

from verified_program import verify_program
from vm_report import (
    Result,
    diagnostic,
    display_result,
    executable,
    normalize,
    render_report,
    run_measurement,
    show_output,
    verified_pipeline_result,
)

ROOT = Path(__file__).resolve().parent.parent
NEGATIVE_GENERATOR = Path(os.environ.get("NEGATIVE_GENERATOR", ROOT / "scripts" / "make_bad_bc.py"))
VERIFIER_GENERATOR = Path(os.environ.get("VERIFIER_GENERATOR", ROOT / "packages" / "vm-test" / "verifier_cases.py"))
SYNTHETIC_GENERATOR = Path(os.environ.get("SYNTHETIC_GENERATOR", ROOT / "packages" / "vm-test" / "synthetic_cases.py"))
EXPECTED_SKIPS = {
    "test054": "compile",
    "test110": "compile",
    "test111": "reference",
    "test803": "reference",
}
RUNTIME_ONLY_NEGATIVES = {
    "undefined_external_function",
    "undefined_external_global",
    "missing_import",
    "division_by_zero",
    "modulo_by_zero",
    "builtin_arity_mismatch",
}
STATIC_DIAGNOSTICS = {
    "bad_magic": "bad magic",
    "bad_version": "unsupported bytecode version",
    "code_without_eof": "does not end with EOF",
    "missing_eof_opcode": "does not end with EOF",
    "trailing_bytes_after_eof": "unexpected EOF inside code section",
    "unknown_opcode": "unknown opcode",
    "truncated_operand": "truncated instruction",
    "string_after_last_nul": "not NUL-terminated",
    "jump_into_operand": "not an instruction boundary",
    "forward_jump_into_operand": "instruction overlaps another instruction",
    "backward_jump_into_operand": "not an instruction boundary",
    "call_target_not_begin": "does not point to a function entry",
    "call_argument_count_mismatch": "argument count does not match",
    "closure_capture_count_mismatch": "does not match target capture count",
    "public_function_not_begin": "does not point to a function entry",
    "jump_to_current_begin": "points to a function entry",
    "cjump_to_current_begin": "points to a function entry",
    "jump_into_skipped_function_body": "outside function body",
    "eof_inside_function": "inside a function body",
    "forward_stack_mismatch": "stack depth mismatch",
    "backward_stack_mismatch": "stack depth mismatch",
    "multiple_branch_stack_mismatch": "stack depth mismatch",
}


@dataclass
class Outcome:
    status: str
    message: str
    results: dict[str, Result] = field(default_factory=dict)


class Runner:
    def __init__(self, work: Path):
        self.work = work
        self.lama_dir = os.environ.get("LAMA_DIR")
        self.lamac = executable(os.environ.get("LAMAC") or "lamac", "lamac")
        self.iter = executable(
            os.environ.get("ITER") or os.environ.get("LAB2_UNC_ITER"),
            "unchecked lab2 VM",
        )
        self.verifier = executable(os.environ.get("VERIFIER") or "lama-verifier", "lama-verifier")
        self.reference_vm = executable(os.environ.get("REF") or "lamavm", "lamavm")
        self.checked_vm = executable(
            os.environ.get("CHECKED_ITER") or os.environ.get("LAB2_ITER"), "checked iterative VM"
        )
        self.lab2_vm = executable(os.environ.get("LAB2_ITER"), "checked lab2 VM")
        self.results: dict[str, Result] = {}

    def outcome(self, status: str, message: str) -> Outcome:
        return Outcome(status, message, dict(self.results))

    @property
    def regression_dir(self) -> Path:
        if not self.lama_dir:
            raise SystemExit("LAMA_DIR is not set; run 'nix develop' first")
        return Path(self.lama_dir) / "regression"

    def compile(self, source: Path, name: str) -> Result:
        if not self.lama_dir:
            raise SystemExit("LAMA_DIR is not set; run 'nix develop' first")
        shutil.copyfile(source, self.work / f"{name}.lama")
        return run_measurement(
            [
                self.lamac,
                "-I",
                str(Path(self.lama_dir) / "runtime"),
                "-I",
                str(Path(self.lama_dir) / "stdlib/x64"),
                "-b",
                f"{name}.lama",
            ],
            self.work / f"{name}.compile.log",
            timeout=120,
            cwd=self.work,
        )

    def reference(self, source: Path, name: str, input_path: Path) -> Result:
        if not self.lama_dir:
            raise SystemExit("LAMA_DIR is not set; run 'nix develop' first")
        return run_measurement(
            [
                self.lamac,
                "-I",
                str(Path(self.lama_dir) / "runtime"),
                "-I",
                str(Path(self.lama_dir) / "stdlib/x64"),
                "-s",
                str(source),
            ],
            self.work / f"{name}.reference.out",
            timeout=120,
            input_path=input_path,
        )

    def bytecode(
        self,
        interpreter: str,
        name: str,
        output_name: str,
        input_path: Path,
        image: Path | None = None,
        search_path: Path | None = None,
    ) -> Result:
        if not self.lama_dir:
            raise SystemExit("LAMA_DIR is not set; run 'nix develop' first")
        command = [
            interpreter,
            "-I",
            str(search_path or self.work),
            "-I",
            str(Path(self.lama_dir) / "stdlib/x64"),
            str(image or self.work / f"{name}.bc"),
        ]
        return run_measurement(
            command,
            self.work / f"{name}.{output_name}.out",
            timeout=60,
            input_path=input_path,
        )

    def verified_image(self, name: str) -> Path:
        return self.work / f"{name}.verified.bc"

    def verify(self, name: str) -> Result:
        annotated = self.verified_image(name)
        annotated.unlink(missing_ok=True)
        return run_measurement(
            [self.verifier, "--output", str(annotated), str(self.work / f"{name}.bc")],
            self.work / f"{name}.verification.out",
            timeout=60,
        )

    def custom(self, name: str, input_path: Path, source: Path | None = None) -> Result:
        source = source or self.work / f"{name}.bc"
        verified_dir = self.work / f"{name}.verified-program"
        shutil.rmtree(verified_dir, ignore_errors=True)
        verification, verified_image = verify_program(
            self.verifier,
            source,
            verified_dir,
            [Path(self.lama_dir) / "stdlib/x64"],
            self.work / f"{name}.verification.out",
            timeout=60,
        )
        if verification.returncode:
            return verified_pipeline_result(verification)
        execution = self.bytecode(
            self.iter,
            name,
            "custom",
            input_path,
            image=verified_image,
            search_path=verified_dir,
        )
        return verified_pipeline_result(verification, execution)

    def verification_case(self, name: str, case: object) -> Outcome:
        self.results = {}
        valid, data, metadata, expected_diagnostic, expected_execution = case
        bytecode = self.work / f"{name}.bc"
        annotated = self.work / f"{name}.annotated.bc"
        bytecode.write_bytes(data)
        annotated.unlink(missing_ok=True)

        result = run_measurement(
            [self.verifier, "--output", str(annotated), str(bytecode)],
            self.work / f"{name}.out",
            timeout=60,
        )
        self.results["verifier"] = result

        if result.timed_out or result.returncode < 0 or result.returncode >= 128:
            return self.outcome("fail", f"{name}: verifier crashed or timed out")

        if valid and result.returncode:
            return self.outcome("fail", f"{name}: verifier rejected valid input: {diagnostic(result.stderr)}")

        if not valid:
            if result.returncode == 0:
                return self.outcome("fail", f"{name}: verifier accepted malformed input")
            if annotated.exists():
                return self.outcome("fail", f"{name}: malformed input produced annotated output")
            if bytecode.read_bytes() != data:
                return self.outcome("fail", f"{name}: malformed input was partially patched")
            if not result.stderr.strip():
                return self.outcome("fail", f"{name}: verifier produced no diagnostic")
            if expected_diagnostic and expected_diagnostic.encode() not in result.stderr:
                return self.outcome(
                    "fail",
                    f"{name}: missing diagnostic '{expected_diagnostic}': {diagnostic(result.stderr)}",
                )
            return self.outcome("pass", f"{name}: {show_output(result.stderr)}")

        if not annotated.exists():
            return self.outcome("fail", f"{name}: verifier did not produce annotated output")

        image = annotated.read_bytes()
        if len(image) != len(data) or bytecode.read_bytes() != data:
            return self.outcome("fail", f"{name}: annotated image has the wrong size or input changed")

        strings_size, _, imports_count, publics_count = struct.unpack_from("<iiii", data, 8)
        code_offset = 24 + strings_size + 4 * imports_count + 9 * publics_count
        for offset, locals_, peak in metadata:
            low, high = struct.unpack_from("<HH", image, code_offset + offset + 5)
            if (high, low) != (peak, locals_):
                return self.outcome(
                    "fail",
                    f"{name}: wrong BEGIN metadata at code offset {offset}: "
                    f"expected ({peak}, {locals_}), got ({high}, {low})",
                )

        if expected_execution is not None:
            expected_returncode, expected_stdout, execution_diagnostic = expected_execution
            execution = self.bytecode(
                self.iter,
                name,
                "verified",
                Path("/dev/null"),
                image=annotated,
            )
            self.results["custom-vm"] = verified_pipeline_result(result, execution)
            if execution.returncode != expected_returncode:
                return self.outcome(
                    "fail",
                    f"{name}: annotated execution exited {execution.returncode}, "
                    f"expected {expected_returncode}: {diagnostic(execution.stderr)}",
                )
            if expected_stdout is not None and normalize(execution.stdout) != normalize(expected_stdout.encode()):
                return self.outcome(
                    "fail",
                    f"{name}: annotated execution output mismatch: {show_output(execution.stdout)}",
                )
            if execution_diagnostic and execution_diagnostic.encode() not in execution.stderr:
                return self.outcome(
                    "fail",
                    f"{name}: missing execution diagnostic '{execution_diagnostic}': "
                    f"{diagnostic(execution.stderr)}",
                )

        return self.outcome("pass", f"{name}: verified")

    def synthetic(self, name: str, case: object) -> Outcome:
        self.results = {}
        data, dependencies, returncode, stdout, expected_diagnostic = case
        case_work = self.work / name
        case_work.mkdir(parents=True, exist_ok=True)
        bytecode = case_work / "main.bc"
        bytecode.write_bytes(data)

        for filename, contents in dependencies.items():
            (case_work / filename).write_bytes(contents)

        result = run_measurement(
            [self.checked_vm, "-I", str(case_work), str(bytecode)],
            self.work / f"{name}.checked.out",
            timeout=30,
        )
        self.results["checked-vm"] = result

        if result.returncode != returncode:
            return self.outcome(
                "fail",
                f"{name}: expected exit {returncode}, got {result.returncode}: {diagnostic(result.stderr)}",
            )
        if stdout is not None and result.stdout.decode(errors="replace").split() != stdout.split():
            return self.outcome("fail", f"{name}: wrong output: {show_output(result.stdout)}")
        if expected_diagnostic and expected_diagnostic.encode() not in result.stderr:
            return self.outcome("fail", f"{name}: missing diagnostic: {diagnostic(result.stderr)}")

        custom = self.custom(name, Path("/dev/null"), source=bytecode)
        self.results["custom-vm"] = custom
        if custom.returncode != returncode:
            return self.outcome(
                "fail",
                f"{name}: verified pipeline expected exit {returncode}, got {custom.returncode}: "
                f"{diagnostic(custom.stderr)}",
            )
        if stdout is not None and custom.stdout.decode(errors="replace").split() != stdout.split():
            return self.outcome("fail", f"{name}: wrong verified pipeline output: {show_output(custom.stdout)}")
        if expected_diagnostic and expected_diagnostic.encode() not in custom.stderr:
            return self.outcome(
                "fail",
                f"{name}: missing verified pipeline diagnostic: {diagnostic(custom.stderr)}",
            )

        return self.outcome("pass", f"{name}: {show_output(result.stdout + result.stderr)}")

    def upstream(self, name: str, input_path: Path) -> Result:
        return self.bytecode(self.reference_vm, name, "lamavm", input_path)

    def lab2(self, name: str, input_path: Path) -> Result:
        return self.bytecode(self.lab2_vm, name, "lab2", input_path)

    def regression(self, name: str, expect_skip: str | None = None) -> Outcome:
        self.results = {}
        expect_skip = expect_skip or EXPECTED_SKIPS.get(name)
        source = self.regression_dir / f"{name}.lama"
        input_path = self.regression_dir / f"{name}.input"
        if not input_path.exists():
            input_path = Path("/dev/null")

        compiled = self.compile(source, name)
        if compiled.returncode:
            message = diagnostic(compiled.stderr) or show_output(compiled.stdout)
            if expect_skip == "compile":
                if "Indirect assignment is not supported yet" not in message:
                    return self.outcome("fail", f"{name}: unexpected compiler failure: {message}")
                return self.outcome("skip", f"{name}: upstream compiler limitation: {message}")
            if expect_skip:
                return self.outcome("fail", f"{name}: bytecode compilation failed: {message}")
            return self.outcome("fail", f"{name}: bytecode compilation failed: {message}")
        if expect_skip == "compile":
            return self.outcome("fail", f"{name}: expected upstream compilation to fail")

        reference = self.reference(source, name, input_path)
        self.results["ocaml-s"] = reference
        if reference.returncode:
            message = diagnostic(reference.stderr)
            if expect_skip == "reference":
                return self.outcome(
                    "skip",
                    f"{name}: reference recursive interpreter exited " f"{reference.returncode}: {message}",
                )
            if expect_skip:
                return self.outcome("fail", f"{name}: unexpected reference failure")
            return self.outcome(
                "fail",
                f"{name}: reference recursive interpreter exited {reference.returncode}: {message}",
            )
        if expect_skip == "reference":
            return self.outcome("fail", f"{name}: expected reference interpreter to fail")

        upstream = self.upstream(name, input_path)
        baseline = self.lab2(name, input_path)
        custom = self.custom(name, input_path)
        self.results["lamavm"] = upstream
        self.results["lab2-vm"] = baseline
        self.results["custom-vm"] = custom
        if upstream.returncode:
            reason = "timed out" if upstream.timed_out else f"exited {upstream.returncode}"
            return self.outcome("fail", f"{name}: lamavm {reason}: {diagnostic(upstream.stderr)}")
        if baseline.returncode:
            reason = "timed out" if baseline.timed_out else f"exited {baseline.returncode}"
            return self.outcome("fail", f"{name}: lab2 VM {reason}: {diagnostic(baseline.stderr)}")
        if custom.returncode:
            reason = "timed out" if custom.timed_out else f"exited {custom.returncode}"
            return self.outcome("fail", f"{name}: verified pipeline {reason}: {diagnostic(custom.stderr)}")

        expected = normalize(reference.stdout)
        if any(expected != normalize(result.stdout) for result in (upstream, baseline, custom)):
            (self.work / f"{name}.expected").write_text(expected)
            (self.work / f"{name}.actual").write_text(normalize(custom.stdout))
            return self.outcome(
                "fail",
                f"{name}: output mismatch\nocaml-s: {show_output(reference.stdout)}\n"
                f"lamavm: {show_output(upstream.stdout)}\n"
                f"lab2-vm: {show_output(baseline.stdout)}\n"
                f"custom-vm: {show_output(custom.stdout)}",
            )
        return self.outcome(
            "pass",
            f"{name}: {show_output(custom.stdout)}",
        )

    def negative(self, name: str, case: object) -> Outcome:
        self.results = {}
        bytecode = self.work / f"{name}.bc"
        bytecode.write_bytes(case())
        verification = self.verify(name)

        if name in RUNTIME_ONLY_NEGATIVES and verification.returncode:
            self.results["custom-vm"] = verified_pipeline_result(verification)
            return self.outcome("fail", f"{name}: runtime-only input failed static verification")

        if name not in RUNTIME_ONLY_NEGATIVES and not verification.returncode:
            self.results["custom-vm"] = verified_pipeline_result(verification)
            return self.outcome("fail", f"{name}: verifier accepted statically malformed input")

        execution = None
        if name in RUNTIME_ONLY_NEGATIVES:
            execution = self.bytecode(
                self.iter,
                name,
                "custom",
                Path("/dev/null"),
                image=self.verified_image(name),
            )

        result = verified_pipeline_result(verification, execution)
        self.results["custom-vm"] = result
        error = result.stderr.decode(errors="replace").strip()
        expected = STATIC_DIAGNOSTICS.get(name)
        requires_offset = False

        if name in ("end_stack_underflow", "end_extra_operands"):
            expected = "requires stack depth 1"
            requires_offset = True
        elif name.endswith("_stack_underflow"):
            expected = "operand stack underflow"
            requires_offset = True
        elif name.endswith("by_zero"):
            expected = "by zero"
            requires_offset = True
        elif name == "closure_capture_count_mismatch":
            requires_offset = True

        if result.returncode == 0:
            return self.outcome("fail", f"{name}: accepted malformed input")
        if result.returncode < 0 or result.returncode >= 128 or result.timed_out:
            return self.outcome("fail", f"{name}: crashed or timed out (exit {result.returncode})")
        if not error:
            return self.outcome("fail", f"{name}: produced no diagnostic")
        if expected and expected not in error:
            return self.outcome("fail", f"{name}: missing diagnostic '{expected}': {error}")
        if requires_offset and "bytecode offset" not in error:
            return self.outcome("fail", f"{name}: missing instruction offset: {error}")

        return self.outcome(
            "pass",
            f"{name}: custom={result.time_ns}ns diagnostic: {show_output(result.stderr)}",
        )


def regression_names(runner: Runner) -> list[str]:
    return sorted(path.stem for path in runner.regression_dir.glob("test*.lama"))


def negative_cases() -> dict[str, object]:
    return runpy.run_path(str(NEGATIVE_GENERATOR))["CASES"]


def verifier_cases() -> dict[str, object]:
    return runpy.run_path(str(VERIFIER_GENERATOR))["CASES"]


def synthetic_cases() -> dict[str, object]:
    return runpy.run_path(str(SYNTHETIC_GENERATOR))["CASES"]


VM_ORDER = ("verifier", "checked-vm", "custom-vm", "lab2-vm", "lamavm", "ocaml-s")


def suite_section(title: str, outcomes: list[Outcome]) -> dict:
    rows = []
    performance = []
    for outcome in outcomes:
        name, _, details = outcome.message.partition(":")
        if not outcome.results:
            rows.append(
                {
                    "test": name,
                    "vm": "-",
                    "status": outcome.status.upper(),
                    "time_ns": None,
                    "vs_custom": None,
                    "output": details.strip(),
                }
            )
            continue

        custom = outcome.results.get("custom-vm")
        baseline = custom.time_ns if custom else None
        for vm in VM_ORDER:
            if vm not in outcome.results:
                continue
            result = outcome.results[vm]
            rows.append(
                {
                    "test": name,
                    "vm": vm,
                    "status": outcome.status.upper(),
                    "time_ns": result.time_ns,
                    "vs_custom": f"{result.time_ns / baseline:.2f}x" if baseline else None,
                    "output": display_result(result),
                }
            )
            performance.append({"test": name, "vm": vm, **result.stats})
    return {"title": title, "results": rows, "performance": performance}


def summary(outcomes: list[Outcome]) -> dict:
    return {
        "passed": sum(outcome.status == "pass" for outcome in outcomes),
        "failed": sum(outcome.status == "fail" for outcome in outcomes),
        "skipped": sum(outcome.status == "skip" for outcome in outcomes),
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("suite", nargs="?", default="core")
    parser.add_argument("names", nargs="*")
    parser.add_argument("--expect-skip", choices=("compile", "reference"))
    parser.add_argument("--status-file", type=Path)
    parser.add_argument("--work", type=Path)
    args = parser.parse_args()

    suites = {"all", "core", "verifier", "negative"}
    if args.suite not in suites:
        args.names.insert(0, args.suite)
        args.suite = "single"
    if args.names and args.suite in ("all", "core"):
        parser.error("test names require the verifier, negative, or single-test form")
    if args.expect_skip and (args.suite != "single" or len(args.names) != 1):
        parser.error("--expect-skip requires exactly one regression test")
    if args.status_file and (args.suite in ("all", "core") or len(args.names) != 1):
        parser.error("--status-file requires exactly one test")

    if args.work:
        work = args.work.resolve()
        work.mkdir(parents=True, exist_ok=True)
        temporary = None
    else:
        temporary = tempfile.TemporaryDirectory(prefix="lama-vm-tests-")
        work = Path(temporary.name)

    def record(outcome: Outcome) -> None:
        if args.status_file:
            args.status_file.parent.mkdir(parents=True, exist_ok=True)
            args.status_file.write_text(f"{outcome.status.upper()} {outcome.message}\n")

    try:
        runner = Runner(work)
        outcomes: list[Outcome] = []
        sections = []

        if args.suite in ("all", "core", "verifier"):
            cases = verifier_cases()
            names = args.names or list(cases)
            unknown = sorted(set(names) - set(cases))
            if unknown:
                parser.error(f"unknown verifier tests: {', '.join(unknown)}")

            runner.work = work / "verifier" if args.suite in ("all", "core") else work
            runner.work.mkdir(parents=True, exist_ok=True)
            suite_outcomes = []
            for name in names:
                outcome = runner.verification_case(name, cases[name])
                record(outcome)
                suite_outcomes.append(outcome)

            outcomes.extend(suite_outcomes)
            sections.append(suite_section("Verifier tests", suite_outcomes))

        if args.suite in ("all", "core"):
            runner.work = work / "synthetic"
            runner.work.mkdir(parents=True, exist_ok=True)
            suite_outcomes = []
            for name, case in synthetic_cases().items():
                outcome = runner.synthetic(name, case)
                record(outcome)
                suite_outcomes.append(outcome)

            outcomes.extend(suite_outcomes)
            sections.append(suite_section("Checked VM tests", suite_outcomes))

        if args.suite in ("all", "core", "single"):
            available = regression_names(runner)
            names = args.names or available
            unknown = sorted(set(names) - set(available))
            if unknown:
                parser.error(f"unknown regression tests: {', '.join(unknown)}")

            runner.work = work / "regression" if args.suite in ("all", "core") else work
            runner.work.mkdir(parents=True, exist_ok=True)
            suite_outcomes = []
            for name in names:
                outcome = runner.regression(name, args.expect_skip)
                record(outcome)
                suite_outcomes.append(outcome)
                if args.expect_skip and outcome.status == "fail":
                    break

            outcomes.extend(suite_outcomes)
            sections.append(suite_section("Regression tests", suite_outcomes))

        if args.suite in ("all", "core", "negative"):
            cases = negative_cases()
            names = args.names or list(cases)
            unknown = sorted(set(names) - set(cases))
            if unknown:
                parser.error(f"unknown malformed-input tests: {', '.join(unknown)}")

            runner.work = work / "negative" if args.suite in ("all", "core") else work
            runner.work.mkdir(parents=True, exist_ok=True)
            suite_outcomes = []
            for name in names:
                outcome = runner.negative(name, cases[name])
                record(outcome)
                suite_outcomes.append(outcome)

            outcomes.extend(suite_outcomes)
            sections.append(suite_section("Malformed-input tests", suite_outcomes))

        render_report(sections, summary(outcomes))
        return int(any(outcome.status == "fail" for outcome in outcomes))
    finally:
        if temporary:
            temporary.cleanup()


if __name__ == "__main__":
    sys.exit(main())
