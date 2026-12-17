#define _POSIX_C_SOURCE 200809L

#include "verifier.h"

#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

static void write_all(int fd, const char *data, size_t size)
{
	while (size) {
		ssize_t written = write(fd, data, size);
		if (written > 0) {
			data += (size_t)written;
			size -= (size_t)written;
		} else if (written == 0 || errno != EINTR) {
			return;
		}
	}
}

static void write_string(int fd, const char *string)
{
	write_all(fd, string, strlen(string));
}

static void write_number(int fd, size_t value)
{
	char buffer[32];
	size_t position = sizeof(buffer);

	do {
		buffer[--position] = (char)('0' + value % 10);
		value /= 10;
	} while (value);
	write_all(fd, buffer + position, sizeof(buffer) - position);
}

static void usage(const char *program, int fd)
{
	write_string(fd, "Syntax: ");
	write_string(fd, program);
	write_string(fd, " [--stats] [--output file.bc] file.bc\n");
}

static void print_stat(const char *name, size_t value)
{
	write_string(STDERR_FILENO, name);
	write_string(STDERR_FILENO, ": ");
	write_number(STDERR_FILENO, value);
	write_string(STDERR_FILENO, "\n");
}

static int save_image(const char *path, const void *image, size_t size)
{
	const char *data = image;
	int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0666);

	if (fd < 0) {
		write_string(STDERR_FILENO, path);
		write_string(STDERR_FILENO, ": cannot open output file\n");
		return 1;
	}
	while (size) {
		ssize_t written = write(fd, data, size);
		if (written > 0) {
			data += (size_t)written;
			size -= (size_t)written;
			continue;
		}
		if (written < 0 && errno == EINTR)
			continue;
		write_string(STDERR_FILENO, path);
		write_string(STDERR_FILENO, ": cannot write output file\n");
		close(fd);
		return 1;
	}
	if (close(fd) != 0) {
		write_string(STDERR_FILENO, path);
		write_string(STDERR_FILENO, ": cannot close output file\n");
		return 1;
	}
	return 0;
}

int main(int argc, char **argv)
{
	const char *program = argc > 0 ? argv[0] : "lama-verifier";
	const char *path = NULL;
	const char *output = NULL;
	int show_stats = 0;
	int positional = 0;

	for (int index = 1; index < argc; index++) {
		if (!positional && strcmp(argv[index], "--") == 0) {
			positional = 1;
		} else if (!positional && strcmp(argv[index], "--stats") == 0) {
			show_stats = 1;
		} else if (!positional &&
			   (strcmp(argv[index], "--output") == 0 ||
			    strcmp(argv[index], "-o") == 0)) {
			if (++index >= argc) {
				usage(program, STDERR_FILENO);
				return 1;
			}
			output = argv[index];
		} else if (!positional && strcmp(argv[index], "--help") == 0) {
			usage(program, STDOUT_FILENO);
			return 0;
		} else if (!path) {
			path = argv[index];
		} else {
			usage(program, STDERR_FILENO);
			return 1;
		}
	}

	if (!path) {
		usage(program, STDERR_FILENO);
		return 1;
	}

	int fd = open(path, O_RDONLY);
	if (fd < 0) {
		write_string(STDERR_FILENO, path);
		write_string(STDERR_FILENO, ": cannot open bytecode file\n");
		return 1;
	}

	struct stat status;
	if (fstat(fd, &status) != 0 || status.st_size < 0) {
		write_string(STDERR_FILENO, path);
		write_string(STDERR_FILENO,
			     ": cannot determine bytecode file size\n");
		close(fd);
		return 1;
	}

	size_t size = (size_t)status.st_size;
	void *image = NULL;
	if (size) {
		image = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_PRIVATE,
			     fd, 0);
		if (image == MAP_FAILED) {
			write_string(STDERR_FILENO, path);
			write_string(STDERR_FILENO,
				     ": cannot map bytecode file\n");
			close(fd);
			return 1;
		}
	}
	close(fd);

	lama_verification_stats stats;
	int result = lama_verify(image, size, &stats);
	if (result != 0) {
		write_string(STDERR_FILENO, "bytecode verification failed: ");
		write_string(STDERR_FILENO, lama_verification_error());
		write_string(STDERR_FILENO, "\n");
	} else if (output && save_image(output, image, size) != 0) {
		result = 1;
	} else if (show_stats) {
		print_stat("functions", stats.functions);
		print_stat("instructions", stats.instructions);
		print_stat("maximum operand depth", stats.max_operand_depth);
		print_stat("CFG mapping peak bytes", stats.cfg_bytes);
	}

	if (size)
		munmap(image, size);
	return result;
}
