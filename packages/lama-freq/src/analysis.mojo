import std.sys as sys
from std.sys import size_of
from std.bit import count_trailing_zeros
from bitset import OffsetBitset
from disasm import Disassembler, OP_TARGET
from isa import (
    ENTRY_EOF,
    FLOW_JUMP,
    FLOW_CONDITIONAL,
    FLOW_STOP,
    FLOW_CLOSURE,
    FLOW_CALL,
    FLOW_INDIRECT,
    is_entry,
)
from frequency import Counter
from output import OutputStream
from sequence import Sequence
from unit import open_unit, TableReader, Unit
from validation import validate


def instruction_boundaries(
    decoder: Disassembler, mut count: Int
) raises -> OffsetBitset:
    var boundaries = OffsetBitset(decoder.code_size)
    var offset = 0
    count = 0

    while offset < decoder.code_size:
        boundaries.add(offset)
        count += 1
        decoder.decode(offset)

        ref instruction = decoder.decoded[]
        if decoder.properties(Int(instruction.opcode)).entry_kind == ENTRY_EOF:
            if Int(instruction.next) != decoder.code_size:
                raise Error("unexpected EOF inside code section")
            return boundaries^

        if (
            instruction.operand_count
            and instruction.operand_kinds[0] == OP_TARGET
        ):
            var target = Int(instruction.operands[0])
            if target < 0 or target >= decoder.code_size - 1:
                raise Error(
                    "jump target out of range at code offset " + String(offset)
                )

        offset = Int(instruction.next)

    raise Error("code section does not end with EOF")


struct Reachability(Movable):
    var visited: OffsetBitset
    var work: List[UInt32]
    var bytes: Int

    def __init__(out self, code_size: Int, instruction_count: Int):
        self.visited = OffsetBitset(code_size)
        # Each instruction can enter the queue once.
        self.work = List[UInt32](capacity=instruction_count)
        self.bytes = self.work.capacity() * size_of[UInt32]()

    def schedule(mut self, offset: Int):
        if self.visited.add(offset):
            self.work.append(UInt32(offset))


def roots(unit: Unit, mut state: Reachability, root_zero: Bool) raises:
    if root_zero:
        unit.decoder.decode(0)
        var kind = unit.decoder.properties(
            Int(unit.decoder.decoded[].opcode)
        ).entry_kind
        if not is_entry(kind):
            raise Error("root does not point to a function entry")
        state.schedule(0)

    var publics = TableReader(
        unit.descriptor,
        unit.publics_start,
        9 * unit.publics_count,
        "public",
    )
    for index in range(unit.publics_count):
        var symbol = publics.public_symbol()
        if symbol.flag == 0:
            state.schedule(symbol.offset)


def reachability(
    unit: Unit,
    mut state: Reachability,
    mut labels: OffsetBitset,
    root_zero: Bool,
) raises:
    roots(unit, state, root_zero)

    var pending = OffsetBitset(unit.decoder.code_size)
    var indirect = False

    while len(state.work):
        var offset = Int(state.work.pop())
        unit.decoder.decode(offset)

        ref instruction = unit.decoder.decoded[]
        var effect = unit.decoder.properties(Int(instruction.opcode))
        var target = -1

        if effect.target_operand >= 0:
            target = Int(instruction.operands[effect.target_operand])

        if effect.flow == FLOW_JUMP or effect.flow == FLOW_CONDITIONAL:
            labels.add(target)
            state.schedule(target)

        elif effect.flow == FLOW_CALL:
            if target >= 0:
                state.schedule(target)

        elif effect.flow == FLOW_CLOSURE:
            if target >= 0:
                if indirect:
                    state.schedule(target)
                else:
                    pending.add(target)

        elif effect.flow == FLOW_INDIRECT and not indirect:
            indirect = True

            for index in range(len(pending.words)):
                var bits = pending.words[index]
                while bits:
                    state.schedule(index * 64 + Int(count_trailing_zeros(bits)))
                    bits &= bits - 1

        if effect.flow != FLOW_JUMP and effect.flow != FLOW_STOP:
            state.schedule(Int(instruction.next))


def analyze(
    path: String, budget: Int, directory: String, stats: Bool, root_zero: Bool
) raises:
    var unit = open_unit(path)
    ref decoder = unit.decoder

    var instruction_count = 0
    var boundaries = instruction_boundaries(decoder, instruction_count)
    var cfg_bytes = validate(unit, boundaries, directory)
    _ = boundaries^

    var state = Reachability(decoder.code_size, instruction_count)
    var labels = OffsetBitset(decoder.code_size)
    reachability(unit, state, labels, root_zero)
    state.work = List[UInt32]()

    var counter = Counter(budget, directory)

    var previous = -1
    var offset = 0
    var instructions = 0
    var pairs = 0

    while offset < decoder.code_size:
        decoder.decode(offset)

        var end = Int(decoder.decoded[].next)
        var effect = decoder.properties(Int(decoder.decoded[].opcode))

        if offset not in state.visited:
            previous = -1
            offset = end
            continue

        counter.add(
            Sequence(
                decoder.unit.code.unsafe_offset(offset), UInt32(end - offset), 0
            )
        )
        instructions += 1

        if previous >= 0 and offset not in labels:
            counter.add(
                Sequence(
                    decoder.unit.code.unsafe_offset(previous),
                    UInt32(end - previous),
                    UInt32(offset - previous),
                )
            )
            pairs += 1

        previous = offset
        if effect.flow == FLOW_STOP or effect.flow == FLOW_JUMP:
            previous = -1

        offset = end

    var stream = OutputStream()
    counter.render(decoder, stream)
    stream.flush()

    if stats:
        print(t"code instructions: {instruction_count}", file=sys.stderr)
        print(t"CFG mapping peak bytes: {cfg_bytes}", file=sys.stderr)
        print(t"reachability mapping bytes: {state.bytes}", file=sys.stderr)
        print(t"reachable instructions: {instructions}", file=sys.stderr)
        print(t"jump labels: {labels.count}", file=sys.stderr)
        print(t"bigram occurrences: {pairs}", file=sys.stderr)
        print(t"counter spills: {counter.runs.batches}", file=sys.stderr)
