#ifndef LAMA_DIAGNOSTIC_H
#define LAMA_DIAGNOSTIC_H

#include <stdbool.h>
#include <stddef.h>

void verifier_diagnostic_reset(void);

bool verifier_fail(const char *message);

bool verifier_fail_at(const char *message, const char *where, size_t offset);

#endif
