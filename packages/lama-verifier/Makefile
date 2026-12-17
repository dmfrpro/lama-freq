CC ?= gcc
CFLAGS ?= -O2 -g -std=gnu11 -Wall -Wextra -Werror
LAMA_PREFIX ?= $(error LAMA_PREFIX is not set; run 'nix develop' first)
LAMA_INCLUDE := $(LAMA_PREFIX)/include/lama
LAMA_DISASM := $(LAMA_PREFIX)/lib/liblamadisasm.a
LAMA_RUNTIME := $(LAMA_PREFIX)/share/Lama/runtime
BUILD := build
CPPFLAGS += -Isrc -I$(LAMA_INCLUDE) -I$(LAMA_RUNTIME)

VERIFIER_SRCS := src/verifier.c src/diagnostic.c src/unit.c src/stack.c src/cfg.c
VERIFIER_OBJS := $(patsubst src/%.c,$(BUILD)/%.o,$(VERIFIER_SRCS))
VERIFIER_HEADERS := $(wildcard src/*.h)

.PHONY: all check clean

all: $(BUILD)/lama-verifier

$(BUILD)/lama-verifier: src/main.c $(VERIFIER_OBJS) $(BUILD)/runtime-gc.o | $(BUILD)
	$(CC) $(CPPFLAGS) $(CFLAGS) -o $@ $^ $(LAMA_DISASM)

$(BUILD)/runtime-gc.o: $(LAMA_RUNTIME)/gc.c | $(BUILD)
	$(CC) $(CPPFLAGS) $(filter-out -Werror,$(CFLAGS)) -c $< -o $@

$(BUILD)/%.o: src/%.c $(VERIFIER_HEADERS) | $(BUILD)
	$(CC) $(CPPFLAGS) $(CFLAGS) -c $< -o $@

$(BUILD):
	mkdir -p $(BUILD)

check: all
	./$(BUILD)/lama-verifier --help > /dev/null

clean:
	rm -rf $(BUILD)