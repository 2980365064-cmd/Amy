// 艾米 Claude 桥接启动器：作为子进程运行 amy_claude.py，使“完全磁盘访问”授权落在本 App 上
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/wait.h>
extern char **environ;
int main(void) {
    char script[1024];
    snprintf(script, sizeof script, "%s/.amy/amy_claude.py", getenv("HOME"));
    char *argv[] = {"/usr/bin/python3", script, NULL};
    pid_t pid; int st;
    if (posix_spawn(&pid, argv[0], NULL, NULL, argv, environ) != 0) return 1;
    waitpid(pid, &st, 0);
    return WIFEXITED(st) ? WEXITSTATUS(st) : 1;
}
