import struct

from isa_cases import CASES as ISA_CASES
from isa_cases import closure_indirect_assignment_case
from isa_cases import begin, begin_closure, const, instruction, public_main
import make_bad_bc as bad

CASES = {}


def case(name, valid, data, metadata=(), diagnostic=None, execution=None):
    assert name not in CASES
    CASES[name] = (valid, data, tuple(metadata), diagnostic, execution)


def valid(name, data, metadata=(), execution=None):
    case(name, True, data, metadata, execution=execution)


def invalid(name, data, diagnostic=None):
    case(name, False, data, diagnostic=diagnostic)


functions = [
    begin(2, 7) + const(42) + b"\x16",
    begin(0, 9) + const(1) + const(2) + b"\x01\x16",
    begin_closure(0, 11, 1) + instruction(0x23, 0) + const(4) + b"\x01\x16",
]
second = len(functions[0])
third = second + len(functions[1])
valid(
    "simple_functions_and_closure_metadata",
    public_main(b"".join(functions) + b"\xff"),
    [(0, 7, 1), (second, 9, 2), (third, 11, 2)],
    execution=(0, "", None),
)

recursive_target = 19
recursive = (
    begin()
    + instruction(0x56, recursive_target, 0)
    + b"\x16"
    + begin(0, 65535)
    + instruction(0x56, recursive_target, 0)
    + b"\x18"
    + const(0)
    + b"\x16\xff"
)
valid(
    "begin_stack_capacity_is_checked",
    public_main(recursive),
    [(0, 0, 1), (recursive_target, 65535, 1)],
    execution=(1, "", "bytecode offset 0x13: operand stack overflow"),
)

code = (
    begin(0, 13)
    + const(0)
    + instruction(0x50, 41)
    + const(1)
    + const(2)
    + const(3)
    + b"\x18\x18"
    + instruction(0x15, 46)
    + const(4)
    + b"\x16\xff"
)
valid("branch_peak_uses_deepest_reachable_path", public_main(code), [(0, 13, 3)])

code = (
    begin(0, 5)
    + const(0)
    + b"\x19"
    + const(10)
    + b"\x06"
    + instruction(0x50, 37)
    + const(1)
    + b"\x01"
    + instruction(0x15, 14)
    + b"\x16\xff"
)
valid("loop_peak_and_backedge_depth", public_main(code), [(0, 5, 3)])


def valid_prefix():
    return begin(0, 7) + const(1) + const(2) + b"\x01\x16"


prefix = valid_prefix()
invalid("stack_underflow_does_not_partially_patch", public_main(prefix + begin(0, 5) + b"\x01\x16\xff"))

invalid_offset = len(prefix)
invalid_code = begin(0, 5) + const(0) + instruction(0x50, invalid_offset + 24) + const(1) + const(2) + b"\x18\x16"
invalid("unequal_merge_depth_does_not_partially_patch", public_main(prefix + invalid_code + b"\xff"))

for closure_entry in (False, True):
    entry = begin_closure if closure_entry else begin
    for encoded_locals in (0x00010007, 65536):
        name = f"invalid_local_metadata_{'closure' if closure_entry else 'begin'}_{encoded_locals:08x}"
        invalid(name, public_main(entry(0, encoded_locals) + const(0) + b"\x16\xff"))

code = begin() + const(1) + b"\x19" * 65535 + b"\x18" * 65535 + b"\x16\xff"
invalid("excessive_required_depth_is_rejected", public_main(code))

code = begin(0, 4) + const(7) + instruction(0x15, 20) + b"\x01\x16\xff"
valid("unreachable_tail_is_not_stack_validated", public_main(code), [(0, 4, 1)])

code = begin(0, 1) + const(0) + instruction(0x15, 24) + instruction(0x21, 5) + b"\x16\xff"
invalid("unreachable_tail_still_validates_operands", public_main(code))

for name, _, data in ISA_CASES:
    valid(f"instruction_{name}", data)

sexp = bad.with_code(
    begin() + instruction(0x15, 19) + instruction(0x5B, 0) + const(7) + instruction(0x12, 5, 1) + b"\x16\xff",
    strings=b"main\0tag\0",
    pubs=[(0, 0, 0)],
)
valid("temporary_operand_peak_linear", sexp, [(0, 0, 2)])

closure = public_main(
    begin(0, 1)
    + instruction(0x54, 24, 1)
    + b"\x01"
    + struct.pack("<i", 0)
    + b"\x16"
    + begin_closure(0, 0, 1)
    + instruction(0x23, 0)
    + b"\x16\xff"
)
valid("temporary_operand_peak_cfg", closure, [(0, 1, 3), (24, 0, 1)])

code = begin() + const(1) + b"\x19" * 65534 + instruction(0x12, 5, 1) + b"\x18" * 65534 + b"\x16\xff"
invalid(
    "excessive_temporary_depth_is_rejected",
    bad.with_code(code, strings=b"main\0tag\0", pubs=[(0, 0, 0)]),
)

data, metadata = closure_indirect_assignment_case()
valid(
    "gc_safe_closure_indirect_assignment",
    data,
    metadata,
    execution=(0, "99", None),
)

code = begin_closure(0, 0, 1) + const(1) + b"\x19" * 65532 + instruction(0x33, 0) + b"\x16\xff"
invalid("excessive_closure_reference_depth_is_rejected", public_main(code))


def variable_store_unit(opcode):
    kind = opcode & 3
    entry = begin_closure(0, 0, 1) if kind == 3 else begin(int(kind == 2), int(kind == 1))
    return bad.with_code(
        entry + instruction(opcode, 0) + b"\x16\xff",
        strings=b"main\0",
        globals_=int(kind == 0),
        pubs=[(0, 0, 0)],
    )


underflow_cases = [
    ("sexp", public_main(begin() + instruction(0x12, 0, 1) + b"\x16\xff")),
    ("sti", public_main(begin() + const(1) + b"\x13\x16\xff")),
    ("sta", public_main(begin() + const(1) + const(2) + b"\x14\x16\xff")),
    ("call", public_main(begin() + instruction(0x56, -1, 1) + b"\x16\xff")),
    ("callc", public_main(begin() + instruction(0x55, 0) + b"\x16\xff")),
    ("barray", public_main(begin() + instruction(0x74, 1) + b"\x16\xff")),
    ("patt_str_cmp", public_main(begin() + const(1) + b"\x60\x16\xff")),
    ("patt_string", public_main(begin() + b"\x61\x16\xff")),
    ("patt_array", public_main(begin() + b"\x62\x16\xff")),
    ("patt_sexp", public_main(begin() + b"\x63\x16\xff")),
    ("patt_boxed", public_main(begin() + b"\x64\x16\xff")),
    ("patt_unboxed", public_main(begin() + b"\x65\x16\xff")),
    ("patt_closure", public_main(begin() + b"\x66\x16\xff")),
    ("fail", public_main(begin() + instruction(0x59, 1, 1) + b"\xff")),
    ("fail_keep", public_main(begin() + instruction(0x5A, 1, 1) + b"\xff")),
    ("cjmp_z", public_main(begin() + instruction(0x50, 14) + b"\x16\xff")),
    ("cjmp_nz", public_main(begin() + instruction(0x51, 14) + b"\x16\xff")),
]
underflow_cases += [(f"store_kind_{kind}", variable_store_unit(0x40 + kind)) for kind in range(4)]
for name, data in underflow_cases:
    invalid(f"underflow_{name}", data)

for depth in (0, 2):
    invalid(f"ret_requires_exactly_one_operand_{depth}", public_main(begin() + const(0) * depth + b"\x17\xff"))

for depth in (32768, 65535):
    code = begin(0, 65535) + const(1) + b"\x19" * (depth - 1) + b"\x18" * (depth - 1) + b"\x16\xff"
    valid(
        f"unsigned_metadata_range_{depth}",
        public_main(code),
        [(0, 65535, depth)],
        execution=(0, "", None),
    )


def closure_unit_with_captures(count):
    target = len(begin(0, count)) + 9 + 5 * count + 1
    captures = (b"\x01" + struct.pack("<i", 0)) * count
    code = (
        begin(0, count)
        + instruction(0x54, target, count)
        + captures
        + b"\x16"
        + begin_closure(0, 0, count)
        + instruction(0x23, 0)
        + b"\x16\xff"
    )
    return public_main(code), target


data, target = closure_unit_with_captures(65533)
valid("closure_temporary_peak_at_unsigned_limit", data, [(0, 65533, 65535), (target, 0, 1)])
data, _ = closure_unit_with_captures(65534)
invalid("closure_temporary_peak_overflow", data)

invalid(
    "duplicate_public_names_at_distinct_offsets",
    bad.with_code(begin() + const(0) + b"\x16\xff", strings=b"f\0f\0", pubs=[(0, 0, 0), (2, 0, 0)]),
)
valid(
    "public_function_and_global_namespaces_are_independent",
    bad.with_code(begin() + const(0) + b"\x16\xff", strings=b"f\0f\0", globals_=1, pubs=[(0, 0, 0), (2, 0, 1)]),
    [(0, 0, 1)],
)


def public_symbol_unit(duplicate):
    encoded_names = [f"f{index}".encode() for index in range(4097)]
    strings = b"\0".join(encoded_names) + b"\0"
    offsets = []
    position = 0

    for name in encoded_names:
        offsets.append(position)
        position += len(name) + 1

    if duplicate:
        offsets.append(0)

    return bad.with_code(
        begin() + const(0) + b"\x16\xff",
        strings=strings,
        pubs=[(offset, 0, 0) for offset in offsets],
    )


valid("public_symbol_uniqueness", public_symbol_unit(False))
invalid("public_symbol_duplicate", public_symbol_unit(True), "duplicate public symbol")

for name, data, diagnostic in [
    (
        "import_negative_name",
        bad.with_code(begin() + const(0) + b"\x16\xff", strings=b"M\0", imports=[-1]),
        "string table offset",
    ),
    (
        "import_unterminated_name",
        bad.with_code(begin() + const(0) + b"\x16\xff", strings=b"M", imports=[0]),
        "not NUL-terminated",
    ),
    (
        "public_negative_name",
        bad.with_code(begin() + const(0) + b"\x16\xff", strings=b"f\0", pubs=[(-1, 0, 0)]),
        "string table offset",
    ),
    (
        "public_unterminated_name",
        bad.with_code(begin() + const(0) + b"\x16\xff", strings=b"f", pubs=[(0, 0, 0)]),
        "not NUL-terminated",
    ),
    (
        "public_negative_target",
        bad.with_code(begin() + const(0) + b"\x16\xff", strings=b"f\0", pubs=[(0, -1, 0)]),
        "offset is out of range",
    ),
    (
        "public_eof_target",
        bad.with_code(begin() + const(0) + b"\x16\xff", strings=b"f\0", pubs=[(0, 15, 0)]),
        "does not point to a function entry",
    ),
    (
        "public_operand_target",
        bad.with_code(begin() + const(0) + b"\x16\xff", strings=b"f\0", pubs=[(0, 10, 0)]),
        "not an instruction boundary",
    ),
]:
    invalid(name, data, diagnostic)
