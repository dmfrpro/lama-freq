#ifndef LAMA_UNIT_H
#define LAMA_UNIT_H

#include <disasm.h>

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#define MAX_SECTION_BYTES 0x7FFFFFFF

typedef struct {
	bytecode bc;
	decoded_instruction decoded;
	uint8_t *image;
	size_t code_offset;
	int32_t globals_count;
	int32_t imports_count;
	int32_t publics_count;
	size_t imports_offset;
	size_t publics_offset;
	uint64_t *boundary_bits;
	size_t boundary_words;
	size_t function_count;
	size_t cfg_words;
	size_t cfg_targets;
} unit;

typedef struct {
	const uint8_t *data;
	uint32_t size;
	uint32_t split;
} sequence;

static inline int32_t unit_read_i32(const uint8_t *data)
{
	int32_t value;

	memcpy(&value, data, sizeof(value));

	return value;
}

void workspace_init(void);

void workspace_close(void);

bool workspace_alloc(void **root, size_t size);

void workspace_free(void **root);

bool unit_open(unit *u, void *image, size_t image_size);

void unit_close(unit *u);

bool unit_decode(unit *u, int32_t offset);

bool unit_string_view(unit *u, int64_t offset, sequence *result);

bool unit_scan_code(unit *u, size_t *instruction_count);

bool unit_is_boundary(const unit *u, int32_t offset);

bool unit_validate_symbols(unit *u);

#endif
