#include "blocks.h"
#include <string.h>

enum { WIDE = 64, HIGH = 16 };

static inline size_t least(size_t a, size_t b) { return a < b ? a : b; }

size_t blocks_count(size_t width, size_t height) {
    return ((width + WIDE - 1) / WIDE) * ((height + HIGH - 1) / HIGH);
}

// Eight words at a time without branches: clang turns this into four vector instructions on both processors.
static inline uint64_t differ(const uint8_t *a, const uint8_t *b) {
    uint64_t x[8], y[8], all = 0;
    memcpy(x, a, WIDE);
    memcpy(y, b, WIDE);
    for (int i = 0; i < 8; i++) all |= x[i] ^ y[i];
    return all;
}

static void compare_plane(const uint8_t *a, size_t aStride, const uint8_t *b, size_t bStride,
                          size_t width, size_t rows, size_t rowsPerBlock, uint8_t *mask) {
    const size_t whole = width / WIDE, rest = width % WIDE, columns = whole + (rest != 0);
    for (size_t row = 0; row < rows; row++) {
        const uint8_t *p = a + row * aStride, *q = b + row * bStride;
        uint8_t *marks = mask + row / rowsPerBlock * columns;
        for (size_t i = 0; i < whole; i++) marks[i] |= differ(p + i * WIDE, q + i * WIDE) != 0;
        if (rest) marks[whole] |= memcmp(p + whole * WIDE, q + whole * WIDE, rest) != 0;
    }
}

size_t blocks_compare(const Picture *a, const Picture *b, uint8_t *mask) {
    const size_t count = blocks_count(a->width, a->height);
    memset(mask, 0, count);
    compare_plane(a->luma, a->lumaStride, b->luma, b->lumaStride, a->width, a->height, HIGH, mask);
    compare_plane(a->chroma, a->chromaStride, b->chroma, b->chromaStride, a->width, a->height / 2, HIGH / 2, mask);
    size_t changed = 0;
    for (size_t i = 0; i < count; i++) changed += mask[i];
    return changed;
}

size_t blocks_size(size_t width, size_t height, const uint8_t *mask) {
    size_t total = 0;
    for (size_t y = 0; y < height; y += HIGH)
        for (size_t x = 0; x < width; x += WIDE)
            if (*mask++) total += least(WIDE, width - x) * (least(HIGH, height - y) / 2 * 3);
    return total;
}

static inline void copy_rows(uint8_t *to, size_t toStride, const uint8_t *from, size_t fromStride,
                             size_t wide, size_t rows) {
    for (size_t i = 0; i < rows; i++) memcpy(to + i * toStride, from + i * fromStride, wide);
}

void blocks_pack(const Picture *from, const uint8_t *mask, uint8_t *out) {
    for (size_t y = 0; y < from->height; y += HIGH)
        for (size_t x = 0; x < from->width; x += WIDE) {
            if (!*mask++) continue;
            const size_t wide = least(WIDE, from->width - x), rows = least(HIGH, from->height - y);
            copy_rows(out, wide, from->luma + y * from->lumaStride + x, from->lumaStride, wide, rows);
            out += wide * rows;
            copy_rows(out, wide, from->chroma + y / 2 * from->chromaStride + x, from->chromaStride, wide, rows / 2);
            out += wide * (rows / 2);
        }
}

void blocks_unpack(const Picture *to, const uint8_t *mask, const uint8_t *in) {
    for (size_t y = 0; y < to->height; y += HIGH)
        for (size_t x = 0; x < to->width; x += WIDE) {
            if (!*mask++) continue;
            const size_t wide = least(WIDE, to->width - x), rows = least(HIGH, to->height - y);
            copy_rows(to->luma + y * to->lumaStride + x, to->lumaStride, in, wide, wide, rows);
            in += wide * rows;
            copy_rows(to->chroma + y / 2 * to->chromaStride + x, to->chromaStride, in, wide, wide, rows / 2);
            in += wide * (rows / 2);
        }
}
