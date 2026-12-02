from std.ffi import c_char, c_size_t, external_call
from std.memory import Pointer
from std.sys._libc import fflush

comptime CFileHandle = Pointer[NoneType, MutUntrackedOrigin]


struct OutputStream(ImplicitlyCopyable):
    var handle: CFileHandle

    def __init__(out self) raises:
        var symbol = String("stdout")

        var address = external_call[
            "dlsym",
            CFileHandle,
            Optional[CFileHandle],
            Pointer[c_char, ImmUntrackedOrigin],
        ](
            Optional[CFileHandle](),
            symbol.unsafe_ptr()
            .unsafe_bitcast[c_char]()
            .unsafe_origin_cast[ImmUntrackedOrigin](),
        )

        if Int(address) == 0:
            raise Error("cannot open analyzer output stream")

        self.handle = address.unsafe_bitcast[CFileHandle]()[]

    def write(self, text: String) raises:
        self.write_bytes(
            text.unsafe_ptr().unsafe_origin_cast[ImmUntrackedOrigin](),
            text.byte_length(),
        )

    def write_bytes(
        self, data: Pointer[UInt8, ImmUntrackedOrigin], size: Int
    ) raises:
        if external_call["fwrite", c_size_t](
            data, c_size_t(1), c_size_t(size), self.handle
        ) != c_size_t(size):
            raise Error("cannot write analyzer output")

    def flush(self) raises:
        if fflush(self.handle) != 0:
            raise Error("cannot flush analyzer output")
