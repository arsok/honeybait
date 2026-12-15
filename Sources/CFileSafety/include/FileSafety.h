#ifndef HP_FILE_SAFETY_H
#define HP_FILE_SAFETY_H
#include <stdint.h>
#include <stddef.h>
typedef struct { uint64_t inode; int64_t seconds, nanos; uint32_t owner; } hp_identity;
int hp_identity_at(const char *directory, const char *name, hp_identity *out);
// Reads through one descriptor without following links, so the outputs describe exactly the bytes read.
int hp_read_regular(const char *directory, const char *name, void *buffer, size_t capacity,
                    size_t *length, uint32_t *mode, uint32_t *links, hp_identity *out);
int hp_publish(const char *directory, const char *name, const char *token,
               const void *bytes, size_t length, hp_identity *out);
int hp_move(const char *directory, const char *name, const char *target_directory,
            const char *destination, const char *token, hp_identity expected);
int hp_remove(const char *directory, const char *name, const char *token, hp_identity expected);
int hp_finish(const char *directory, const char *token, hp_identity expected);
int hp_same(hp_identity a, hp_identity b);
int hp_private_directory(const char *path);
int hp_seed_directory(const char *path);
int hp_lock(const char *path); // Returns a descriptor, or -1 and sets errno.
int hp_reads(int flags);
int hp_trustable(uint32_t flags, int platform, int has_team, const char *cdhash);
#endif
