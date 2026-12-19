//
//  File: compress_mask.c
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#include <stdio.h>
#include <stdlib.h>
#include <zstd.h>

#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif

// A mask has one bit for each of 2^23 or 2^24 inputs. Use the same
// single-frame encoder as the engine's bundled Zstandard library.
static unsigned char bits[1 << 21];
static unsigned char frame[ZSTD_COMPRESSBOUND(sizeof(bits))];

int main(void) {
#ifdef _WIN32
    if (_setmode(_fileno(stdin), _O_BINARY) == -1 ||
        _setmode(_fileno(stdout), _O_BINARY) == -1) {
        return EXIT_FAILURE;
    }
#endif
    size_t size = fread(bits, 1, sizeof(bits), stdin);
    if ((size != (1 << 20) && size != (1 << 21)) || fgetc(stdin) != EOF || ferror(stdin)) {
        fputs("Invalid mask length\n", stderr);
        return EXIT_FAILURE;
    }
    size_t count = ZSTD_compress(frame, sizeof(frame), bits, size, 19);
    if (ZSTD_isError(count)) {
        fprintf(stderr, "%s\n", ZSTD_getErrorName(count));
        return EXIT_FAILURE;
    }
    if (fwrite(frame, 1, count, stdout) != count || fflush(stdout) != 0) {
        return EXIT_FAILURE;
    }
    return EXIT_SUCCESS;
}
