/*
 * tcc-launcher /abs/program [args...]: spawn the program and wait.
 * Stays the parent so TCC credits it. No exec, no PATH search.
 */
#include <errno.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

static volatile sig_atomic_t child_pid = 0;

static void forward(int sig) {
  if (child_pid > 0) {
    kill((pid_t)child_pid, sig);
  }
}

int main(int argc, char **argv) {
  if (argc < 2 || argv[1][0] != '/') {
    fprintf(stderr, "usage: tcc-launcher /abs/path/to/program [args...]\n");
    return 2;
  }

  struct sigaction sa;
  memset(&sa, 0, sizeof sa);
  sa.sa_handler = forward;
  sigemptyset(&sa.sa_mask);
  const int sigs[] = {SIGTERM, SIGINT, SIGHUP};
  for (size_t i = 0; i < sizeof sigs / sizeof sigs[0]; i++) {
    if (sigaction(sigs[i], &sa, NULL) != 0) {
      perror("tcc-launcher: sigaction");
      return 70;
    }
  }

  pid_t pid;
  int err = posix_spawn(&pid, argv[1], NULL, NULL, &argv[1], environ);
  if (err != 0) {
    fprintf(stderr, "tcc-launcher: cannot spawn %s: %s\n", argv[1], strerror(err));
    return 127;
  }
  child_pid = pid;

  int status = 0;
  while (waitpid(pid, &status, 0) < 0) {
    if (errno != EINTR) {
      perror("tcc-launcher: waitpid");
      return 70;
    }
  }
  if (WIFEXITED(status)) {
    return WEXITSTATUS(status);
  }
  if (WIFSIGNALED(status)) {
    return 128 + WTERMSIG(status);
  }
  return 70;
}
