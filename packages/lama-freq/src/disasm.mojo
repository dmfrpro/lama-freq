from std.collections import Array
from std.ffi import c_int, c_size_t, external_call
from std.memory import Pointer
from std.memory.alloc import Layout, alloc

from output import CFileHandle, OutputStream
from isa import InstructionProperties, properties

comptime DISASM_OK = 0
comptime DISASM_STYLE_FREQUENCY = 1
comptime DisasmBytePointer = Pointer[UInt8, MutUntrackedOrigin]


comptime OP_INTEGER = 0
comptime OP_STRING = 1
comptime OP_TARGET = 2
comptime OP_CALLABLE = 3
comptime OP_GLOBAL = 4
comptime OP_LOCAL = 5
comptime OP_ARGUMENT = 6
comptime OP_CAPTURE = 7


@fieldwise_init
struct CBytecodeUnit(ImplicitlyCopyable):
    var map_base: DisasmBytePointer
    var map_size: c_size_t
    var version: Int32
    var string_table: DisasmBytePointer
    var string_table_size: c_size_t
    var code: DisasmBytePointer
    var code_size: c_size_t
    var pubs: DisasmBytePointer
    var pubs_len: c_size_t
    var imports: DisasmBytePointer
    var imports_len: c_size_t
    var globals_count: c_size_t
    var name: DisasmBytePointer


@fieldwise_init
struct CDecodedInstruction(Copyable, Deinitable):
    var start: c_size_t
    var next: c_size_t
    var opcode: UInt8
    var operand_count: c_size_t
    var operands: Array[Int32, 4]
    var operand_kinds: Array[Int32, 4]
    var capture_offset: c_size_t
    var capture_count: c_size_t
    var has_variable_payload: c_int


def disasm_status_message(status: Int) -> StaticString:
    if status == 1:
        return "invalid decoder argument"

    if status == 2:
        return "truncated instruction"

    if status == 3:
        return "unknown opcode"

    if status == 4:
        return "negative operand count"

    if status == 5:
        return "invalid closure capture kind"

    if status == 6:
        return "string table offset is out of range"

    if status == 7:
        return "string is not NUL-terminated"

    if status == 8:
        return "cannot write disassembly"

    return "unknown decoder error"


struct Disassembler(Movable):
    var unit: CBytecodeUnit
    var decoded: Pointer[CDecodedInstruction, MutUntrackedOrigin]
    var property_table: List[InstructionProperties]
    var code_size: Int

    def __init__(
        out self,
        strings: DisasmBytePointer,
        strings_size: Int,
        code: DisasmBytePointer,
        code_size: Int,
    ):
        # The shared decoder only reads the string and code section views.
        self.unit = CBytecodeUnit(
            code,
            0,
            1,
            strings,
            c_size_t(strings_size),
            code,
            c_size_t(code_size),
            code,
            0,
            code,
            0,
            0,
            code,
        )

        self.decoded = alloc(Layout[CDecodedInstruction].single()).unsafe_leak()
        self.property_table = List[InstructionProperties](capacity=256)
        for opcode in range(256):
            self.property_table.append(properties(opcode))
        self.code_size = code_size

    def properties(self, opcode: Int) -> InstructionProperties:
        return self.property_table[opcode]

    def __deinit__(deinit self):
        self.decoded.unsafe_free()

    def _decode(self, offset: Int, output: Optional[CFileHandle]) raises:
        var cursor = self.unit.code.unsafe_offset(offset)

        var status = external_call["disassemble_one", c_int](
            Pointer(to=self.unit),
            Pointer(to=cursor),
            output,
            c_int(DISASM_STYLE_FREQUENCY),
            self.decoded,
        )

        if status != DISASM_OK:
            raise Error(
                String(disasm_status_message(Int(status)))
                + " at code offset "
                + String(offset)
            )

    def decode(self, offset: Int) raises:
        self._decode(offset, Optional[CFileHandle]())

    def write(self, offset: Int, stream: OutputStream) raises:
        self._decode(offset, Optional[CFileHandle](stream.handle))

    def capture(
        self, instruction: CDecodedInstruction, index: Int
    ) -> Tuple[Int, Int]:
        var position = Int(instruction.capture_offset) + 5 * index
        var data = self.unit.code.unsafe_offset(position)

        return (
            Int(data[]),
            Int(data.unsafe_offset(1).unsafe_bitcast[Int32]()[]),
        )
