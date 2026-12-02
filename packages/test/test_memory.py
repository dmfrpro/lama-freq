import pytest

from helpers import statistics
from memory_model import (
    calculate,
    cfg_bound,
    GIB,
    RUNTIME_ADDRESS_SPACE_RESERVE,
)
from stress_units import (
    make_deferred_joins,
    write_cfg_limit,
    write_dense_linear,
    write_near_zero,
    write_repeated_calls,
    write_repeated_closures,
    write_shuffled_cfg,
)


@pytest.mark.parametrize(
    "builder,size",
    [
        (write_dense_linear, 37),
        (write_near_zero, 37),
        (write_repeated_calls, 57),
        (write_repeated_closures, 57),
        (write_shuffled_cfg, 1007),
    ],
)
def test_scaled_benchmark_memory(run_file_analyzer, tmp_path, builder, size):
    path = tmp_path / "input.bc"
    builder(path, size)
    result, _ = run_file_analyzer(path, "--root-zero", "--stats")
    stats = statistics(result.stderr)
    model = calculate(
        path,
        stats["CFG mapping peak bytes"],
        stats["reachability mapping bytes"],
        stats["code instructions"],
    )
    assert model["owned_bound_bytes"] < 14 * GIB
    assert (
        model["process_bound_bytes"] - model["owned_bound_bytes"]
        == RUNTIME_ADDRESS_SPACE_RESERVE
    )


def test_theoretical_limit_is_shape_independent(run_file_analyzer, tmp_path):
    models = []
    for name, builder in (
        ("dense", write_dense_linear),
        ("shuffled", write_shuffled_cfg),
    ):
        path = tmp_path / f"{name}.bc"
        builder(path, 1027)
        result, _ = run_file_analyzer(path, "--root-zero", "--stats")
        stats = statistics(result.stderr)
        models.append(
            calculate(
                path,
                stats["CFG mapping peak bytes"],
                stats["reachability mapping bytes"],
                stats["code instructions"],
            )
        )
    assert models[0] == models[1]


@pytest.mark.parametrize("size", [21, 4095, (1 << 20) - 1])
def test_cfg_limit_scaled(run_file_analyzer, tmp_path, size):
    path = tmp_path / "limit.bc"
    pairs = write_cfg_limit(path, size, strings_size=size)
    result, output = run_file_analyzer(path, "--root-zero", "--stats")
    stats = statistics(result.stderr)
    assert path.stat().st_size == 28 + 2 * size
    assert stats["CFG mapping peak bytes"] == 0
    assert stats["code instructions"] == 2 * pairs + 5
    assert stats["reachability mapping bytes"] == 4 * stats["code instructions"]
    assert stats["reachable instructions"] == 2 * pairs + 4
    assert stats["bigram occurrences"] == 2 * pairs + 3
    assert len(output.read_text().splitlines()) <= 14
    model = calculate(
        path,
        stats["CFG mapping peak bytes"],
        stats["reachability mapping bytes"],
        stats["code instructions"],
    )
    assert model["owned_bound_bytes"] < 14 * GIB
    assert (
        model["process_bound_bytes"] - model["owned_bound_bytes"]
        == RUNTIME_ADDRESS_SPACE_RESERVE
    )


def test_many_label_memory(run_file_analyzer, tmp_path):
    path = tmp_path / "labels.bc"
    labels = make_deferred_joins(path, count=4096)
    result, _ = run_file_analyzer(path, "--root-zero", "--stats")
    stats = statistics(result.stderr)
    code_size = path.stat().st_size - 38
    assert stats["jump labels"] == labels
    assert stats["CFG mapping peak bytes"] <= cfg_bound(code_size)
    assert stats["CFG mapping peak bytes"] < 8 * (code_size - 1)
    model = calculate(
        path,
        stats["CFG mapping peak bytes"],
        stats["reachability mapping bytes"],
        stats["code instructions"],
    )
    assert model["owned_bound_bytes"] < 14 * GIB
    assert (
        model["process_bound_bytes"] - model["owned_bound_bytes"]
        == RUNTIME_ADDRESS_SPACE_RESERVE
    )
