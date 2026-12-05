/*
 * tcc-launcher PROGRAM [args...]: spawn PROGRAM and wait, so TCC credits
 * the launcher. PROGRAM must be the compiled-in TCC_LAUNCHER_PROGRAM.
 */
#include <errno.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

#ifndef TCC_LAUNCHER_PROGRAM
#error "define TCC_LAUNCHER_PROGRAM as a C string: the one absolute program path"
#endif

extern char **environ;

static const char allowed[] = TCC_LAUNCHER_PROGRAM;

static volatile sig_atomic_t child_pid = 0;

static void forward(int sig) {
  if (child_pid > 0) {
    kill((pid_t)child_pid, sig);
  }
}

int main(int argc, char **argv) {
  if (argc < 2) {
    fprintf(stderr, "usage: tcc-launcher %s [args...]\n", allowed);
    return 2;
  }
  /* Exact string match: no PATH search, no symlink resolution. */
  if (allowed[0] != '/' || strcmp(argv[1], allowed) != 0) {
    fprintf(stderr, "tcc-launcher: refusing %s: this launcher runs only %s\n",
            argv[1], allowed);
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

  /* Block the signals until child_pid is set, so none is lost. */
  sigset_t block, old, none;
  sigemptyset(&block);
  sigemptyset(&none);
  for (size_t i = 0; i < sizeof sigs / sizeof sigs[0]; i++) {
    sigaddset(&block, sigs[i]);
  }
  if (sigprocmask(SIG_BLOCK, &block, &old) != 0) {
    perror("tcc-launcher: sigprocmask");
    return 70;
  }

  /* The child starts with an empty mask, not the blocked one. */
  posix_spawnattr_t attr;
  int err = posix_spawnattr_init(&attr);
  if (err == 0) {
    err = posix_spawnattr_setsigmask(&attr, &none);
    if (err == 0) {
      err = posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSIGMASK);
    }
  }
  if (err != 0) {
    fprintf(stderr, "tcc-launcher: spawn attributes: %s\n", strerror(err));
    return 70;
  }

  pid_t pid;
  err = posix_spawn(&pid, allowed, NULL, &attr, &argv[1], environ);
  posix_spawnattr_destroy(&attr);
  if (err != 0) {
    fprintf(stderr, "tcc-launcher: cannot spawn %s: %s\n", allowed, strerror(err));
    return 127;
  }
  child_pid = pid;
  if (sigprocmask(SIG_SETMASK, &old, NULL) != 0) {
    perror("tcc-launcher: sigprocmask");
    return 70;
  }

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
