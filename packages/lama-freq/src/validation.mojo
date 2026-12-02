from std.sys import size_of
from std.bit import pop_count
from std.collections import Array
from bitset import OffsetBitset
from disasm import (
    CDecodedInstruction,
    OP_GLOBAL,
    OP_LOCAL,
    OP_ARGUMENT,
    OP_CAPTURE,
    OP_CALLABLE,
)
from isa import (
    ENTRY_BEGIN,
    ENTRY_BEGIN_CLOSURE,
    ENTRY_EOF,
    FLOW_STOP,
    FLOW_JUMP,
    FLOW_CONDITIONAL,
    FLOW_CLOSURE,
    STACK_RESET,
    STACK_EXACT_ONE,
    InstructionProperties,
    is_entry,
)
from unit import Unit, string_view, validate_symbols


def variable(
    unit: Unit, entry: CDecodedInstruction, kind: Int, value: Int
) raises:
    if kind == OP_GLOBAL:
        if value < 0:
            _ = string_view(unit, -value - 1)
        elif value >= unit.globals_count:
            raise Error("global index is out of range")
        return

    var bound = Int(entry.operands[1])

    if kind == OP_ARGUMENT:
        bound = Int(entry.operands[0])
    elif kind == OP_CAPTURE:
        bound = 0
        if unit.decoder.properties(Int(entry.opcode)).entry_kind == ENTRY_BEGIN_CLOSURE:
            bound = Int(entry.operands[2])

    if value < 0 or value >= bound:
        raise Error("variable index is out of range")


def operands(
    unit: Unit,
    boundaries: OffsetBitset,
    entry: CDecodedInstruction,
    instruction: CDecodedInstruction,
) raises:
    ref decoder = unit.decoder

    for i in range(Int(instruction.operand_count)):
        var kind = Int(instruction.operand_kinds[i])
        var value = Int(instruction.operands[i])

        if kind >= OP_GLOBAL and kind <= OP_CAPTURE:
            variable(unit, entry, kind, value)

        elif kind == OP_CALLABLE:
            if value < 0:
                _ = string_view(unit, -value - 1)
                continue

            if value >= decoder.code_size or value not in boundaries:
                raise Error("function target is not an instruction boundary")

            decoder.decode(value)

            var target = decoder.decoded[].copy()
            var kind = decoder.properties(Int(target.opcode)).entry_kind
            var closure = (
                decoder.properties(Int(instruction.opcode)).flow == FLOW_CLOSURE
            )

            if kind != ENTRY_BEGIN and (
                not closure or kind != ENTRY_BEGIN_CLOSURE
            ):
                raise Error(
                    "CALL/CLOSURE target does not point to a function entry"
                )

            if closure and kind == ENTRY_BEGIN_CLOSURE:
                if Int(instruction.capture_count) != Int(target.operands[2]):
                    raise Error(
                        "CLOSURE capture count does not match target capture count"
                    )

    for i in range(Int(instruction.capture_count)):
        var kind, value = decoder.capture(instruction, i)
        variable(unit, entry, OP_GLOBAL + kind, value)


struct LabelStates(Movable):
    var start: Int
    var end: Int
    var labels: OffsetBitset
    var ranks: List[UInt32]
    var depths: List[UInt32]
    var work: List[UInt32]

    def __init__(out self, start: Int, end: Int):
        self.start = start
        self.end = end
        self.labels = OffsetBitset(end - start)
        self.labels.add(0)
        self.ranks = List[UInt32]()
        self.depths = List[UInt32]()
        self.work = List[UInt32]()

    def prepare(mut self):
        self.ranks = List[UInt32](length=len(self.labels.words), fill=0)
        var total = 0
        for index in range(len(self.labels.words)):
            self.ranks[index] = UInt32(total)
            total += Int(pop_count(self.labels.words[index]))
        self.depths = List[UInt32](length=self.labels.count, fill=0)
        self.work = List[UInt32](capacity=self.labels.count)

    def allocation_bytes(self) -> Int:
        return (
            self.labels.allocation_bytes()
            + self.ranks.capacity() * size_of[UInt32]()
            + self.depths.capacity() * size_of[UInt32]()
            + self.work.capacity() * size_of[UInt32]()
        )

    def contains(self, offset: Int) -> Bool:
        return offset - self.start in self.labels

    def rank(self, offset: Int) -> Int:
        var local = offset - self.start
        var word = local >> 6
        var bit = local & 63
        var below = (UInt64(1) << UInt64(bit)) - 1
        return Int(self.ranks[word]) + Int(
            pop_count(self.labels.words[word] & below)
        )

    def check(self, offset: Int) raises:
        if offset < self.start or offset >= self.end:
            raise Error(
                "fallthrough reaches another function or EOF inside a function body"
            )

    def record(mut self, offset: Int, depth: Int) raises -> Bool:
        self.check(offset)
        var index = self.rank(offset)
        var encoded = UInt32(depth + 1)
        var old = self.depths[index]
        if old:
            if old != encoded:
                raise Error("stack depth mismatch")
            return False
        self.depths[index] = encoded
        return True

    def schedule(mut self, offset: Int, depth: Int) raises:
        if self.record(offset, depth):
            self.work.append(UInt32(offset))

    def pop(mut self) -> Int:
        return Int(self.work.pop())

    def depth(self, offset: Int) -> Int:
        return Int(self.depths[self.rank(offset)]) - 1


def stack_effect(
    effect: InstructionProperties, operands: Array[Int32, 4], depth: Int
) raises -> Int:
    if effect.stack_rule == STACK_RESET:
        return 0

    if effect.stack_rule == STACK_EXACT_ONE:
        if depth != 1:
            raise Error("instruction requires stack depth 1")
        return depth

    var pops = Int(effect.pops)
    if effect.pop_operand >= 0:
        pops += Int(operands[Int(effect.pop_operand)])

    if depth < pops:
        raise Error("stack underflow")

    var next = depth - pops + Int(effect.pushes)
    if next > 0x7FFFFFFF:
        raise Error("stack depth overflow")

    return next


def walk(
    unit: Unit,
    mut state: LabelStates,
    mut seen: OffsetBitset,
    offset: Int,
    depth: Int,
) raises:
    ref decoder = unit.decoder
    var current = offset
    var current_depth = depth

    while True:
        state.check(current)
        if state.contains(current):
            _ = state.record(current, current_depth)
        if not seen.add(current):
            return

        decoder.decode(current)
        ref instruction = decoder.decoded[]
        var effect = decoder.properties(Int(instruction.opcode))
        var next = stack_effect(effect, instruction.operands, current_depth)

        if effect.flow == FLOW_JUMP or effect.flow == FLOW_CONDITIONAL:
            state.schedule(
                Int(instruction.operands[Int(effect.target_operand)]), next
            )

        if effect.flow == FLOW_JUMP or effect.flow == FLOW_STOP:
            return

        current = Int(instruction.next)
        current_depth = next


def function_body(
    unit: Unit,
    boundaries: OffsetBitset,
    mut seen: OffsetBitset,
    start: Int,
) raises -> Tuple[Int, Int]:
    ref decoder = unit.decoder
    var entry = decoder.decoded[].copy()
    var targets = List[UInt32]()
    var linear_depth = 0
    var linear_active = True
    var offset = start

    while offset < decoder.code_size:
        decoder.decode(offset)

        var instruction = decoder.decoded[].copy()
        var effect = decoder.properties(Int(instruction.opcode))
        if offset != start and (
            is_entry(effect.entry_kind) or effect.entry_kind == ENTRY_EOF
        ):
            break

        operands(unit, boundaries, entry, instruction)
        if effect.flow == FLOW_JUMP or effect.flow == FLOW_CONDITIONAL:
            var target = Int(instruction.operands[Int(effect.target_operand)])

            if target not in boundaries:
                raise Error(
                    "instruction overlaps another instruction: target is not an instruction boundary"
                )
            if target == start:
                raise Error("jump target points to a function entry")
            if target < start:
                raise Error("jump target is outside function body")
            targets.append(UInt32(target))

        if linear_active:
            linear_depth = stack_effect(
                effect, instruction.operands, linear_depth
            )
            if (
                effect.flow == FLOW_JUMP
                or effect.flow == FLOW_CONDITIONAL
                or effect.flow == FLOW_STOP
            ):
                linear_active = False

        offset = Int(instruction.next)

    var end = offset
    if not len(targets):
        if linear_active:
            raise Error(
                "fallthrough reaches another function or EOF inside a function body"
            )
        return (end, seen.allocation_bytes())

    for target in targets:
        if Int(target) >= end:
            raise Error("jump target is outside function body")

    var state = LabelStates(start, end)
    if not len(seen.words):
        seen = OffsetBitset(decoder.code_size)
    for target in targets:
        state.labels.add(Int(target) - start)
    var scan_bytes = (
        seen.allocation_bytes()
        + 2 * targets.capacity() * size_of[UInt32]()
        + state.labels.allocation_bytes()
    )
    _ = targets^
    state.prepare()
    state.schedule(start, 0)

    while len(state.work):
        offset = state.pop()
        if offset not in seen:
            walk(unit, state, seen, offset, state.depth(offset))

    var storage_bytes = seen.allocation_bytes() + state.allocation_bytes()
    return (end, max(scan_bytes, storage_bytes))


def validate(
    unit: Unit, boundaries: OffsetBitset, directory: String
) raises -> Int:
    validate_symbols(unit, boundaries, directory)
    ref decoder = unit.decoder

    var seen = OffsetBitset(0)
    var peak_bytes = 0
    var offset = 0

    while offset < decoder.code_size:
        decoder.decode(offset)

        ref instruction = decoder.decoded[]
        var kind = decoder.properties(Int(instruction.opcode)).entry_kind
        if kind == ENTRY_EOF:
            offset = Int(instruction.next)
            continue
        if not is_entry(kind):
            raise Error("instruction is outside a function body")

        var next: Int
        var body_bytes: Int
        next, body_bytes = function_body(unit, boundaries, seen, offset)
        peak_bytes = max(peak_bytes, body_bytes)
        offset = next

    return peak_bytes
