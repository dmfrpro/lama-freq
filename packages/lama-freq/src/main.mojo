import std.sys as sys

from analysis import analyze
from argmojo import Argument, Command

comptime MIB = 1024 * 1024


def usage_line(program: String) -> String:
    return (
        program
        + " [--root-zero | --public-only] [--stats] [--memory-limit-mib N] [--temp-dir DIR] file.bc"
    )


def make_command(program: String) raises -> Command:
    var app = Command(program, "Count reachable Lama bytecode sequences")
    app.usage(usage_line(program))
    app.disable_default_completions()

    app.add_argument(
        Argument("input", help="Lama bytecode file").positional().required()
    )
    app.add_argument(
        Argument("root-zero", help="Also use bytecode offset zero as a root")
        .long["root-zero"]()
        .flag()
    )
    app.add_argument(
        Argument("public-only", help="Use only public function roots")
        .long["public-only"]()
        .flag()
    )
    app.add_argument(
        Argument("stats", help="Print analyzer statistics to stderr")
        .long["stats"]()
        .flag()
    )
    app.add_argument(
        Argument("memory-limit-mib", help="In-memory counter budget in MiB")
        .long["memory-limit-mib"]()
        .value_name["N"]()
        .allow_hyphen_values()
        .range[1, 4096]()
        .default["1024"]()
    )
    app.add_argument(
        Argument("temp-dir", help="Directory for external sorting runs")
        .long["temp-dir"]()
        .value_name["DIR"]()
        .allow_hyphen_values()
        .default["/tmp"]()
    )

    return app^


def resolve_root_zero(arguments: List[String]) -> Bool:
    var root_zero = False
    var index = 1

    while index < len(arguments):
        var argument = arguments[index]

        if argument == "--":
            break

        if argument == "--root-zero":
            root_zero = True
        elif argument == "--public-only":
            root_zero = False
        elif argument == "--memory-limit-mib" or argument == "--temp-dir":
            index += 1

        index += 1

    return root_zero


def copy_arguments() -> List[String]:
    var raw = sys.argv()
    var arguments = List[String](capacity=len(raw))

    for argument in raw:
        arguments.append(String(argument))

    return arguments^


def run() raises:
    var arguments = copy_arguments()
    var program = arguments[0] if len(arguments) != 0 else "lama-freq"

    if len(arguments) == 1:
        print("Syntax: " + usage_line(program), file=sys.stderr)
        sys.exit(1)

    var app = make_command(program)
    var parsed = app.parse_arguments(arguments)

    analyze(
        parsed.get_string("input"),
        parsed.get_int("memory-limit-mib") * MIB,
        parsed.get_string("temp-dir"),
        parsed.get_flag("stats"),
        resolve_root_zero(arguments),
    )


def main():
    try:
        run()
    except error:
        print(String(error), file=sys.stderr)
        sys.exit(1)
