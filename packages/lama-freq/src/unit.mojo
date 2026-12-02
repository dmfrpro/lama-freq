from std.ffi import c_int, c_long, external_call
from std.memory import Pointer
from std.collections import Array

from disasm import DisasmBytePointer, Disassembler
from isa import ENTRY_BEGIN, ENTRY_BEGIN_CLOSURE
from sequence import Sequence
from frequency import Counter
from bitset import OffsetBitset


comptime MAX_SECTION_BYTES = 0x7FFFFFFF
comptime TABLE_BUFFER_BYTES = 64 * 1024


struct Mapping(Movable):
    var base: DisasmBytePointer
    var data: DisasmBytePointer
    var length: Int

    def __init__(out self, fd: c_int, offset: Int, size: Int) raises:
        var page_size = Int(external_call["getpagesize", c_int]())
        var prefix = offset % page_size

        self.length = prefix + size
        self.base = DisasmBytePointer(unsafe_from_address=1)
        self.data = self.base

        if self.length:
            var address = external_call["mmap", UInt](
                Optional[Pointer[NoneType, MutUntrackedOrigin]](),
                self.length,
                c_int(1),
                c_int(2),
                fd,
                c_long(offset - prefix),
            )

            if Int(address) == -1:
                raise Error("cannot map bytecode section")

            self.base = DisasmBytePointer(unsafe_from_address=Int(address))
            self.data = self.base.unsafe_offset(prefix)

    def __deinit__(deinit self):
        if self.length:
            _ = external_call["munmap", c_int](self.base, self.length)


@fieldwise_init
struct PublicSymbol(ImplicitlyCopyable):
    var name: Int
    var offset: Int
    var flag: Int


struct TableReader(Movable):
    var descriptor: c_int
    var position: Int
    var end: Int
    var name: StaticString
    var buffer: List[UInt8]
    var cursor: Int
    var available: Int

    def __init__(
        out self,
        descriptor: c_int,
        start: Int,
        size: Int,
        name: StaticString,
    ):
        self.descriptor = descriptor
        self.position = start
        self.end = start + size
        self.name = name
        self.buffer = List[UInt8](length=TABLE_BUFFER_BYTES, fill=0)
        self.cursor = 0
        self.available = 0

    def read_byte(mut self) raises -> Int:
        if self.cursor == self.available:
            var wanted = min(len(self.buffer), self.end - self.position)
            if wanted <= 0:
                raise Error("truncated " + String(self.name) + " table")
            var count = external_call["pread", Int](
                self.descriptor,
                self.buffer.unsafe_ptr(),
                wanted,
                c_long(self.position),
            )
            if count != wanted:
                raise Error("truncated " + String(self.name) + " table")
            self.position += count
            self.cursor = 0
            self.available = count

        var value = Int(self.buffer[self.cursor])
        self.cursor += 1
        return value

    def read_i32(mut self) raises -> Int:
        var bytes = Array[UInt8, 4](fill=0)
        for index in range(4):
            bytes[index] = UInt8(self.read_byte())
        var pointer = bytes.unsafe_ptr().unsafe_origin_cast[
            MutUntrackedOrigin
        ]()
        return load_i32(pointer, 0)

    def public_symbol(mut self) raises -> PublicSymbol:
        return PublicSymbol(self.read_i32(), self.read_i32(), self.read_byte())


struct Unit(Movable):
    var strings: Mapping
    var code: Mapping
    var decoder: Disassembler
    var descriptor: c_int
    var globals_count: Int
    var imports_count: Int
    var publics_count: Int
    var imports_start: Int
    var publics_start: Int

    def __init__(out self, fd: c_int) raises:
        self.descriptor = fd

        var header = Array[Int32, 6](fill=0)
        if (
            external_call["pread", Int](fd, header.unsafe_ptr(), 24, c_long(0))
            != 24
        ):
            raise Error("short bytecode header")

        if header[0] != 0x614D614C:
            raise Error("bad magic, expected LaMa")

        if header[1] != 1:
            raise Error("unsupported bytecode version")

        for i in range(2, 6):
            if header[i] < 0:
                raise Error("negative bytecode section size or count")

        self.globals_count = Int(header[3])
        self.imports_count = Int(header[4])
        self.publics_count = Int(header[5])

        var strings_size = Int(header[2])
        self.imports_start = 24 + strings_size
        self.publics_start = self.imports_start + 4 * self.imports_count

        var code_start = (
            24 + strings_size + 4 * Int(header[4]) + 9 * Int(header[5])
        )
        var file_size = Int(
            external_call["lseek", c_long](fd, c_long(0), c_int(2))
        )
        var code_size = file_size - code_start

        if code_size <= 0 or code_size > MAX_SECTION_BYTES:
            raise Error("missing, truncated or oversized code section")

        self.strings = Mapping(fd, 24, strings_size)
        self.code = Mapping(fd, code_start, code_size)
        self.decoder = Disassembler(
            self.strings.data, strings_size, self.code.data, code_size
        )

    def __deinit__(deinit self):
        _ = external_call["close", c_int](self.descriptor)


def string_view(unit: Unit, offset: Int) raises -> Sequence:
    var size = Int(unit.decoder.unit.string_table_size)
    if offset < 0 or offset >= size:
        raise Error("string table offset is out of range")

    var data = unit.strings.data.unsafe_offset(offset)
    var end = external_call["memchr", UInt](data, c_int(0), size - offset)
    if not end:
        raise Error("string is not NUL-terminated")

    return Sequence(data, UInt32(Int(end) - Int(data)), 0)


def load_i32(data: DisasmBytePointer, offset: Int) -> Int:
    # The supported platform is x86_64-LE
    return Int(data.unsafe_offset(offset).unsafe_bitcast[Int32]()[])


def validate_symbols(
    unit: Unit, boundaries: OffsetBitset, directory: String
) raises:
    var fd = unit.descriptor

    var imports = TableReader(
        fd, unit.imports_start, 4 * unit.imports_count, "import"
    )
    for index in range(unit.imports_count):
        var offset = imports.read_i32()
        _ = string_view(unit, offset)
    _ = imports^

    # Symbol views use the same bounded external aggregation as instructions.
    var names = Counter(1024 * 1024, directory)
    var publics = TableReader(
        fd, unit.publics_start, 9 * unit.publics_count, "public"
    )

    for index in range(unit.publics_count):
        var symbol = publics.public_symbol()
        var name = string_view(unit, symbol.name)
        var offset = symbol.offset
        var flag = symbol.flag

        if flag > 1:
            raise Error("invalid public symbol flag")

        if flag == 1:
            if offset < 0 or offset >= unit.globals_count:
                raise Error("public global index is out of range")
        else:
            if offset < 0 or offset >= unit.decoder.code_size:
                raise Error("public function offset is out of range")

            if offset not in boundaries:
                raise Error("public target is not an instruction boundary")

            unit.decoder.decode(offset)

            var kind = unit.decoder.properties(
                Int(unit.decoder.decoded[].opcode)
            ).entry_kind
            if kind != ENTRY_BEGIN and kind != ENTRY_BEGIN_CLOSURE:
                raise Error("public target does not point to a function entry")

        name.split = UInt32(flag)
        names.add(name)

    names.validate_unique()


def open_unit(path: String) raises -> Unit:
    var fd = external_call["open", c_int](path.unsafe_ptr(), c_int(0))
    if fd < 0:
        raise Error(path + ": cannot open bytecode file")

    try:
        return Unit(fd)
    except error:
        _ = external_call["close", c_int](fd)
        raise error
