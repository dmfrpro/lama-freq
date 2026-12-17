#include "diagnostic.h"

#include "verifier.h"

#include <string.h>

static char failure[256];
static size_t failure_size;

static void failure_append(const char *text)
{
	size_t size = strlen(text);
	size_t available = sizeof(failure) - 1 - failure_size;

	if (size > available)
		size = available;

	memcpy(failure + failure_size, text, size);
	failure_size += size;
	failure[failure_size] = 0;
}

static void failure_number(size_t value)
{
	char buffer[32];
	size_t position = sizeof(buffer);

	do {
		buffer[--position] = (char)('0' + value % 10);
		value /= 10;
	} while (value);

	size_t size = sizeof(buffer) - position;
	size_t available = sizeof(failure) - 1 - failure_size;

	if (size > available)
		size = available;

	memcpy(failure + failure_size, buffer + position, size);
	failure_size += size;
	failure[failure_size] = 0;
}

void verifier_diagnostic_reset(void)
{
	failure_size = 0;
	failure[0] = 0;
}

bool verifier_fail(const char *message)
{
	verifier_diagnostic_reset();
	failure_append(message);

	return false;
}

bool verifier_fail_at(const char *message, const char *where, size_t offset)
{
	verifier_diagnostic_reset();
	failure_append(message);
	failure_append(where);
	failure_number(offset);

	return false;
}

const char *lama_verification_error(void)
{
	return failure;
}
