from std.ffi import c_int, external_call
from std.hashlib import Hasher
from std.memory import Pointer

from disasm import DisasmBytePointer, Disassembler
from output import OutputStream


@fieldwise_init
struct Sequence(Equatable, Hashable, ImplicitlyCopyable):
    var data: DisasmBytePointer
    var size: UInt32
    var split: UInt32  # zero for a unigram, otherwise length of the first instruction

    def __hash__[H: Hasher](self, mut hasher: H):
        hasher.update(self.split)
        hasher.update(hash(self.data.unsafe_mut_cast[False](), Int(self.size)))

    def __eq__(self, other: Self) -> Bool:
        return (
            self.split == other.split
            and self.size == other.size
            and external_call["memcmp", c_int](
                self.data, other.data, Int(self.size)
            )
            == 0
        )

    def precedes(self, other: Self) -> Bool:
        if self.split != other.split:
            # Preserve the encoded-key tie break (little-endian split length).
            if self.split == 0 or other.split == 0:
                return self.split == 0

            return (
                external_call["memcmp", c_int](
                    Pointer(to=self.split), Pointer(to=other.split), 4
                )
                < 0
            )

        var cmp = external_call["memcmp", c_int](
            self.data, other.data, Int(min(self.size, other.size))
        )

        return cmp < 0 or (cmp == 0 and self.size < other.size)


@fieldwise_init
struct Record[by_frequency: Bool](Comparable, ImplicitlyCopyable):
    var key: Sequence
    var count: Int

    def __lt__(self, other: Self) -> Bool:
        comptime if Self.by_frequency:
            if self.count != other.count:
                return self.count > other.count

        return self.key.precedes(other.key)

    def write(self, decoder: Disassembler, stream: OutputStream) raises:
        var offset = Int(self.key.data) - Int(decoder.unit.code)

        stream.write(String(self.count) + "\t")
        decoder.write(offset, stream)

        if self.key.split:
            stream.write(" ; ")
            decoder.write(offset + Int(self.key.split), stream)

        stream.write("\n")
