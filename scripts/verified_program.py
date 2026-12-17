#!/usr/bin/env python3

import argparse
import os
from pathlib import Path
import shutil
import struct
import sys

from vm_report import Result, empty_usage_stats, run_measurement


def unit_name(path: Path) -> str:
    name = path.name
    if len(name) > 3 and name.endswith(".bc"):
        return name[:-3]
    return name


def module_name(data: bytes, offset: int, strings_size: int) -> str:
    start = 24 + offset
    end = data.index(0, start, 24 + strings_size)
    return os.fsdecode(data[start:end])


def output_path(directory: Path, name: str) -> Path:
    if not name or name in (".", "..") or "/" in name or "\0" in name:
        raise ValueError(f"unsafe bytecode unit name: {name!r}")
    return directory / f"{name}.bc"


def combine_results(results: list[Result], error: str = "") -> Result:
    stats = {name: sum(result.stats.get(name, 0) for result in results) for name in empty_usage_stats()}
    stderr = b"".join(
        result.stderr if not result.stderr or result.stderr.endswith(b"\n") else result.stderr + b"\n"
        for result in results
        if result.stderr
    )
    if error:
        stderr += f"{error}\n".encode()
    failed = next((result for result in results if result.returncode), None)
    return Result(
        returncode=failed.returncode if failed else int(bool(error)),
        time_ns=sum(result.time_ns for result in results),
        stdout=b"",
        stderr=stderr,
        stats=stats,
        timed_out=any(result.timed_out for result in results),
    )


def verify_program(
    verifier: str,
    source: Path,
    output_dir: Path,
    search_paths: list[Path],
    log_path: Path,
    timeout: int,
) -> tuple[Result, Path]:
    source = source.resolve()
    output_dir.mkdir(parents=True, exist_ok=True)
    main_image = output_dir / source.name
    results: list[Result] = []
    visited: set[str] = set()
    error = ""

    def resolve_import(importer: Path, name: str) -> Path | None:
        for directory in (importer.parent, *search_paths):
            candidate = directory / f"{name}.bc"
            if candidate.is_file():
                return candidate
        return None

    def visit(path: Path, name: str, annotated: Path) -> bool:
        nonlocal error
        if name in visited:
            return True
        if annotated.resolve() == path.resolve():
            error = f"{path}: output directory must differ from the input unit directory"
            return False
        visited.add(name)
        annotated.parent.mkdir(parents=True, exist_ok=True)
        annotated.unlink(missing_ok=True)
        suffix = "" if not results else f".{len(results)}"
        unit_log = log_path.with_name(log_path.name + suffix)
        result = run_measurement(
            [verifier, "--output", str(annotated), str(path)],
            unit_log,
            timeout=timeout,
        )
        results.append(result)
        if result.returncode:
            error = f"{path}: verification failed"
            return False
        if not annotated.is_file():
            error = f"{path}: verifier did not produce {annotated}"
            return False

        data = path.read_bytes()
        _, strings_size, _, imports_count, _ = struct.unpack_from("<5i", data, 4)
        imports_offset = 24 + strings_size
        for index in range(imports_count):
            string_offset = struct.unpack_from("<i", data, imports_offset + 4 * index)[0]
            imported_name = module_name(data, string_offset, strings_size)
            if imported_name == "Std":
                continue
            try:
                imported_image = output_path(output_dir, imported_name)
            except ValueError as exc:
                error = f"{path}: {exc}"
                return False
            imported_path = resolve_import(path, imported_name)
            if imported_path is None:
                error = f"{path}: cannot find bytecode unit {imported_name!r}"
                return False
            if not visit(imported_path.resolve(), imported_name, imported_image):
                return False
        return True

    try:
        visit(source, unit_name(source), main_image)
    except (OSError, ValueError, struct.error) as exc:
        error = f"{source}: {exc}"
    return combine_results(results, error), main_image


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("-I", dest="search_paths", action="append", default=[], type=Path)
    parser.add_argument("--output-dir", required=True, type=Path)
    parser.add_argument("--verifier", default=os.environ.get("VERIFIER"))
    parser.add_argument("--timeout", type=int, default=60)
    parser.add_argument("source", type=Path)
    args = parser.parse_args()
    verifier = args.verifier or shutil.which("lama-verifier")
    if not verifier:
        parser.error("lama-verifier not found")
    args.output_dir.mkdir(parents=True, exist_ok=True)
    result, image = verify_program(
        verifier,
        args.source,
        args.output_dir,
        [path.resolve() for path in args.search_paths],
        args.output_dir / "verification.out",
        args.timeout,
    )
    if result.stderr:
        sys.stderr.buffer.write(result.stderr)
    if result.returncode:
        return result.returncode if result.returncode > 0 else 1
    print(image)
    return 0


if __name__ == "__main__":
    sys.exit(main())
