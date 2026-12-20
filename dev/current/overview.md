# Goal

Write a commit message and commit, or amend HEAD, without leaving the session: a message window opens
above the diff, and an action commits what is written there.

# Context

Staging is done in Gitview, but committing still means leaving the session for a terminal, where the
diff just staged is no longer in view. A message window inside the tab page keeps the diff beside the
message, and lets more be staged while it is open.

## Decisions

- **A commit is confirmed by an action, not by writing the buffer.**
  - Committing on write would commit a half-written message on `:wa` from another window:
    `BufWriteCmd` cannot tell that from `:w` in the message window.
  - It would also force running git synchronously, since `:wq` quits right after writing. Neovim
    would block during hooks.
  - What is lost is the `:wq` habit. `:w` only says how to commit, and closes nothing.
- **The real `git commit` editor flow (`GIT_EDITOR`) is not used.** It needs a relay waiting on
  Neovim and a git process to look after, and git commits the index as it was before the editor
  opened, so staging more while writing would not count.
- **The result matches the CLI.** With `-F`, git defaults cleanup to `whitespace` and keeps `#`
  lines, unlike after an editor, so `strip` is passed unless `commit.cleanup` says otherwise.
- **No drafts.** A message lives as long as its window. A modified one is kept from `:q` the way any
  unsaved buffer is, which is why the buffer is not `nofile`: Neovim drops those silently.
- **The status, the log and the refs are not read, and nothing is staged, while a commit runs.** A
  read may hold the index lock and fail the commit, or a hook (such as lint-staged re-adding files)
  that writes the index. For the same reason a commit is refused while the status is being read, as
  an autosquash is.
- **git runs with no controlling terminal** (setsid). Otherwise a hook could open Neovim's terminal
  and hang waiting for input, or take keystrokes. It also makes git and its hooks one process group,
  which is what aborting signals.
- **An amend is refused when HEAD moved since the window opened** (a commit made elsewhere, an
  autosquash), or it would rewrite another commit's message.

## Accepted limitations

- `commit.template` and `commit.verbose` have no effect, and what `prepare-commit-msg` writes is not
  seen.
- Interactive hooks fail, and so does a pinentry asking in the terminal. A GUI pinentry works.
- An amend takes whatever is staged, even when only the message was meant to change.
- While a modified message window is open, every `:wa` says how to commit.
- Panes are not updated during a long hook; they are read again when it ends.
- Aborting sends `SIGTERM` only, never `SIGKILL`, which would leave the index lock behind. What a
  hook already changed in the working tree or index stays changed.
- A commit still running goes on when its window, the session or Neovim closes. Once Neovim has
  exited, a hook writing output may die of `SIGPIPE`, and nobody sees the result.
- During a review the files pane lists the review's files, so what is staged is not visible there.
  Committing is still allowed: the review's ends are fixed by sha.
