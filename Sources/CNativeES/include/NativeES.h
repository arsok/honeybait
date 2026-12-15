#pragma once
#include <stdint.h>
#include <stddef.h>
typedef struct hp_es hp_es;
typedef struct { uint64_t ino; int64_t seconds, nanos; } hp_target;
typedef struct {
    hp_target target;
    uint32_t owner, pidversion, csflags;
    int32_t pid, fflag, platform;
    double time;
    const char *path, *exe, *signing, *team;
    const unsigned char *hash;
} hp_open;
typedef void (*hp_receiver)(void *, const hp_open *);
int hp_es_start(uint32_t uid, const hp_target *targets, size_t count, void *context,
                hp_receiver receive, hp_es **result);
int hp_es_targets(hp_es *session, const hp_target *targets, size_t count);
uint64_t hp_es_losses(hp_es *session);
void hp_es_stop(hp_es *session);
int hp_logger_spawn(int output, int errors, int32_t *pid);
int hp_exit_status(int raw);
