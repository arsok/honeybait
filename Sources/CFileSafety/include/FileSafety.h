#ifndef HONEYBAIT_FILE_SAFETY_H
#define HONEYBAIT_FILE_SAFETY_H
#include <stdint.h>
#include <stddef.h>
typedef struct { uint64_t inode; int64_t seconds, nanos; uint32_t owner; } honeybait_identity;
int honeybait_identity_at(const char *directory, const char *name, honeybait_identity *out);
// Reads through one descriptor without following links, so the outputs describe exactly the bytes read.
int honeybait_read_regular(const char *directory, const char *name, void *buffer, size_t capacity,
                           size_t *length, uint32_t *mode, uint32_t *links, honeybait_identity *out);
int honeybait_publish(const char *directory, const char *name, const char *token,
                      const void *bytes, size_t length, honeybait_identity *out);
int honeybait_move(const char *directory, const char *name, const char *target_directory,
                   const char *destination, const char *token, honeybait_identity expected);
int honeybait_remove(const char *directory, const char *name, const char *token, honeybait_identity expected);
int honeybait_finish(const char *directory, const char *token, honeybait_identity expected);
int honeybait_same(honeybait_identity a, honeybait_identity b);
int honeybait_private_directory(const char *path);
int honeybait_seed_directory(const char *path);
int honeybait_lock(const char *path); // Returns a descriptor, or -1 and sets errno.
int honeybait_reads(int flags);
int honeybait_trustable(uint32_t flags, int platform, int has_team, const char *cdhash);
#endif
