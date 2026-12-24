#ifndef HONEYBAIT_FILE_SAFETY_H
#define HONEYBAIT_FILE_SAFETY_H
#include <stdint.h>
int honeybait_private_directory(const char *path);
int honeybait_lock(const char *path); // Returns a descriptor, or -1 and sets errno.
int honeybait_trustable(uint32_t flags, int platform, int has_team, const char *cdhash);
#endif
