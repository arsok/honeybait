#pragma once

// Opens a stream of every delete and rename on this Mac, each with the PID of its process. Returns -1 and sets errno on failure.
int honeybait_file_events(void);
