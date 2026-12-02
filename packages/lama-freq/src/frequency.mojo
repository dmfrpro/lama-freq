from disasm import Disassembler
from external import Runs
from output import OutputStream
from sequence import Record, Sequence


comptime MAX_KEYS = 1 << 20


struct Counter(Movable):
    var counts: Dict[Sequence, Int]
    var limit: Int
    var runs: Runs[False]

    def __init__(out self, budget: Int, directory: String):
        self.counts = Dict[Sequence, Int]()
        # Leave room for dictionary growth, sort records and merge buffers
        self.limit = min(MAX_KEYS, budget // 256)
        self.runs = Runs[False](directory)

    def rows[F: Bool](self) -> List[Record[F]]:
        var result = List[Record[F]](capacity=len(self.counts))

        for item in self.counts.items():
            result.append({item.key, item.value})

        return result^

    def spill(mut self) raises:
        var rows = self.rows[False]()
        self.runs.spill(rows)
        self.counts.clear()

    def add(mut self, key: Sequence) raises:
        if len(self.counts) == self.limit and key not in self.counts:
            self.spill()

        ref count = self.counts.setdefault(key, 0)
        count += 1

    def validate_unique(mut self) raises:
        if not self.runs.batches:
            for item in self.counts.items():
                if item.value > 1:
                    raise Error("duplicate public symbol")
            return

        self.spill()

        var totals = self.runs.finish()
        var row = totals.read()

        while row:
            if row.value().count > 1:
                raise Error("duplicate public symbol")
            row = totals.read()

    def render(mut self, decoder: Disassembler, stream: OutputStream) raises:
        if not self.runs.batches:
            var rows = self.rows[True]()
            sort(rows)

            for row in rows:
                row.write(decoder, stream)
            return

        self.spill()

        var totals = self.runs.finish()
        var frequencies = Runs[True](self.runs.directory)

        var rows = List[Record[True]](capacity=self.limit)
        var row = totals.read()

        while row:
            rows.append({row.value().key, row.value().count})

            if len(rows) == self.limit:
                frequencies.spill(rows)
            row = totals.read()

        frequencies.spill(rows)

        var sorted_run = frequencies.finish()
        var next = sorted_run.read()

        while next:
            next.value().write(decoder, stream)
            next = sorted_run.read()
