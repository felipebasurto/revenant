// The hot loops of the block path: which parts of the picture changed, and moving them in and out of a message.
// A picture is NV12 with even sides. A block is 64 pixels wide and 16 high: 16 rows of luma, then 8 of chroma.
#include <stddef.h>
#include <stdint.h>

typedef struct {
    uint8_t *_Nonnull luma, *_Nonnull chroma;
    size_t lumaStride, chromaStride;
    size_t width, height;
} Picture;

/// Number of blocks, which is also the size of a mask: one byte per block, 1 when it is included.
size_t blocks_count(size_t width, size_t height);
/// Marks in `mask` the blocks that differ between two pictures of the same size and returns how many.
size_t blocks_compare(const Picture *_Nonnull a, const Picture *_Nonnull b, uint8_t *_Nonnull mask);
/// Bytes that the marked blocks take once packed.
size_t blocks_size(size_t width, size_t height, const uint8_t *_Nonnull mask);
/// Copies the marked blocks out of a picture. `out` must hold blocks_size() bytes.
void blocks_pack(const Picture *_Nonnull from, const uint8_t *_Nonnull mask, uint8_t *_Nonnull out);
/// Copies the marked blocks into a picture. `in` must hold blocks_size() bytes.
void blocks_unpack(const Picture *_Nonnull to, const uint8_t *_Nonnull mask, const uint8_t *_Nonnull in);
