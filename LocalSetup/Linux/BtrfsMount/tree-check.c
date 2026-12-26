/* SPDX-License-Identifier: MIT
 * Bounds checks supplement upstream checksum/generation verification.
 */
#include "ctree.h"
#include "metadata.h"
int td_check_tree(struct extent_buffer *eb) {
    const size_t header = sizeof(struct btrfs_header);
    u32 count = btrfs_header_nritems(eb);
    u8 level = btrfs_header_level(eb);
    size_t entry = level ? sizeof(struct btrfs_key_ptr) : sizeof(struct btrfs_item);
    if (level >= BTRFS_MAX_LEVEL || count > (eb->len - header) / entry ||
        (level && !count) || memcmp(((struct btrfs_header *)eb->data)->fsid,
                                   eb->fs_info->fsid, BTRFS_FSID_SIZE)) return -EIO;
    struct btrfs_key previous = {};
    u32 previous_data = eb->len;
    for (u32 i = 0; i < count; i++) {
        struct btrfs_key key;
        if (level) btrfs_node_key_to_cpu(eb, &key, i);
        else btrfs_item_key_to_cpu(eb, &key, i);
        if (i && btrfs_comp_cpu_keys(&previous, &key) >= 0) return -EIO;
        previous = key;
        if (level) {
            if (!IS_ALIGNED(btrfs_node_blockptr(eb, i), 4096)) return -EIO;
            continue;
        }
        u32 start = btrfs_item_ptr_offset(eb, i);
        u32 size = btrfs_item_size_nr(eb, i);
        if (start < header + count * entry || start > eb->len ||
            size > eb->len - start || start + size > previous_data) return -EIO;
        previous_data = start;
        size_t minimum = 0;
        switch (key.type) {
            case BTRFS_INODE_ITEM_KEY: minimum = sizeof(struct btrfs_inode_item); break;
            case BTRFS_ROOT_ITEM_KEY:
                minimum = sizeof(struct btrfs_root_item);
                if (size != minimum) return -EIO;
                break;
            case BTRFS_DEV_ITEM_KEY: minimum = sizeof(struct btrfs_dev_item); break;
            case BTRFS_CHUNK_ITEM_KEY: minimum = sizeof(struct btrfs_chunk) + sizeof(struct btrfs_stripe); break;
            case BTRFS_DIR_ITEM_KEY: case BTRFS_DIR_INDEX_KEY: minimum = sizeof(struct btrfs_dir_item); break;
            case BTRFS_EXTENT_DATA_KEY: minimum = BTRFS_FILE_EXTENT_INLINE_DATA_START; break;
            case BTRFS_EXTENT_CSUM_KEY:
                if (!size || size % 4 || !IS_ALIGNED(key.offset, 4096) ||
                    key.offset > INT64_MAX - (u64)(size / 4) * 4096) return -EIO;
                break;
        }
        if (size < minimum) return -EIO;
        if (key.type == BTRFS_DIR_ITEM_KEY || key.type == BTRFS_DIR_INDEX_KEY) {
            u32 cursor = 0;
            while (cursor < size) {
                if (size - cursor < sizeof(struct btrfs_dir_item)) return -EIO;
                struct btrfs_dir_item *di = (void *)(eb->data + start + cursor);
                u32 name = le16_to_cpu(di->name_len), data = le16_to_cpu(di->data_len);
                if (di->type == BTRFS_FT_UNKNOWN || di->type > BTRFS_FT_SYMLINK) return -EIO;
                if (!name || name > BTRFS_NAME_LEN || data ||
                    sizeof(*di) + name > size - cursor) return -EIO;
                const char *bytes = (const char *)(di + 1);
                if (memchr(bytes, 0, name) || memchr(bytes, '/', name)) return -EIO;
                cursor += sizeof(*di) + name;
            }
        }
        if (key.type == BTRFS_EXTENT_DATA_KEY) {
            struct btrfs_file_extent_item *fi = (void *)(eb->data + start);
            if (fi->compression || fi->__unused1[0] || fi->__unused1[1] || fi->__unused1[2])
                return -EOPNOTSUPP; /* compressed / encoded contents not qualified */
            if (fi->type == BTRFS_FILE_EXTENT_INLINE) {
                u64 bytes = le64_to_cpu(fi->ram_bytes);
                if (key.offset || bytes > 4096 || bytes > size - minimum) return -EIO;
            } else {
                if (size < sizeof(*fi) || fi->type > BTRFS_FILE_EXTENT_PREALLOC) return -EIO;
                u64 bytes = le64_to_cpu(fi->num_bytes), disk = le64_to_cpu(fi->disk_bytenr);
                u64 offset = le64_to_cpu(fi->offset), disk_bytes = le64_to_cpu(fi->disk_num_bytes);
                if (!bytes || bytes > INT64_MAX || key.offset > INT64_MAX - bytes ||
                    !IS_ALIGNED(bytes, 4096) || !IS_ALIGNED(key.offset, 4096) ||
                    !IS_ALIGNED(disk, 4096) || !IS_ALIGNED(offset, 4096) ||
                    (disk && (offset > disk_bytes || bytes > disk_bytes - offset ||
                              disk > INT64_MAX - disk_bytes))) return -EIO;
            }
        }
    }
    return 0;
}
