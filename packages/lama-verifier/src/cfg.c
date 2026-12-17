#include "cfg.h"

#include "diagnostic.h"
#include "stack.h"

#include <stdbool.h>
#include <stdint.h>
#include <string.h>

typedef struct {
	uint32_t start;
	uint32_t depth;
} function_annotation;

typedef struct {
	uint64_t *seen_bits;
	uint64_t *label_bits;
	uint32_t *label_ranks;
	uint32_t *label_depths;
	uint32_t *offset_scratch;
	function_annotation *annotations;
	size_t bytes;
} cfg_workspace;

static bool bit_contains(const uint64_t *words, int32_t offset)
{
	return (words[(uint32_t)offset >> 6] &
		(UINT64_C(1) << ((uint32_t)offset & 63))) != 0;
}

static bool bit_add(uint64_t *words, int32_t offset)
{
	uint64_t *word = &words[(uint32_t)offset >> 6];
	uint64_t mask = UINT64_C(1) << ((uint32_t)offset & 63);

	if (*word & mask)
		return false;

	*word |= mask;

	return true;
}

static bool validate_variable(unit *u, const decoded_instruction *entry,
			      int kind, int32_t value)
{
	if (kind == DISASM_OPERAND_GLOBAL) {
		if (value < 0) {
			sequence name;

			return unit_string_view(u, -(int64_t)value - 1, &name);
		}

		if (value >= u->globals_count)
			return verifier_fail("global index is out of range");

		return true;
	}

	int32_t bound = entry->operands[1];

	if (kind == DISASM_OPERAND_ARGUMENT) {
		bound = entry->operands[0];
	} else if (kind == DISASM_OPERAND_CAPTURE) {
		bound = 0;

		if (disasm_properties(entry->opcode)->entry_kind ==
		    ENTRY_BEGIN_CLOSURE) {
			bound = entry->operands[2];
		}
	}

	if (value < 0 || value >= bound)
		return verifier_fail("variable index is out of range");

	return true;
}

static bool validate_operands(unit *u, const decoded_instruction *entry,
			      const decoded_instruction *instruction)
{
	for (size_t index = 0; index < instruction->operand_count; index++) {
		int kind = instruction->operand_kinds[index];
		int32_t value = instruction->operands[index];

		if (kind >= DISASM_OPERAND_GLOBAL &&
		    kind <= DISASM_OPERAND_CAPTURE) {
			if (!validate_variable(u, entry, kind, value))
				return false;
		} else if (kind == DISASM_OPERAND_CALLABLE) {
			if (value < 0) {
				sequence name;

				if (!unit_string_view(u, -(int64_t)value - 1,
						      &name)) {
					return false;
				}

				continue;
			}

			if ((size_t)value >= u->bc.code_size ||
			    !unit_is_boundary(u, value)) {
				return verifier_fail(
					"function target is not an instruction boundary");
			}

			if (!unit_decode(u, value))
				return false;

			decoded_instruction target = u->decoded;
			instruction_entry_kind target_kind =
				disasm_properties(target.opcode)->entry_kind;
			bool closure =
				disasm_properties(instruction->opcode)->flow ==
				FLOW_CLOSURE;

			if (target_kind != ENTRY_BEGIN &&
			    (!closure || target_kind != ENTRY_BEGIN_CLOSURE)) {
				return verifier_fail(
					"CALL/CLOSURE target does not point to a function entry");
			}

			if (!closure &&
			    instruction->operands[1] != target.operands[0]) {
				return verifier_fail_at(
					"CALL argument count does not match target argument count",
					" at bytecode offset ",
					instruction->start);
			}

			if (closure && target_kind == ENTRY_BEGIN_CLOSURE &&
			    instruction->capture_count !=
				    (size_t)target.operands[2]) {
				return verifier_fail_at(
					"CLOSURE capture count does not match target capture count",
					" at bytecode offset ",
					instruction->start);
			}
		}
	}

	for (size_t index = 0; index < instruction->capture_count; index++) {
		size_t position = instruction->capture_offset + 5 * index;
		int kind = u->bc.code[position];
		int32_t value = unit_read_i32(u->bc.code + position + 1);

		if (!validate_variable(u, entry, DISASM_OPERAND_GLOBAL + kind,
				       value)) {
			return false;
		}
	}

	return true;
}

typedef struct {
	cfg_workspace *workspace;
	int32_t start;
	int32_t end;
	size_t words;
	size_t count;
	size_t work_size;
	int32_t peak;
} label_state;

static size_t label_rank(const label_state *state, int32_t offset)
{
	uint32_t local = (uint32_t)(offset - state->start);
	size_t word = local >> 6;
	unsigned bit = local & 63;
	uint64_t below = (UINT64_C(1) << bit) - 1;

	return state->workspace->label_ranks[word] +
	       (size_t)__builtin_popcountll(
		       state->workspace->label_bits[word] & below);
}

static bool state_check(const label_state *state, int32_t offset)
{
	if (offset < state->start || offset >= state->end) {
		return verifier_fail(
			"fallthrough reaches another function or EOF inside a function body");
	}

	return true;
}

static bool state_record(label_state *state, int32_t offset, int32_t depth,
			 bool *recorded)
{
	if (!state_check(state, offset))
		return false;

	size_t index = label_rank(state, offset);
	uint32_t encoded = (uint32_t)depth + 1;
	uint32_t old = state->workspace->label_depths[index];

	if (old) {
		if (old != encoded) {
			return verifier_fail_at("stack depth mismatch",
						" at bytecode offset ",
						(size_t)offset);
		}

		*recorded = false;

		return true;
	}

	state->workspace->label_depths[index] = encoded;
	*recorded = true;

	return true;
}

static bool state_schedule(label_state *state, int32_t offset, int32_t depth)
{
	bool recorded;

	if (!state_record(state, offset, depth, &recorded))
		return false;

	if (recorded)
		state->workspace->offset_scratch[state->work_size++] =
			(uint32_t)offset;

	return true;
}

static int32_t state_depth(const label_state *state, int32_t offset)
{
	return (int32_t)state->workspace
			->label_depths[label_rank(state, offset)] -
	       1;
}

static bool walk(unit *u, label_state *state, int32_t offset, int32_t depth)
{
	int32_t current = offset;
	int32_t current_depth = depth;

	for (;;) {
		if (!state_check(state, current))
			return false;

		if (bit_contains(state->workspace->label_bits,
				 current - state->start)) {
			bool recorded;

			if (!state_record(state, current, current_depth,
					  &recorded)) {
				return false;
			}
		}

		if (!bit_add(state->workspace->seen_bits, current))
			return true;

		if (!unit_decode(u, current))
			return false;

		const instruction_properties *effect =
			disasm_properties(u->decoded.opcode);
		int32_t next;

		if (!stack_effect(effect, u->decoded.operands, current_depth,
				  current, &next)) {
			return false;
		}

		int32_t peak;

		if (!stack_peak(&u->decoded, current_depth, next, &peak))
			return false;

		if (peak > state->peak)
			state->peak = peak;

		if (effect->flow == FLOW_JUMP ||
		    effect->flow == FLOW_CONDITIONAL) {
			int32_t target =
				u->decoded.operands[(uint8_t)effect
							    ->target_operand];

			if (!state_schedule(state, target, next))
				return false;
		}

		if (effect->flow == FLOW_JUMP || effect->flow == FLOW_STOP)
			return true;

		current = (int32_t)u->decoded.next;
		current_depth = next;
	}
}

typedef struct {
	int32_t end;
	int32_t peak;
} body_result;

static bool function_body(unit *u, cfg_workspace *workspace, int32_t start,
			  body_result *result)
{
	decoded_instruction entry = u->decoded;

	if (entry.operands[1] > MAX_STACK_DEPTH) {
		return verifier_fail_at(
			"BEGIN local count exceeds 16 bits or contains metadata",
			" at bytecode offset ", (size_t)start);
	}

	size_t target_count = 0;
	int32_t linear_depth = 0;
	int32_t linear_peak = 0;
	bool linear_active = true;
	int32_t offset = start;

	while ((size_t)offset < u->bc.code_size) {
		if (!unit_decode(u, offset))
			return false;

		decoded_instruction instruction = u->decoded;
		const instruction_properties *effect =
			disasm_properties(instruction.opcode);

		if (offset != start &&
		    (effect->entry_kind == ENTRY_BEGIN ||
		     effect->entry_kind == ENTRY_BEGIN_CLOSURE ||
		     effect->entry_kind == ENTRY_EOF)) {
			break;
		}

		if (!validate_operands(u, &entry, &instruction))
			return false;

		if (effect->flow == FLOW_JUMP ||
		    effect->flow == FLOW_CONDITIONAL) {
			int32_t target =
				instruction.operands[(uint8_t)effect
							     ->target_operand];

			if (!unit_is_boundary(u, target)) {
				return verifier_fail(
					"instruction overlaps another instruction: target is not an instruction boundary");
			}

			if (target == start) {
				return verifier_fail(
					"jump target points to a function entry");
			}

			if (target < start)
				return verifier_fail(
					"jump target is outside function body");

			workspace->offset_scratch[target_count++] = (uint32_t)target;
		}

		if (linear_active) {
			int32_t next;

			if (!stack_effect(effect, instruction.operands,
					  linear_depth, offset, &next)) {
				return false;
			}

			int32_t peak;

			if (!stack_peak(&instruction, linear_depth, next,
					&peak))
				return false;

			if (peak > linear_peak)
				linear_peak = peak;

			linear_depth = next;

			if (effect->flow == FLOW_JUMP ||
			    effect->flow == FLOW_CONDITIONAL ||
			    effect->flow == FLOW_STOP) {
				linear_active = false;
			}
		}

		offset = (int32_t)instruction.next;
	}

	int32_t end = offset;

	if (!target_count) {
		if (linear_active) {
			return verifier_fail(
				"fallthrough reaches another function or EOF inside a function body");
		}

		result->end = end;
		result->peak = linear_peak;

		return true;
	}

	for (size_t index = 0; index < target_count; index++) {
		if ((int32_t)workspace->offset_scratch[index] >= end) {
			return verifier_fail(
				"jump target is outside function body");
		}
	}

	label_state state;

	state.workspace = workspace;
	state.start = start;
	state.end = end;
	state.words = ((size_t)(end - start) + 63) / 64;
	state.count = 1;
	state.work_size = 0;
	state.peak = 0;

	memset(workspace->label_bits, 0,
	       state.words * sizeof(workspace->label_bits[0]));
	bit_add(workspace->label_bits, 0);

	for (size_t index = 0; index < target_count; index++) {
		if (bit_add(workspace->label_bits,
			    (int32_t)workspace->offset_scratch[index] - start)) {
			state.count++;
		}
	}

	uint32_t rank = 0;

	for (size_t index = 0; index < state.words; index++) {
		workspace->label_ranks[index] = rank;
		rank += (uint32_t)__builtin_popcountll(
			workspace->label_bits[index]);
	}

	memset(workspace->label_depths, 0,
	       state.count * sizeof(workspace->label_depths[0]));

	if (!state_schedule(&state, start, 0))
		return false;

	while (state.work_size) {
		int32_t work =
			(int32_t)workspace->offset_scratch[--state.work_size];

		if (!bit_contains(workspace->seen_bits, work)) {
			if (!walk(u, &state, work, state_depth(&state, work)))
				return false;
		}
	}

	result->end = end;
	result->peak = state.peak;

	return true;
}

static bool annotate(unit *u, cfg_workspace *workspace,
		     size_t function_count)
{
	for (size_t index = 0; index < function_count; index++) {
		uint32_t start = workspace->annotations[index].start;

		if (!unit_decode(u, (int32_t)start))
			return false;

		uint32_t packed = (uint32_t)u->decoded.operands[1] |
				  (workspace->annotations[index].depth << 16);

		memcpy(u->image + u->code_offset + start + 5, &packed,
		       sizeof(packed));
	}

	return true;
}

static bool cfg_run(unit *u, cfg_workspace *workspace,
		    size_t instruction_count, lama_verification_stats *stats)
{
	size_t function_count = 0;
	size_t peak_depth = 0;
	int32_t offset = 0;

	while ((size_t)offset < u->bc.code_size) {
		if (!unit_decode(u, offset))
			return false;

		instruction_entry_kind kind =
			disasm_properties(u->decoded.opcode)->entry_kind;

		if (kind == ENTRY_EOF) {
			offset = (int32_t)u->decoded.next;

			continue;
		}

		if (kind != ENTRY_BEGIN && kind != ENTRY_BEGIN_CLOSURE) {
			verifier_fail("instruction is outside a function body");

			return false;
		}

		body_result body = { 0 };

		if (!function_body(u, workspace, offset, &body))
			return false;

		workspace->annotations[function_count].start = (uint32_t)offset;
		workspace->annotations[function_count].depth = (uint32_t)body.peak;
		function_count++;

		if ((size_t)body.peak > peak_depth)
			peak_depth = (size_t)body.peak;

		offset = body.end;
	}

	if (!annotate(u, workspace, function_count))
		return false;

	if (stats) {
		stats->functions = function_count;
		stats->max_operand_depth = peak_depth;
		stats->instructions = instruction_count;
	}

	return true;
}

bool cfg_verify(unit *u, size_t instruction_count,
		lama_verification_stats *stats)
{
	cfg_workspace workspace = { 0 };
	void *storage = NULL;
	size_t seen_words = u->cfg_targets ? (u->bc.code_size + 63) / 64 : 0;
	size_t label_words = u->cfg_targets ? u->cfg_words : 0;
	size_t depth_count = u->cfg_targets ? u->cfg_targets + 1 : 0;
	bool verified;

	workspace.bytes = seen_words * sizeof(*workspace.seen_bits) +
			  label_words * sizeof(*workspace.label_bits) +
			  u->function_count * sizeof(*workspace.annotations) +
			  label_words * sizeof(*workspace.label_ranks) +
			  depth_count * sizeof(*workspace.label_depths) +
			  u->cfg_targets * sizeof(*workspace.offset_scratch);

	if (!workspace_alloc(&storage, workspace.bytes ? workspace.bytes : 1))
		return false;

	workspace.seen_bits = storage;
	workspace.label_bits = workspace.seen_bits + seen_words;
	workspace.annotations = (void *)(workspace.label_bits + label_words);
	workspace.label_ranks =
		(void *)(workspace.annotations + u->function_count);
	workspace.label_depths = workspace.label_ranks + label_words;
	workspace.offset_scratch = workspace.label_depths + depth_count;

	verified = cfg_run(u, &workspace, instruction_count, stats);

	workspace_free(&storage);

	if (verified && stats) {
		stats->cfg_bytes = workspace.bytes +
				   u->boundary_words * sizeof(*u->boundary_bits);
	}

	return verified;
}
