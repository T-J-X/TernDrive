/* SPDX-License-Identifier: MIT */
#include "inode.h"
int td_check_tree(struct extent_buffer *eb);
int main(void) {
    struct btrfs_fs_info info = {};
    struct extent_buffer *eb = calloc(1, sizeof(*eb) + 16384);
    if (!eb) return 2;
    eb->len = 16384; eb->fs_info = &info;
    struct btrfs_leaf *leaf = (void *)eb->data;
    leaf->header.nritems = cpu_to_le32(1);
    leaf->items[0].key.objectid = cpu_to_le64(256);
    leaf->items[0].key.type = BTRFS_DIR_INDEX_KEY;
    leaf->items[0].key.offset = cpu_to_le64(2);
    unsigned size = sizeof(struct btrfs_dir_item) + 1;
    unsigned start = 16384 - size;
    leaf->items[0].offset = cpu_to_le32(start - sizeof(struct btrfs_header));
    leaf->items[0].size = cpu_to_le32(size);
    struct btrfs_dir_item *di = (void *)(eb->data + start);
    di->name_len = cpu_to_le16(1);
    *((char *)(di + 1)) = 'a';
    unsigned types[] = {BTRFS_FT_DIR, 255, 8, 0};
    for (unsigned i = 0; i < ARRAY_SIZE(types); i++) {
        di->type = types[i];
        int result = td_check_tree(eb);
        if ((i == 0 && result != 0) || (i > 0 && result != -EIO)) {
            fprintf(stderr, "directory type %u unexpectedly returned %d\n", types[i], result);
            free(eb); return 1;
        }
    }
    if (btrfs_type_to_imode(255) != 0) { free(eb); return 1; }
    free(eb);
    puts("5 directory-type bounds regression cases passed");
    return 0;
}
