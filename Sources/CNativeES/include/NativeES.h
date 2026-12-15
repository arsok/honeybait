#pragma once
#include <stdint.h>
#include <stddef.h>
typedef struct honeybait_es honeybait_es;
typedef struct { uint64_t ino; int64_t seconds, nanos; } honeybait_target;
typedef struct {
    honeybait_target target;
    uint32_t owner, pidversion, csflags;
    int32_t pid, fflag, platform;
    double time;
    const char *path, *exe, *signing, *team;
    const unsigned char *hash;
} honeybait_open;
typedef void (*honeybait_receiver)(void *, const honeybait_open *);
int honeybait_es_start(uint32_t uid, const honeybait_target *targets, size_t count, void *context,
                       honeybait_receiver receive, honeybait_es **result);
int honeybait_es_targets(honeybait_es *session, const honeybait_target *targets, size_t count);
uint64_t honeybait_es_losses(honeybait_es *session);
void honeybait_es_stop(honeybait_es *session);
int honeybait_logger_spawn(int output, int errors, int32_t *pid);
int honeybait_exit_status(int raw);
