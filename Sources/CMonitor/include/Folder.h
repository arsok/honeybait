#pragma once
#include <stdint.h>

// Takes an empty folder of this owner and creates a missing one. ENOTEMPTY means that a mount would hide files.
int honeybait_folder_claim(const char *home, const char *name, uint32_t owner, uint32_t group);
// Removes a claimed folder after the unmount and keeps one that holds files.
int honeybait_folder_remove(const char *path);
// Listens in a folder that only root can enter: whoever reaches this socket can claim any PID.
int honeybait_folder_listen(const char *directory, const char *socket_path, int *listener);
// Finds a mounted folder by its socket, also one that an earlier service left behind.
int honeybait_folder_mounted(const char *socket_path);
int honeybait_folder_unmount(const char *socket_path);
// macOS reads this setting once, while it mounts the folder. Every open then carries the reader's PID.
int honeybait_folder_send_pid(int on, int *previous);
