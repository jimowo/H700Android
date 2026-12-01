/*
 * simgstream - streaming Android sparse image to raw image converter.
 *
 * Reads a sparse image from stdin (or a file argument) and writes the raw
 * image to stdout, so it pipes straight into dd on a block device:
 *   unzip -p update.zip system.img | simgstream | dd of=/dev/mmcblk0p5 bs=4M
 *
 * Format per system/core/libsparse/sparse_format.h (all fields little-endian):
 *   sparse_header: magic(4) major(2) minor(2) file_hdr_sz(2) chunk_hdr_sz(2)
 *                 blk_sz(4) total_blks(4) total_chunks(4) crc32(4)  [=28 bytes]
 *   chunk_header: chunk_type(2) reserved(2) chunk_sz(4) total_sz(4) [=12 bytes]
 *     RAW: chunk_sz*blk_sz data bytes follow
 *     FILL: 4 pattern bytes follow, expand to chunk_sz*blk_sz
 *     DONT_CARE: no payload
 *     CRC32: 4 bytes, informational only
 *   file_hdr_sz/chunk_hdr_sz may exceed 28/12; surplus bytes are skipped.
 *
 * Build (static, for the RG35XX Plus ramdisk):
 *   aarch64-linux-gnu-gcc -static -O2 -o simgstream simgstream.c
 */
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>

#define SPARSE_MAGIC     0xed26ff3a
#define CHUNK_RAW        0xCAC1
#define CHUNK_FILL       0xCAC2
#define CHUNK_DONT_CARE  0xCAC3
#define CHUNK_CRC32      0xCAC4

static uint32_t rd32(const unsigned char *p)
{
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static uint16_t rd16(const unsigned char *p)
{
    return (uint16_t)(p[0] | (p[1] << 8));
}

static int fwrite_all(const void *buf, size_t len, FILE *out)
{
    const char *p = buf;
    while (len > 0) {
        size_t w = fwrite(p, 1, len, out);
        if (w == 0) {
            fprintf(stderr, "simgstream: write failed: %s\n", strerror(errno));
            return -1;
        }
        p += w;
        len -= w;
    }
    return 0;
}

static int skip_bytes(FILE *in, uint32_t n)
{
    unsigned char tmp[512];
    while (n > 0) {
        size_t want = n > sizeof(tmp) ? sizeof(tmp) : n;
        if (fread(tmp, 1, want, in) != want)
            return -1;
        n -= want;
    }
    return 0;
}

int main(int argc, char **argv)
{
    FILE *in = stdin;
    if (argc > 1) {
        in = fopen(argv[1], "rb");
        if (!in) {
            fprintf(stderr, "simgstream: cannot open %s: %s\n", argv[1], strerror(errno));
            return 2;
        }
    }

    unsigned char h[28];
    if (fread(h, 1, 28, in) != 28 || rd32(h) != SPARSE_MAGIC) {
        fprintf(stderr, "simgstream: not a sparse image (bad magic)\n");
        return 2;
    }
    uint16_t major = rd16(h + 4);
    uint16_t file_hdr_sz = rd16(h + 8);
    uint16_t chunk_hdr_sz = rd16(h + 10);
    uint32_t blksz = rd32(h + 12);
    uint32_t nchunks = rd32(h + 20);
    if (major != 1) {
        fprintf(stderr, "simgstream: unsupported major version %u\n", major);
        return 2;
    }
    if (blksz == 0 || (blksz & 3)) {
        fprintf(stderr, "simgstream: invalid block size %u\n", blksz);
        return 2;
    }
    if (file_hdr_sz < 28) {
        fprintf(stderr, "simgstream: bad file header size %u\n", file_hdr_sz);
        return 2;
    }
    if (file_hdr_sz > 28 && skip_bytes(in, file_hdr_sz - 28) != 0) {
        fprintf(stderr, "simgstream: truncated file header\n");
        return 3;
    }
    if (chunk_hdr_sz < 12) {
        fprintf(stderr, "simgstream: bad chunk header size %u\n", chunk_hdr_sz);
        return 2;
    }

    unsigned char *zero = calloc(1, blksz);
    unsigned char *buf = malloc(blksz);
    if (!zero || !buf) {
        fprintf(stderr, "simgstream: out of memory (block size %u)\n", blksz);
        return 2;
    }

    for (uint32_t c = 0; c < nchunks; c++) {
        unsigned char ch[12];
        if (fread(ch, 1, 12, in) != 12) {
            fprintf(stderr, "simgstream: truncated chunk header %u\n", c);
            return 3;
        }
        if (chunk_hdr_sz > 12 && skip_bytes(in, chunk_hdr_sz - 12) != 0) {
            fprintf(stderr, "simgstream: truncated chunk header %u\n", c);
            return 3;
        }
        uint16_t type = rd16(ch);
        uint32_t nblk = rd32(ch + 4);

        switch (type) {
        case CHUNK_RAW:
            for (uint32_t b = 0; b < nblk; b++) {
                if (fread(buf, 1, blksz, in) != blksz) {
                    fprintf(stderr, "simgstream: truncated raw data (chunk %u)\n", c);
                    return 3;
                }
                if (fwrite_all(buf, blksz, stdout) != 0)
                    return 4;
            }
            break;
        case CHUNK_FILL:
            if (fread(buf, 1, 4, in) != 4) {
                fprintf(stderr, "simgstream: truncated fill (chunk %u)\n", c);
                return 3;
            }
            for (uint32_t i = 4; i < blksz; i += 4)
                memcpy(buf + i, buf, (blksz - i >= 4) ? 4 : blksz - i);
            for (uint32_t b = 0; b < nblk; b++)
                if (fwrite_all(buf, blksz, stdout) != 0)
                    return 4;
            break;
        case CHUNK_DONT_CARE:
            for (uint32_t b = 0; b < nblk; b++)
                if (fwrite_all(zero, blksz, stdout) != 0)
                    return 4;
            break;
        case CHUNK_CRC32:
            if (skip_bytes(in, 4) != 0) {
                fprintf(stderr, "simgstream: truncated crc32 (chunk %u)\n", c);
                return 3;
            }
            break;
        default:
            fprintf(stderr, "simgstream: unknown chunk type 0x%04x\n", type);
            return 3;
        }
    }

    free(zero);
    free(buf);
    if (fflush(stdout) != 0) {
        fprintf(stderr, "simgstream: flush failed\n");
        return 4;
    }
    return 0;
}
