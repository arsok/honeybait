#pragma once
#include <stdint.h>

typedef struct {
    int32_t pid;
    uint32_t pidversion, flags;
    int32_t platform;
    // `path` is empty when the program file is gone.
    char name[65], path[4096], signing[1024], team[256];
    unsigned char hash[20];
} honeybait_process;

// Reads everything from the kernel: the service can't open programs in Downloads or on the Desktop.
int honeybait_process_identify(int32_t pid, honeybait_process *process);
// Returns the number of PIDs it copied, or how much room they need when `pids` is NULL.
int honeybait_process_list(int32_t *pids, int capacity);
