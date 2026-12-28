/* SPDX-License-Identifier: MPL-2.0 */
/* LD_PRELOAD inheritance across fork/exec. */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <sys/wait.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc < 2) return 2;
    const char *env = getenv("LD_PRELOAD");
    printf("parent LD_PRELOAD=%s\n", env ? env : "(null)");
    pid_t p = fork();
    if (p == 0) {
        execl(argv[1], argv[1], argv[2], (char *)NULL);
        _exit(127);
    }
    int st = 0;
    waitpid(p, &st, 0);
    return WIFEXITED(st) && WEXITSTATUS(st) == 0 ? 0 : 1;
}