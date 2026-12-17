#ifndef LAMA_VERIFIER_H
#define LAMA_VERIFIER_H

#include <stddef.h>
#include <stdint.h>

typedef struct {
	size_t functions;
	size_t max_operand_depth;
	size_t instructions;
	size_t cfg_bytes;
} lama_verification_stats;

int lama_verify(void *image, size_t image_size, lama_verification_stats *stats);

const char *lama_verification_error(void);

#endif
