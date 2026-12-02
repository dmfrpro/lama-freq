#define _POSIX_C_SOURCE 200809L

#include "disasm.h"
#include "opcodes.h"

#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static bytecode make_unit(const uint8_t *code, size_t code_size,
                          const char *strings, size_t strings_size) {
  bytecode unit;
  memset(&unit, 0, sizeof(unit));
  unit.code = code;
  unit.code_size = code_size;
  unit.string_table = strings;
  unit.string_table_size = strings_size;
  return unit;
}

static size_t expected_size(uint8_t opcode) {
  if (opcode == OP_BEGIN_CLOSURE) {
    return 13;
  }
  if (opcode == OP_SEXP || opcode == OP_TAG || opcode == OP_BEGIN ||
      opcode == OP_CALL || opcode == OP_CLOSURE || opcode == OP_FAIL ||
      opcode == OP_FAIL_KEEP) {
    return 9;
  }
  if (opcode == OP_CONST || opcode == OP_STRING || opcode == OP_JMP ||
      opcode == OP_CJMP_Z || opcode == OP_CJMP_NZ || opcode == OP_CALLC ||
      opcode == OP_ARRAY || opcode == OP_BARRAY || opcode == OP_LINE ||
      (opcode >= OP_LD_GLO && opcode <= OP_LD_CLO) ||
      (opcode >= OP_LDA_GLO && opcode <= OP_LDA_CLO) ||
      (opcode >= OP_ST_GLO && opcode <= OP_ST_CLO)) {
    return 5;
  }
  return 1;
}

static size_t expected_operands(uint8_t opcode) {
  if (opcode == OP_BEGIN_CLOSURE) {
    return 3;
  }
  if (opcode == OP_SEXP || opcode == OP_TAG || opcode == OP_BEGIN ||
      opcode == OP_CALL || opcode == OP_CLOSURE || opcode == OP_FAIL ||
      opcode == OP_FAIL_KEEP) {
    return 2;
  }
  return expected_size(opcode) == 5 ? 1 : 0;
}

static void check_all_opcodes(void) {
  const char strings[] = "\0";
  for (int value = 0; value <= 255; value++) {
    if (!opcode_is_known((uint8_t)value)) {
      continue;
    }
    uint8_t code[16] = {0};
    code[0] = (uint8_t)value;
    bytecode unit = make_unit(code, sizeof(code), strings, 1);
    const uint8_t *cursor = code;
    decoded_instruction decoded;
    assert(disassemble_one(&unit, &cursor, NULL, DISASM_STYLE_FREQUENCY,
                           &decoded) == DISASM_OK);
    assert(decoded.start == 0);
    assert(decoded.next == expected_size((uint8_t)value));
    assert(decoded.operand_count == expected_operands((uint8_t)value));
    assert((size_t)(cursor - code) == decoded.next);
  }
}

static void check_truncation(void) {
  const char strings[] = "\0";
  for (int value = 0; value <= 255; value++) {
    if (!opcode_is_known((uint8_t)value)) {
      continue;
    }
    uint8_t code[16] = {0};
    code[0] = (uint8_t)value;
    size_t size = expected_size((uint8_t)value);
    for (size_t cut = 0; cut < size; cut++) {
      bytecode unit = make_unit(code, cut, strings, 1);
      const uint8_t *cursor = code;
      decoded_instruction decoded;
      assert(disassemble_one(&unit, &cursor, NULL, DISASM_STYLE_FREQUENCY,
                             &decoded) == DISASM_ERR_TRUNCATED);
      assert(cursor == code);
    }
  }
}

static void check_format_with_strings(const char *expected, uint8_t *code,
                                      size_t size, disasm_style style,
                                      const char *strings,
                                      size_t strings_size) {
  bytecode unit = make_unit(code, size, strings, strings_size);
  const uint8_t *cursor = code;
  decoded_instruction decoded;
  FILE *out = tmpfile();
  assert(out);
  assert(disassemble_one(&unit, &cursor, out, style, &decoded) == DISASM_OK);
  assert(fflush(out) == 0);
  assert(fseek(out, 0, SEEK_SET) == 0);
  char buffer[128];
  size_t count = fread(buffer, 1, sizeof(buffer) - 1, out);
  buffer[count] = 0;
  assert(strcmp(buffer, expected) == 0);
  assert(fclose(out) == 0);
}

static void check_format(const char *expected, uint8_t *code, size_t size,
                         disasm_style style) {
  const char strings[] = "\0";
  check_format_with_strings(expected, code, size, style, strings, 1);
}

static void check_errors(void) {
  const char strings[] = "\0";
  uint8_t unknown[] = {0x77};
  bytecode unit = make_unit(unknown, sizeof(unknown), strings, 1);
  const uint8_t *cursor = unknown;
  decoded_instruction decoded;
  FILE *out = tmpfile();
  assert(out);
  assert(disassemble_one(&unit, &cursor, out, DISASM_STYLE_FREQUENCY,
                         &decoded) == DISASM_ERR_UNKNOWN_OPCODE);
  assert(cursor == unknown);
  assert(decoded.start == 0 && decoded.opcode == 0x77);
  assert(ftell(out) == 0);
  assert(fclose(out) == 0);

  uint8_t negative[13] = {0};
  negative[0] = OP_CLOSURE;
  negative[5] = 0xFF;
  negative[6] = 0xFF;
  negative[7] = 0xFF;
  negative[8] = 0xFF;
  unit = make_unit(negative, sizeof(negative), strings, 1);
  cursor = negative;
  assert(disassemble_one(&unit, &cursor, NULL, DISASM_STYLE_FREQUENCY,
                         &decoded) == DISASM_ERR_NEGATIVE_COUNT);
  assert(cursor == negative);

  uint8_t capture[14] = {0};
  capture[0] = OP_CLOSURE;
  capture[5] = 1;
  capture[9] = 4;
  unit = make_unit(capture, sizeof(capture), strings, 1);
  cursor = capture;
  assert(disassemble_one(&unit, &cursor, NULL, DISASM_STYLE_FREQUENCY,
                         &decoded) == DISASM_ERR_INVALID_CAPTURE);

  uint8_t string_code[5] = {OP_STRING, 1, 0, 0, 0};
  unit = make_unit(string_code, sizeof(string_code), strings, 1);
  cursor = string_code;
  assert(disassemble_one(&unit, &cursor, NULL, DISASM_STYLE_FREQUENCY,
                         &decoded) == DISASM_ERR_STRING_RANGE);

  const char unterminated[] = {'x'};
  string_code[1] = 0;
  unit = make_unit(string_code, sizeof(string_code), unterminated, 1);
  cursor = string_code;
  assert(disassemble_one(&unit, &cursor, NULL, DISASM_STYLE_FREQUENCY,
                         &decoded) == DISASM_ERR_STRING_UNTERMINATED);
}

static void check_dump_error(const char *expected, uint8_t *code, size_t size) {
  const char strings[] = "\0";
  bytecode unit = make_unit(code, size, strings, 1);
  FILE *out = tmpfile();
  FILE *errors = tmpfile();
  assert(out && errors);
  assert(fflush(stderr) == 0);
  int saved = dup(STDERR_FILENO);
  assert(saved >= 0);
  assert(dup2(fileno(errors), STDERR_FILENO) >= 0);
  dump_bytecode(out, &unit);
  assert(fflush(stderr) == 0);
  assert(dup2(saved, STDERR_FILENO) >= 0);
  assert(close(saved) == 0);
  assert(fseek(errors, 0, SEEK_SET) == 0);
  char buffer[128];
  size_t count = fread(buffer, 1, sizeof(buffer) - 1, errors);
  buffer[count] = 0;
  assert(strstr(buffer, expected));
  assert(fclose(errors) == 0);
  assert(fclose(out) == 0);
}

static void check_properties(void) {
  assert(disasm_properties(OP_JMP)->flow == FLOW_JUMP);
  assert(disasm_properties(OP_CJMP_Z)->needs_ordered_validation);
  assert(disasm_properties(OP_CJMP_Z)->pops == 1);
  assert(disasm_properties(OP_CJMP_Z)->pushes == 0);
  assert(disasm_properties(OP_CALL)->flow == FLOW_CALL);
  assert(disasm_properties(OP_CALLC)->flow == FLOW_INDIRECT);
  assert(disasm_properties(OP_CLOSURE)->flow == FLOW_CLOSURE);
  assert(disasm_properties(OP_BEGIN)->entry_kind == ENTRY_BEGIN);
  assert(disasm_properties(OP_BEGIN_CLOSURE)->entry_kind == ENTRY_BEGIN_CLOSURE);
  assert(disasm_properties(OP_EOF)->entry_kind == ENTRY_EOF);
  assert(disasm_properties(OP_END)->stack_rule == STACK_EXACT_ONE);
  assert(disasm_properties(OP_BINOP_ADD)->pops == 2);
  assert(disasm_properties(OP_BINOP_ADD)->pushes == 1);
  assert(disasm_properties(OP_SEXP)->pop_operand == 1);
}

int main(void) {
  assert(sizeof(bytecode) == 104);
  assert(sizeof(decoded_instruction) == 88);
  assert(sizeof(instruction_properties) == 8);
  check_all_opcodes();
  check_truncation();
  check_properties();
  check_errors();

  uint8_t constant[] = {OP_CONST, 0, 0, 0, 0};
  check_format("0x00000000:\tCONST\t0", constant, sizeof(constant),
               DISASM_STYLE_UPSTREAM);
  check_format("CONST 0", constant, sizeof(constant), DISASM_STYLE_FREQUENCY);

  uint8_t sti[] = {OP_STI};
  check_format("STI", sti, sizeof(sti), DISASM_STYLE_FREQUENCY);
  uint8_t ret[] = {OP_RET};
  check_format("RET", ret, sizeof(ret), DISASM_STYLE_FREQUENCY);
  uint8_t lda[] = {OP_LDA_LOC, 2, 0, 0, 0};
  check_format("LDA_LOC 2", lda, sizeof(lda), DISASM_STYLE_FREQUENCY);

  uint8_t closure[14] = {0};
  closure[0] = OP_CLOSURE;
  closure[5] = 1;
  closure[9] = 1;
  closure[10] = 7;
  check_format("CLOSURE 0 1 1 7", closure, sizeof(closure),
               DISASM_STYLE_FREQUENCY);
  check_format("0x00000000:\tCLOSURE\t0x00000000 1 1 7", closure,
               sizeof(closure), DISASM_STYLE_UPSTREAM);

  const char escaped[] = "quote\"slash\\\n\r\t";
  uint8_t string[] = {OP_STRING, 0, 0, 0, 0};
  check_format_with_strings("STRING \"quote\\\"slash\\n\\x0d\\x09\"",
                            string, sizeof(string), DISASM_STYLE_FREQUENCY,
                            escaped, sizeof(escaped));

  uint8_t missing_eof[] = {OP_END};
  check_dump_error("missing EOF", missing_eof, sizeof(missing_eof));
  uint8_t trailing_eof[] = {OP_EOF, OP_EOF};
  check_dump_error("bytes after EOF", trailing_eof, sizeof(trailing_eof));
  return 0;
}
