#include "NativeES.h"
#include <errno.h>
#include <fcntl.h>
#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>

// eslogger stays in launchd's process group, so launchd kills it when the daemon dies (AbandonProcessGroup is false).
int honeybait_logger_spawn(int output, int errors, int32_t *pid) {
    if (geteuid() != 0) return EPERM;
    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attr;
    int result = posix_spawn_file_actions_init(&actions);
    if (result) return result;
    result = posix_spawnattr_init(&attr);
    if (result) { posix_spawn_file_actions_destroy(&actions); return result; }
    short flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT;
    if (!result) result = posix_spawnattr_setflags(&attr, flags);
    if (!result) result = posix_spawnattr_setpgroup(&attr, getpgrp());
    if (!result) result = posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    if (!result) result = posix_spawn_file_actions_adddup2(&actions, output, STDOUT_FILENO);
    if (!result) result = posix_spawn_file_actions_adddup2(&actions, errors, STDERR_FILENO);
    char *args[] = {"/usr/bin/eslogger", "open", NULL};
    char *env[] = {"PATH=/usr/bin:/bin", "LC_ALL=C", "LANG=C", NULL};
    if (!result) result = posix_spawn(pid, args[0], &actions, &attr, args, env);
    posix_spawnattr_destroy(&attr);
    posix_spawn_file_actions_destroy(&actions);
    return result;
}
int honeybait_exit_status(int raw) {
    if (WIFEXITED(raw)) return WEXITSTATUS(raw);
    if (WIFSIGNALED(raw)) return 128 + WTERMSIG(raw);
    return raw;
}
