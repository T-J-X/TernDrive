/* SPDX-License-Identifier: MIT
 * A checksum/I/O failure while advancing an extent leaf must not become a hole.
 * The public read API is exercised; only the metadata traversal OS boundary is
 * replaced by a controlled two-leaf scenario. No disk or mount is accessed.
 */
#define __btrfs_search_slot fixture_search_slot
#define btrfs_next_leaf fixture_next_leaf
#define btrfs_release_path fixture_release_path
#define btrfs_init_path fixture_init_path
#include "data.c"

static struct extent_buffer *fixture_leaf;
static int next_leaf_result;
static int next_calls;
void fixture_init_path(struct btrfs_path *path) { memset(path, 0, sizeof(*path)); }
void fixture_release_path(struct btrfs_path *path) { memset(path, 0, sizeof(*path)); }
int fixture_search_slot(struct btrfs_root *root, struct btrfs_path *path, struct btrfs_key *key) {
    path->nodes[0] = fixture_leaf;
    path->slots[0] = 1;
    return 1; /* wanted extent follows the last inode item in this leaf */
}
int fixture_next_leaf(struct btrfs_path *path) { next_calls++; return next_leaf_result; }
int btrfs_num_copies(struct btrfs_fs_info *fs_info, u64 logical) { return -EIO; }
int btrfs_read_logical(struct btrfs_fs_info *info, char *buf, size_t size, u64 logical, int mirror) { return -EIO; }
int btrfs_csum_data(u16 type, const u8 *data, u8 *out, size_t len) { return -EIO; }

int main(void) {
    struct btrfs_fs_info fs = {.sectorsize = 4096};
    struct btrfs_root root = {.fs_info = &fs};
    struct btrfs_inode inode = {.root = &root, .ino = 256, .file_type = BTRFS_FT_REG_FILE};
    fixture_leaf = calloc(1, sizeof(*fixture_leaf) + 16384);
    if (!fixture_leaf) return 2;
    fixture_leaf->len = 16384;
    struct btrfs_leaf *leaf = (void *)fixture_leaf->data;
    leaf->header.nritems = cpu_to_le32(1);
    leaf->items[0].key.objectid = cpu_to_le64(256);
    leaf->items[0].key.type = BTRFS_INODE_ITEM_KEY;
    int values[] = {-EIO, -ENOMEM, 1};
    for (unsigned i = 0; i < ARRAY_SIZE(values); i++) {
        char output[4096]; memset(output, 0x5a, sizeof(output));
        next_leaf_result = values[i]; next_calls = 0;
        ssize_t got = btrfs_read_file(&fs, &inode, 4096, output, sizeof(output));
        ssize_t expected = values[i] < 0 ? values[i] : sizeof(output);
        if (got != expected || next_calls != 1) {
            fprintf(stderr, "next-leaf %d became read result %zd (expected %zd)\n", values[i], got, expected);
            free(fixture_leaf); return 1;
        }
        for (unsigned j = 0; j < sizeof(output); j++) {
            if ((unsigned char)output[j] != (values[i] < 0 ? 0x5a : 0)) {
                fprintf(stderr, "failure changed output or normal hole was not zero-filled\n");
                free(fixture_leaf); return 1;
            }
        }
    }
    free(fixture_leaf);
    puts("3 next-leaf failure/hole regression cases passed");
    return 0;
}
