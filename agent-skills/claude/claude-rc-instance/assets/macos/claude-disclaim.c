/*
 * claude-disclaim: run a program as its own responsible process for macOS
 * privacy (TCC) checks.
 *
 * A process started under the launchd-owned tmux server inherits tmux as its
 * responsible process, so every Full Disk Access, App Data or Local Network
 * check made by `claude rc` and the sessions it spawns is charged to
 * /opt/homebrew/bin/tmux (ad-hoc signed, identified by its hash), and grants
 * given to Claude Code never apply. Spawning with the responsibility disclaim
 * flag makes the child answer for itself, the way Terminal.app and Claude
 * Code's own background daemon start their sessions.
 *
 * The launcher stays as the parent, forwards signals and exits with the
 * child's status, so the supervisor loop sees the same exit codes.
 *
 * Build: cc -O2 -o ~/.local/bin/claude-disclaim claude-disclaim.c
 *        codesign -s - -f ~/.local/bin/claude-disclaim
 */
#include <errno.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;
int responsibility_spawnattrs_setdisclaim(posix_spawnattr_t *attrs, int disclaim);

static pid_t child;

static void forward(int sig) {
  if (child > 0) kill(child, sig);
}

int main(int argc, char **argv) {
  if (argc < 2) {
    fprintf(stderr, "usage: %s program [args...]\n", argv[0]);
    return 64;
  }
  posix_spawnattr_t attrs;
  posix_spawnattr_init(&attrs);
  if (responsibility_spawnattrs_setdisclaim(&attrs, 1) != 0) {
    perror("claude-disclaim: setdisclaim");
    return 70;
  }
  int sigs[] = {SIGHUP, SIGINT, SIGTERM, SIGQUIT, SIGUSR1, SIGUSR2, SIGWINCH, SIGCONT};
  for (unsigned i = 0; i < sizeof sigs / sizeof *sigs; i++) signal(sigs[i], forward);
  int err = posix_spawnp(&child, argv[1], NULL, &attrs, argv + 1, environ);
  if (err) {
    fprintf(stderr, "claude-disclaim: %s: %s\n", argv[1], strerror(err));
    return 127;
  }
  int status;
  while (waitpid(child, &status, 0) < 0 && errno == EINTR) {
  }
  if (WIFSIGNALED(status)) {
    signal(WTERMSIG(status), SIG_DFL);
    kill(getpid(), WTERMSIG(status));
  }
  return WIFEXITED(status) ? WEXITSTATUS(status) : 1;
}
