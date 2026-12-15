#include "CTerminal.h"
#include <errno.h>
#include <spawn.h>
#include <sys/wait.h>
#include <crt_externs.h>
#include <poll.h>
#include <signal.h>
#include <string.h>
#include <sys/ioctl.h>
#include <termios.h>
#include <unistd.h>

// One foreground terminal per process. Always restore echo, including when the
// SSH connection drops or a parent terminates the password helper.
static struct termios saved;
static volatile sig_atomic_t active, alternate, helper_pid, owns_termios;
static const int signals[] = {SIGINT, SIGTERM, SIGHUP, SIGQUIT, SIGTSTP};
#define COUNT (sizeof signals / sizeof signals[0])
static struct sigaction previous[COUNT];

static void restore(void) {
    if (!active) return;
    // Drain is unsafe if the peer stopped reading. Discard pending keystrokes
    // before restoring echo, without waiting for output to finish.
    tcflush(STDIN_FILENO, TCIFLUSH);
    if (owns_termios) tcsetattr(STDIN_FILENO, TCSANOW, &saved);
    if (alternate) {
        static const char end[] = "\033[0m\033[?25h\033[?1049l";
        (void)write(STDOUT_FILENO, end, sizeof end - 1);
    }
    active = 0;
}

static void terminate(int sig) {
    if (helper_pid > 0) kill(helper_pid, SIGTERM);
    restore();
    _exit(128 + sig);
}

bool gms_terminal_enter(bool alt) {
    if (active || !isatty(STDIN_FILENO) || !isatty(STDOUT_FILENO) ||
        tcgetpgrp(STDIN_FILENO) != getpgrp() ||
        tcgetattr(STDIN_FILENO, &saved) != 0) return false;
    struct sigaction sa = {0};
    sa.sa_handler = terminate;
    sigemptyset(&sa.sa_mask);
    for (size_t i = 0; i < COUNT; ++i) sigaction(signals[i], &sa, &previous[i]);
    struct termios raw = saved;
    raw.c_lflag &= ~(ECHO | ECHONL | ICANON | IEXTEN | ISIG);
    raw.c_iflag &= ~(IXON | ICRNL | INLCR | IGNCR | ISTRIP);
    raw.c_cc[VMIN] = 1;
    raw.c_cc[VTIME] = 0;
    active = 1;
    // An already raw parent owns the alternate buffer.
    alt = alt && (saved.c_lflag & ICANON);
    alternate = alt;
    owns_termios = raw.c_lflag != saved.c_lflag || raw.c_iflag != saved.c_iflag ||
        raw.c_cc[VMIN] != saved.c_cc[VMIN] || raw.c_cc[VTIME] != saved.c_cc[VTIME];
    if (owns_termios && tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw) != 0) {
        gms_terminal_leave();
        return false;
    }
    if (alt) {
        static const char start[] = "\033[?1049h\033[?25l";
        (void)write(STDOUT_FILENO, start, sizeof start - 1);
    }
    return true;
}

void gms_terminal_leave(void) {
    restore();
    for (size_t i = 0; i < COUNT; ++i) sigaction(signals[i], &previous[i], NULL);
}

int gms_terminal_byte(int timeout_ms) {
    struct pollfd p = { .fd = STDIN_FILENO, .events = POLLIN };
    int r = poll(&p, 1, timeout_ms);
    if (r == 0) return -2;
    unsigned char byte;
    if (r < 0 || read(STDIN_FILENO, &byte, 1) != 1) return -1;
    return byte;
}

int gms_terminal_columns(void) { return gms_columns_for_fd(STDOUT_FILENO); }

int gms_columns_for_fd(int fd) {
    struct winsize size;
    return ioctl(fd, TIOCGWINSZ, &size) == 0 && size.ws_col ? size.ws_col : 80;
}

int gms_terminal_rows(void) {
    struct winsize size;
    return ioctl(STDOUT_FILENO, TIOCGWINSZ, &size) == 0 && size.ws_row ? size.ws_row : 24;
}

void gms_erase(void *buffer, size_t count) { memset_s(buffer, count, 0, count); }


// Foundation.Process creates a new process group on macOS. A terminal read from
// that group can stop it with SIGTTIN. posix_spawn with no group flags inherits
// our foreground group. The pipe carries only the helper's error messages.
int gms_password_helper(const char *executable, char *diagnostic, size_t capacity) {
    if (!active || capacity < 1 || tcgetpgrp(STDIN_FILENO) != getpgrp()) return -1;
    int fds[2];
    if (pipe(fds) != 0) return -1;
    pid_t pid;
    char *args[] = { (char *)executable, "--configure-password", NULL };
    posix_spawn_file_actions_t actions;
    int result = posix_spawn_file_actions_init(&actions);
    if (result == 0) {
        result = posix_spawn_file_actions_addclose(&actions, fds[0]);
        if (!result) result = posix_spawn_file_actions_adddup2(&actions, fds[1], STDERR_FILENO);
        if (!result) result = posix_spawn_file_actions_addclose(&actions, fds[1]);
        if (!result) result = posix_spawn(&pid, executable, &actions, NULL, args, *_NSGetEnviron());
        posix_spawn_file_actions_destroy(&actions);
    }
    close(fds[1]);
    if (result != 0) { close(fds[0]); return -1; }
    helper_pid = pid;
    char buffer[512];
    size_t used = 0;
    for (;;) {
        ssize_t n = read(fds[0], buffer, sizeof buffer);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        size_t room = capacity - 1 - used;
        size_t copy = (size_t)n < room ? (size_t)n : room;
        memcpy(diagnostic + used, buffer, copy);
        used += copy;
    }
    diagnostic[used] = 0;
    close(fds[0]);
    int status;
    while (waitpid(pid, &status, 0) == -1) {
        if (errno != EINTR) { helper_pid = 0; return -1; }
    }
    helper_pid = 0;
    return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
}
