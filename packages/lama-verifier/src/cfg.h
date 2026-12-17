#ifndef LAMA_CFG_H
#define LAMA_CFG_H

#include "unit.h"
#include "verifier.h"

#include <stdbool.h>
#include <stddef.h>

bool cfg_verify(unit *u, size_t instruction_count,
		lama_verification_stats *stats);

#endif
