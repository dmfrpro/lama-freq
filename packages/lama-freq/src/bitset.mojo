from std.sys import size_of


struct OffsetBitset(Movable):
    var words: List[UInt64]
    var count: Int

    def __init__(out self, size: Int):
        self.words = List[UInt64](length=(size + 63) // 64, fill=0)
        self.count = 0

    def __contains__(self, offset: Int) -> Bool:
        return (
            self.words[offset >> 6] & (UInt64(1) << UInt64(offset & 63))
        ) != 0

    def allocation_bytes(self) -> Int:
        return self.words.capacity() * size_of[UInt64]()

    def add(mut self, offset: Int) -> Bool:
        if offset in self:
            return False

        self.words[offset >> 6] |= UInt64(1) << UInt64(offset & 63)
        self.count += 1

        return True
