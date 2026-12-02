from std.ffi import external_call
from std.memory import Pointer

# Please treat this as a tiny workaround, copy-pasting those codes
# and not exporting them in .patch will require a lot of FFI wraps
comptime ENTRY_BEGIN = 1
comptime ENTRY_BEGIN_CLOSURE = 2
comptime ENTRY_EOF = 3

comptime FLOW_STOP = 1
comptime FLOW_JUMP = 2
comptime FLOW_CONDITIONAL = 3
comptime FLOW_CLOSURE = 4
comptime FLOW_INDIRECT = 5
comptime FLOW_CALL = 6

comptime STACK_RESET = 1
comptime STACK_EXACT_ONE = 2


@fieldwise_init
struct InstructionProperties(ImplicitlyCopyable):
    var flow: UInt8
    var stack_rule: UInt8
    var entry_kind: UInt8
    var pop_operand: Int8
    var pops: UInt8
    var pushes: UInt8
    var target_operand: Int8
    var needs_ordered_validation: UInt8


def properties(opcode: Int) -> InstructionProperties:
    return external_call[
        "disasm_properties", Pointer[InstructionProperties, ImmUntrackedOrigin]
    ](UInt8(opcode))[]


def is_entry(kind: UInt8) -> Bool:
    return kind == ENTRY_BEGIN or kind == ENTRY_BEGIN_CLOSURE
