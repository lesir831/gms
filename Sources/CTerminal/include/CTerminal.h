#pragma once
#include <stdbool.h>
#include <stddef.h>

bool gms_terminal_enter(bool alternate);
void gms_terminal_leave(void);
int gms_terminal_byte(int timeout_ms);
int gms_terminal_columns(void);
int gms_columns_for_fd(int fd);
int gms_terminal_rows(void);
void gms_erase(void *buffer, size_t count);

// Run the signed helper in the terminal's foreground process group.
int gms_password_helper(const char *executable, char *diagnostic, size_t capacity);
