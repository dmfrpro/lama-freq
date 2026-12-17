#include "verifier.h"

#include "cfg.h"
#include "diagnostic.h"
#include "unit.h"

#include <stddef.h>

int lama_verify(void *image, size_t image_size, lama_verification_stats *stats)
{
	unit u;
	size_t instruction_count;

	verifier_diagnostic_reset();
	workspace_init();

	if (!unit_open(&u, image, image_size))
		goto out;

	if (!unit_scan_code(&u, &instruction_count) ||
	    !unit_validate_symbols(&u) ||
	    !cfg_verify(&u, instruction_count, stats)) {
		unit_close(&u);
		goto out;
	}

	unit_close(&u);
	workspace_close();

	return 0;

out:
	workspace_close();

	return 1;
}
