#pragma once
#include <stdint.h>

int honeybait_spawn(char *const arguments[], int output, int32_t *pid);
int honeybait_exit_status(int raw);
