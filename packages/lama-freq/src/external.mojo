from std.ffi import c_int, c_size_t, external_call
from std.memory import Pointer
from std.sys import size_of
from std.sys._libc import fclose, fdopen

from output import CFileHandle
from sequence import Record


struct Run[by_frequency: Bool](Movable):
    var file: CFileHandle

    def __init__(out self, directory: String) raises:
        var path = directory + "/lama-freq-XXXXXX"
        var fd = external_call["mkstemp", c_int](path.unsafe_ptr())

        if fd < 0:
            raise Error("cannot create sorting run in " + directory)

        if external_call["unlink", c_int](path.unsafe_ptr()) != 0:
            _ = external_call["close", c_int](fd)
            raise Error("cannot unlink sorting run")

        var file = fdopen(fd, "w+b".as_c_string_slice().unsafe_ptr())
        if not file:
            _ = external_call["close", c_int](fd)
            raise Error("cannot open sorting run")

        self.file = file.value()

    def __deinit__(deinit self):
        _ = fclose(self.file)

    def rewind(self) raises:
        if external_call["fseek", c_int](self.file, Int(0), c_int(0)) != 0:
            raise Error("cannot rewind sorting run")

    # Runs contain process-local views. The input mapping outlives every run.
    def write(self, row: Record[Self.by_frequency]) raises:
        var size = c_size_t(size_of[type_of(row)]())

        if (
            external_call["fwrite", c_size_t](
                Pointer(to=row).unsafe_bitcast[UInt8](),
                c_size_t(1),
                size,
                self.file,
            )
            != size
        ):
            raise Error("cannot write sorting run")

    def read(self) raises -> Optional[Record[Self.by_frequency]]:
        # fread fills the entire fixed-size record before its fields are used
        var row = Record[Self.by_frequency](
            {{unsafe_from_address = 1}, 0, 0}, 0
        )
        var size = c_size_t(size_of[type_of(row)]())

        var n = external_call["fread", c_size_t](
            Pointer(to=row).unsafe_bitcast[UInt8](),
            c_size_t(1),
            size,
            self.file,
        )

        if n == size:
            return row

        if n == 0 and external_call["feof", c_int](self.file):
            return None

        raise Error("cannot read sorting run")


def merge[
    F: Bool
](left: Run[F], right: Run[F], directory: String) raises -> Run[F]:
    var out_run = Run[F](directory)
    var a = left.read()
    var b = right.read()

    while a or b:
        comptime if not F:
            if a and b and a.value().key == b.value().key:
                out_run.write(
                    {a.value().key, a.value().count + b.value().count}
                )
                a = left.read()
                b = right.read()
                continue

        if a and (not b or a.value() < b.value()):
            out_run.write(a.value())
            a = left.read()
        else:
            out_run.write(b.value())
            b = right.read()

    out_run.rewind()

    return out_run^


struct Runs[by_frequency: Bool](Movable):
    comptime File = Run[Self.by_frequency]
    var directory: String
    # Level k holds one sorted run containing 2**k input batches
    var levels: List[Optional[Self.File]]
    var batches: Int

    def __init__(out self, directory: String):
        self.directory = directory
        self.levels = List[Optional[Self.File]]()
        self.batches = 0

    def spill(mut self, mut rows: List[Record[Self.by_frequency]]) raises:
        if not len(rows):
            return

        sort(rows)

        var run = Self.File(self.directory)
        for row in rows:
            run.write(row)
        run.rewind()
        rows.clear()

        self.batches += 1

        for level in range(len(self.levels)):
            if not self.levels[level]:
                self.levels[level] = run^
                return

            run = merge(self.levels[level].value(), run, self.directory)
            self.levels[level] = None

        self.levels.append(Optional[Self.File](run^))

    def finish(mut self) raises -> Self.File:
        var last = self.levels.pop()
        var result = last.take()

        for i in range(len(self.levels)):
            ref level = self.levels[i]
            if level:
                result = merge(result, level.value(), self.directory)

        self.levels.clear()

        return result^
