#include "unit.h"

#include "diagnostic.h"

#include <runtime_common.h>
#include <stdint.h>
#include <string.h>

extern size_t __gc_stack_top, __gc_stack_bottom;
extern void *alloc_string(auint len);
extern void __init(void);
extern void __shutdown(void);
extern void push_extra_root(void **root);
extern void pop_extra_root(void **root);

static size_t stack_sentinel;

void workspace_init(void)
{
	__gc_stack_top = (size_t)&stack_sentinel;
	__gc_stack_bottom = (size_t)&stack_sentinel;
	__init();
}

void workspace_close(void)
{
	__shutdown();
}

bool workspace_alloc(void **root, size_t size)
{
	data *object = alloc_string(size);

	if (!object)
		return verifier_fail("cannot allocate verifier workspace");

	*root = object->contents;
	push_extra_root(root);
	memset(*root, 0, size);

	return true;
}

void workspace_free(void **root)
{
	if (!*root)
		return;

	pop_extra_root(root);
	*root = NULL;
}

static bool bit_contains(const unit *u, int32_t offset)
{
	return (u->boundary_bits[(uint32_t)offset >> 6] &
		(UINT64_C(1) << ((uint32_t)offset & 63))) != 0;
}

static bool bit_add(unit *u, int32_t offset)
{
	uint64_t *word = &u->boundary_bits[(uint32_t)offset >> 6];
	uint64_t mask = UINT64_C(1) << ((uint32_t)offset & 63);

	if (*word & mask)
		return false;

	*word |= mask;

	return true;
}

bool unit_is_boundary(const unit *u, int32_t offset)
{
	return bit_contains(u, offset);
}

bool unit_decode(unit *u, int32_t offset)
{
	const uint8_t *cursor = u->bc.code + (size_t)offset;
	disasm_status status = disassemble_one(
		&u->bc, &cursor, NULL, DISASM_STYLE_FREQUENCY, &u->decoded);

	if (status == DISASM_OK)
		return true;

	static const char *const messages[] = {
		"success",
		"invalid decoder argument",
		"truncated instruction",
		"unknown opcode",
		"negative operand count",
		"invalid closure capture kind",
		"string table offset is out of range",
		"string is not NUL-terminated",
		"cannot write disassembly",
	};
	const char *message =
		(unsigned)status < sizeof(messages) / sizeof(messages[0]) ?
			messages[status] :
			"unknown decoder error";

	return verifier_fail_at(message, " at code offset ", (size_t)offset);
}

bool unit_open(unit *u, void *image, size_t image_size)
{
	memset(u, 0, sizeof(*u));

	if (!image)
		return verifier_fail("cannot verify a null bytecode image");

	if (image_size < 24)
		return verifier_fail("short bytecode header");

	const uint8_t *bytes = image;
	int32_t header[6];

	for (size_t index = 0; index < 6; index++)
		header[index] = unit_read_i32(bytes + 4 * index);

	if (header[0] != 0x614D614C)
		return verifier_fail("bad magic, expected LaMa");

	if (header[1] != 1)
		return verifier_fail("unsupported bytecode version");

	for (size_t index = 2; index < 6; index++) {
		if (header[index] < 0) {
			return verifier_fail(
				"negative bytecode section size or count");
		}
	}

	uint64_t strings_size = (uint32_t)header[2];
	uint64_t imports_count = (uint32_t)header[4];
	uint64_t publics_count = (uint32_t)header[5];
	uint64_t imports_offset = 24 + strings_size;
	uint64_t publics_offset = imports_offset + 4 * imports_count;
	uint64_t code_offset = publics_offset + 9 * publics_count;

	if (code_offset >= image_size ||
	    image_size - code_offset > MAX_SECTION_BYTES) {
		return verifier_fail(
			"missing, truncated or oversized code section");
	}

	u->image = image;
	u->code_offset = (size_t)code_offset;
	u->globals_count = header[3];
	u->imports_count = header[4];
	u->publics_count = header[5];
	u->imports_offset = (size_t)imports_offset;
	u->publics_offset = (size_t)publics_offset;

	u->bc.map_base = bytes;
	u->bc.map_size = image_size;
	u->bc.version = 1;
	u->bc.string_table = (const char *)bytes + 24;
	u->bc.string_table_size = (size_t)strings_size;
	u->bc.code = bytes + code_offset;
	u->bc.code_size = image_size - (size_t)code_offset;
	u->bc.pubs = bytes + publics_offset;
	u->bc.pubs_len = 9 * (size_t)publics_count;
	u->bc.imports = bytes + imports_offset;
	u->bc.imports_len = 4 * (size_t)imports_count;
	u->bc.globals_count = (size_t)header[3];

	return true;
}

void unit_close(unit *u)
{
	workspace_free((void **)&u->boundary_bits);
}

bool unit_string_view(unit *u, int64_t offset, sequence *result)
{
	if (offset < 0 || (uint64_t)offset >= u->bc.string_table_size)
		return verifier_fail("string table offset is out of range");

	const uint8_t *data = (const uint8_t *)u->bc.string_table + offset;
	size_t remaining = u->bc.string_table_size - (size_t)offset;
	const uint8_t *end = memchr(data, 0, remaining);

	if (!end)
		return verifier_fail("string is not NUL-terminated");

	result->data = data;
	result->size = (uint32_t)(end - data);
	result->split = 0;

	return true;
}

bool unit_scan_code(unit *u, size_t *instruction_count)
{
	int32_t function_start = 0;
	size_t function_targets = 0;
	bool in_function = false;
	int32_t offset = 0;

	u->boundary_words = (u->bc.code_size + 63) / 64;

	if (!workspace_alloc((void **)&u->boundary_bits,
			     u->boundary_words * sizeof(*u->boundary_bits))) {
		return false;
	}

	*instruction_count = 0;

	while ((size_t)offset < u->bc.code_size) {
		bit_add(u, offset);
		(*instruction_count)++;

		if (!unit_decode(u, offset))
			return false;

		const instruction_properties *properties =
			disasm_properties(u->decoded.opcode);
		instruction_entry_kind kind = properties->entry_kind;
		bool entry = kind == ENTRY_BEGIN || kind == ENTRY_BEGIN_CLOSURE;

		if ((entry || kind == ENTRY_EOF) && in_function) {
			size_t bytes = (size_t)(offset - function_start);
			size_t words = (bytes + 63) / 64;

			if (words > u->cfg_words)
				u->cfg_words = words;

			if (function_targets > u->cfg_targets)
				u->cfg_targets = function_targets;

			in_function = false;
		}

		if (entry) {
			function_start = offset;
			function_targets = 0;
			in_function = true;
			u->function_count++;
		}

		if (in_function && (properties->flow == FLOW_JUMP ||
				    properties->flow == FLOW_CONDITIONAL)) {
			function_targets++;
		}

		if (kind == ENTRY_EOF) {
			if (u->decoded.next != u->bc.code_size) {
				return verifier_fail(
					"unexpected EOF inside code section");
			}

			return true;
		}

		if (u->decoded.operand_count &&
		    u->decoded.operand_kinds[0] == DISASM_OPERAND_TARGET) {
			int32_t target = u->decoded.operands[0];

			if (target < 0 ||
			    (size_t)target >= u->bc.code_size - 1) {
				return verifier_fail_at(
					"jump target out of range",
					" at bytecode offset ", (size_t)offset);
			}
		}

		offset = (int32_t)u->decoded.next;
	}

	return verifier_fail("code section does not end with EOF");
}

static bool validated_symbol_name(unit *u, int32_t index, sequence *name)
{
	const uint8_t *record =
		u->image + u->publics_offset + 9 * (size_t)index;
	int32_t name_offset = unit_read_i32(record);
	int32_t offset = unit_read_i32(record + 4);
	uint8_t flag = record[8];

	if (!unit_string_view(u, name_offset, name))
		return false;

	if (flag > 1)
		return verifier_fail("invalid public symbol flag");

	if (flag == 1) {
		if (offset < 0 || offset >= u->globals_count)
			return verifier_fail(
				"public global index is out of range");
	} else {
		if (offset < 0 || (size_t)offset >= u->bc.code_size)
			return verifier_fail(
				"public function offset is out of range");

		if (!bit_contains(u, offset)) {
			return verifier_fail(
				"public target is not an instruction boundary");
		}

		if (!unit_decode(u, offset))
			return false;

		instruction_entry_kind kind =
			disasm_properties(u->decoded.opcode)->entry_kind;

		if (kind != ENTRY_BEGIN && kind != ENTRY_BEGIN_CLOSURE) {
			return verifier_fail(
				"public target does not point to a function entry");
		}
	}

	name->split = flag;

	return true;
}

static bool same_sequence(const sequence *left, const sequence *right)
{
	return left->split == right->split && left->size == right->size &&
	       memcmp(left->data, right->data, left->size) == 0;
}

bool unit_validate_symbols(unit *u)
{
	for (int32_t index = 0; index < u->imports_count; index++) {
		sequence name;
		int32_t offset = unit_read_i32(u->image + u->imports_offset +
					       4 * (size_t)index);

		if (!unit_string_view(u, offset, &name))
			return false;
	}

	for (int32_t index = 0; index < u->publics_count; index++) {
		sequence name;

		if (!validated_symbol_name(u, index, &name))
			return false;

		for (int32_t previous = 0; previous < index; previous++) {
			const uint8_t *record = u->image + u->publics_offset +
						9 * (size_t)previous;
			sequence other;

			if (!unit_string_view(u, unit_read_i32(record), &other))
				return false;

			other.split = record[8];

			if (same_sequence(&name, &other))
				return verifier_fail("duplicate public symbol");
		}
	}

	return true;
}
