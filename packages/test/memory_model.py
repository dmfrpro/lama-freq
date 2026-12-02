"""Analyzer theoretical limits and an empirical whole-process address-space budget."""

import os
import struct
from pathlib import Path

CODE_SIZE = (1 << 31) - 1
MIB = 1 << 20
GIB = 1 << 30
RUNTIME_ADDRESS_SPACE_RESERVE = 3 * GIB


def bitset_bytes(size):
    return 8 * ((size + 63) // 64)


def cfg_bound(code_size):
    branches = code_size // 5
    rank_checkpoints = 4 * ((code_size + 63) // 64)
    target_growth = 16 * branches
    label_storage = rank_checkpoints + 8 * (branches + 1)
    return 2 * bitset_bytes(code_size) + max(target_growth, label_storage)


def limits(path):
    path = Path(path)
    _, strings_size, _, imports, publics = header(path)
    code_start = 24 + strings_size + 4 * imports + 9 * publics
    code_size = path.stat().st_size - code_start
    page = os.sysconf("SC_PAGE_SIZE")
    round_page = lambda value: (value + page - 1) // page * page
    assert 0 < code_size <= CODE_SIZE and 0 <= strings_size <= CODE_SIZE
    cfg_limit = cfg_bound(code_size)
    reachability_limit = 4 * code_size
    sections = round_page(24 + strings_size) + round_page(code_start % page + code_size)
    bitsets = 3 * round_page(bitset_bytes(code_size))
    owned = sections + max(cfg_limit, reachability_limit) + bitsets + (512 + 8) * MIB
    process = owned + RUNTIME_ADDRESS_SPACE_RESERVE
    assert cfg_bound(CODE_SIZE) < 4 * CODE_SIZE
    assert owned < 14 * GIB and process < 17 * GIB
    return {
        "owned_bound_bytes": owned,
        "process_bound_bytes": process,
        "cfg_bytes": cfg_limit,
        "reachability_bytes": reachability_limit,
        "code_size": code_size,
    }


def process_bound(path):
    return limits(path)["process_bound_bytes"]


def calculate(path, cfg_bytes, reachability_bytes, code_instructions):
    result = limits(path)
    code_size = result.pop("code_size")
    assert 1 <= code_instructions <= code_size
    assert 0 <= cfg_bytes <= cfg_bound(code_size)
    assert reachability_bytes == 4 * code_instructions
    return result


def header(path):
    with path.open("rb") as stream:
        return struct.unpack_from("<5i", stream.read(24), 4)
