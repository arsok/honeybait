#pragma once
#include <stddef.h>
#include <stdint.h>

typedef struct honeybait_server honeybait_server;
typedef struct {
    uint64_t id;
    const char *name;
    const void *bytes;
    size_t length;
    int64_t modified;
} honeybait_decoy;
typedef enum { HONEYBAIT_OPEN, HONEYBAIT_READ, HONEYBAIT_CHANGE, HONEYBAIT_RENAME, HONEYBAIT_DELETE } honeybait_action;
typedef struct {
    honeybait_action action;
    uint64_t decoy;
    uint32_t open; // the number of the open that a read belongs to
    int32_t pid; // -1 when unknown: macOS sends it only with an open or a change
    uint32_t uid;
} honeybait_access;
// The process waits for the server's answer until this returns, so it still runs.
typedef void (*honeybait_observer)(void *context, const honeybait_access *access);

honeybait_server *honeybait_server_create(uint32_t owner, uint32_t group, void *context, honeybait_observer observer);
int honeybait_server_decoys(honeybait_server *server, const honeybait_decoy *decoys, size_t count);
// Answers one connection until the other side closes it.
void honeybait_server_answer(honeybait_server *server, int connection);
void honeybait_server_destroy(honeybait_server *server);
