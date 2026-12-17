import json
import os
from pathlib import Path
import runpy

ROOT = Path(os.environ.get("LAB4_ROOT") or Path(__file__).resolve().parents[2])
SCRIPT_ROOT = Path(os.environ.get("VM_TEST_ROOT") or ROOT / "packages" / "vm-test")


def cases(filename):
    return runpy.run_path(str(SCRIPT_ROOT / filename))["CASES"]


rows = []
for suite, filename in (
    ("verifier", "verifier_cases.py"),
    ("checked-vm", "synthetic_cases.py"),
    ("malformed-input", "make_bad_bc.py"),
):
    rows.extend({"suite": suite, "test": name} for name in cases(filename))

regression = Path(os.environ["LAMA_DIR"]) / "regression"
rows.extend({"suite": "regression", "test": path.stem} for path in sorted(regression.glob("test*.lama")))

print(json.dumps(rows))
