from isa_cases import begin, begin_closure, closure_indirect_assignment_case, const, instruction
import make_bad_bc as bad

CASES = {}


def case(name, data, dependencies, returncode, stdout=None, diagnostic=None):
    assert name not in CASES
    CASES[name] = (data, dependencies, returncode, stdout, diagnostic)


def success(name, data, stdout=""):
    case(name, data, {}, 0, stdout=stdout)


def failure(name, data, dependency, diagnostic):
    case(name, data, {"Dep.bc": dependency}, 1, diagnostic=diagnostic)


code = begin() + instruction(0x56, 28, 0) + instruction(0x56, -1, 1) + b"\x16" + begin() + const(1) + b"\x17\xff"
success(
    "non_tail_ret_returns_a_value",
    bad.with_code(code, strings=b"write\0main\0", pubs=[(6, 0, 0)]),
    "1",
)

for nargs in (0, 1, 2):
    value = instruction(0x22, 0) if nargs else const(0)
    code = begin(nargs, 0) + value + instruction(0x56, -1, 1) + b"\x16\xff"
    success(
        f"program_entry_arguments_{nargs}",
        bad.with_code(code, strings=b"write\0main\0", pubs=[(6, 0, 0)]),
        "0",
    )

main = bad.with_code(
    begin() + instruction(0x56, -1, 0) + b"\x16\xff",
    strings=b"f\0Dep\0main\0",
    imports=[2],
    pubs=[(6, 0, 0)],
)
dependency = bad.with_code(begin(1, 0) + const(0) + b"\x16\xff", strings=b"f\0", pubs=[(0, 0, 0)])
failure(
    "imported_function_arity_is_checked",
    main,
    dependency,
    "CALL argument count 0 does not match target argument count 1",
)

dependency = bad.with_code(
    begin_closure(0, 0, 1) + instruction(0x23, 0) + b"\x16\xff",
    strings=b"f\0",
    pubs=[(0, 0, 0)],
)
failure("imported_call_rejects_closure_entry", main, dependency, 'CALL target "f" does not point to BEGIN')

success(
    "variadic_array_builtin_accepts_zero_arguments",
    bad.with_code(
        begin() + instruction(0x56, -1, 0) + b"\x16\xff",
        strings=b".array\0main\0",
        pubs=[(7, 0, 0)],
    ),
)

data, _ = closure_indirect_assignment_case()
success("gc_safe_closure_indirect_assignment_checked", data, "99")

main = bad.with_code(
    begin() + instruction(0x56, -1, 0) + instruction(0x56, -7, 1) + b"\x16\xff",
    strings=b"f\0Dep\0write\0main\0",
    imports=[2],
    pubs=[(12, 0, 0)],
)
dependency = bad.with_code(begin() + const(7) + b"\x16\xff", strings=b"f\0", pubs=[(0, 0, 0)])
case(
    "imported_function_executes_verified",
    main,
    {"Dep.bc": dependency},
    0,
    stdout="7",
)

dependency = bad.with_code(begin() + b"\x16\xff", strings=b"f\0", pubs=[(0, 0, 0)])
failure("imported_units_are_verified", main, dependency, "stack")
