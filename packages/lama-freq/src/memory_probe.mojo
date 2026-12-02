from disasm import CBytecodeUnit, CDecodedInstruction
from sequence import Sequence, Record
from std.sys import size_of

from isa import (
    InstructionProperties,
    properties,
    FLOW_JUMP,
    FLOW_CALL,
    FLOW_INDIRECT,
    FLOW_CLOSURE,
    ENTRY_BEGIN,
    ENTRY_BEGIN_CLOSURE,
    ENTRY_EOF,
    STACK_EXACT_ONE,
)
from frequency import MAX_KEYS
from unit import MAX_SECTION_BYTES, TABLE_BUFFER_BYTES
from std.ffi import c_int, external_call

comptime MIB = 1 << 20
comptime GIB = 1 << 30
comptime RUNTIME_ADDRESS_SPACE_RESERVE = 3 * GIB


def round_pages(bytes: Int, page_size: Int) -> Int:
    return ((bytes + page_size - 1) // page_size) * page_size


def main():
    assert size_of[CBytecodeUnit]() == 104
    assert size_of[CDecodedInstruction]() == 88
    assert size_of[InstructionProperties]() == 8
    assert 256 * size_of[InstructionProperties]() == 2048
    assert size_of[Sequence]() == 16
    assert size_of[Record[True]]() == 24
    assert TABLE_BUFFER_BYTES == 64 * 1024
    var table = Dict[Sequence, Int]()
    var entry_bytes = size_of[type_of(table._table._slots[])]()
    assert entry_bytes <= 48
    assert MAX_KEYS <= 1 << 20
    assert size_of[UInt32]() == 4

    var targets = List[UInt32]()
    for index in range(1025):
        targets.append(UInt32(index))
    assert targets.capacity() <= 2 * len(targets)

    assert properties(0x15).flow == FLOW_JUMP
    assert properties(0x50).pops == 1 and properties(0x50).pushes == 0
    assert properties(0x56).flow == FLOW_CALL
    assert properties(0x55).flow == FLOW_INDIRECT
    assert properties(0x54).flow == FLOW_CLOSURE
    assert properties(0x52).entry_kind == ENTRY_BEGIN
    assert properties(0x53).entry_kind == ENTRY_BEGIN_CLOSURE
    assert properties(0xFF).entry_kind == ENTRY_EOF
    assert properties(0x16).stack_rule == STACK_EXACT_ONE
    assert properties(0x01).pops == 2 and properties(0x01).pushes == 1
    assert properties(0x12).pop_operand == 1

    # Pinned Dict growth uses power-of-two slots at a 7/8 load threshold
    var slots = 1
    while slots * 7 // 8 <= MAX_KEYS:
        slots *= 2
    var old_slots = slots // 2
    var tables = (slots + old_slots) * (entry_bytes + 1) + 32
    var relocations = 2 * old_slots * size_of[Tuple[Int, Int]]()
    var indices = 4 * slots * size_of[Int32]() + slots
    var dictionary_peak = tables + relocations + indices
    var sorting_peak = 3 * MAX_KEYS * size_of[Record[True]]()
    assert dictionary_peak <= 256 * MIB
    assert dictionary_peak + sorting_peak <= 512 * MIB

    var page_size = Int(external_call["getpagesize", c_int]())
    assert page_size == 4096  # pinned x86_64-linux
    var sections = 2 * round_pages(MAX_SECTION_BYTES + page_size - 1, page_size)
    var words = (MAX_SECTION_BYTES + 63) // 64
    var bitset = round_pages(words * size_of[UInt64](), page_size)
    var branches = MAX_SECTION_BYTES // 5
    var rank_checkpoints = round_pages(
        words * size_of[UInt32](), page_size
    )
    var target_growth = 16 * branches
    var label_storage = rank_checkpoints + 8 * (branches + 1)
    var cfg = 2 * bitset + max(target_growth, label_storage)
    var reachability = 4 * MAX_SECTION_BYTES
    var bitsets = 3 * bitset

    var peak = sections + max(cfg, reachability) + bitsets + 512 * MIB + 8 * MIB
    assert cfg < reachability
    assert peak < 14 * GIB
    var process = peak + RUNTIME_ADDRESS_SPACE_RESERVE
    assert process < 17 * GIB
    assert process < 32_000_000_000
    print(t"analyzer-owned allocation/mapping working bound: {peak} bytes")
    print(t"whole-process address-space working budget: {process} bytes")
