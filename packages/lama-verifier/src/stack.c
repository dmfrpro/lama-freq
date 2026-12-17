#include "stack.h"

#include "diagnostic.h"

#include <opcodes.h>

#include <stdint.h>

bool stack_effect(const instruction_properties *effect, const int32_t *operands,
		  int32_t depth, int32_t offset, int32_t *next)
{
	if (effect->stack_rule == STACK_RESET) {
		*next = 0;

		return true;
	}

	if (effect->stack_rule == STACK_EXACT_ONE) {
		if (depth != 1) {
			return verifier_fail_at(
				"instruction requires stack depth 1",
				" at bytecode offset ", (size_t)offset);
		}

		*next = depth;

		return true;
	}

	int64_t pops = effect->pops;

	if (effect->pop_operand >= 0)
		pops += operands[(uint8_t)effect->pop_operand];

	if (depth < pops) {
		return verifier_fail_at("operand stack underflow",
					" at bytecode offset ", (size_t)offset);
	}

	int64_t result = depth - pops + effect->pushes;

	if (result > MAX_STACK_DEPTH) {
		return verifier_fail_at("operand stack depth exceeds 65535",
					" at bytecode offset ", (size_t)offset);
	}

	*next = (int32_t)result;

	return true;
}

bool stack_peak(const decoded_instruction *instruction, int32_t depth,
		int32_t next, int32_t *peak)
{
	int64_t result = depth > next ? depth : next;
	int64_t temporary = 0;

	if (instruction->opcode == OP_SEXP)
		temporary = 1;
	else if (instruction->opcode == OP_CLOSURE)
		temporary = (int64_t)instruction->operands[1] + 2;
	else if (instruction->opcode == OP_LDA_CLO)
		temporary = 3;

	if ((int64_t)depth + temporary > result)
		result = (int64_t)depth + temporary;

	if (result > MAX_STACK_DEPTH) {
		return verifier_fail_at("operand stack depth exceeds 65535",
					" at bytecode offset ",
					instruction->start);
	}

	*peak = (int32_t)result;

	return true;
}
