#ifndef LAMA_STACK_H
#define LAMA_STACK_H

#include <disasm.h>

#include <stdbool.h>
#include <stdint.h>

#define MAX_STACK_DEPTH 0xFFFF

bool stack_effect(const instruction_properties *effect, const int32_t *operands,
		  int32_t depth, int32_t offset, int32_t *next);

bool stack_peak(const decoded_instruction *instruction, int32_t depth,
		int32_t next, int32_t *peak);

#endif
