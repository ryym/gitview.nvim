# Known gaps

For anyone changing the plugin: what is known to be missing, or deliberately left imperfect.

Each entry is a starting point for looking into it, not a full account. The date says when it was
written, and so how far the code may have moved on since.

## Conflicts are shown, not resolved

The conflict view shows the working tree, and resolving is left to editing the file. The merge stages
1–3 in the index are not read.

### Syntax breaks around conflict markers

_Recorded 2026-10-11_

- Syntax is collected from the working tree, which is not valid code around the markers.
- Each stage is valid. Diffing the working tree with `:1:`, `:2:` and `:3:` would let each row take
  its syntax from the stage it came from.

### No keys to take ours or theirs

_Recorded 2026-10-11_

The mixed view is the wrong shape for them:

- An unmerged path has stages 1–3 and no stage 0, so there is no staged layer to show.
- Ours and theirs fork from the base rather than chain as HEAD, index and working tree do.

### Every conflict is listed as `UU`

_Recorded 2026-09-24_

- Only the fact that a path is unmerged is recorded.
- `git ls-files -u` would give the exact pair (`AA`, `DU`, `UD`, ...) and the stages above.

## Changes noticed only on `R`

_Recorded 2026-09-27_

While the tab page stays current, these wait for `R`:

- A file written without going through git.
- A command that moves HEAD without writing the index, such as `git reset --soft`.
- A ref moved in a repository whose refs are a reftable, with no file to watch (recorded 2026-10-18).

## The diff pane reads while a commit runs

_Recorded 2026-12-22_

- The status, the log and the refs are not read during a commit, but the diff pane still reads with
  `git diff`.
- `git diff` refreshes the index under `index.lock` when stat info is stale, and
  `GIT_OPTIONAL_LOCKS=0` does not stop it.
- Rarely, the commit or a hook writing the index then fails on the lock. The message stays, to commit
  again.

## `commit.cleanup=scissors` is not applied

_Recorded 2026-12-22_

- git cuts at the scissors line only for a message it had edited, not one given by `-F`.
- A conflicted merge's `MERGE_MSG` then commits its scissors line and `# Conflicts:` list, unless
  deleted by hand.
- Fixing it means copying git's scissors line, which depends on `core.commentChar`.

## Syntax colors come after the text

Only the rows on screen are colored, once they are drawn; see
[performance.md](performance.md#color-only-the-rows-on-screen). Each entry below names a remedy left out
to keep that simple, until it proves to be needed.

### Colors flicker as rows appear

_Recorded 2026-12-25_

- **On a redraw**, such as staging a hunk: color the first screen before showing it. A file too large to
  parse quickly would have to be left out, or its text would wait for the parse.
- **On scrolling**: color a screen more above and below as well, passing over closed folds.

### A huge file blocks Neovim while it is parsed

_Recorded 2026-12-25_

- Two versions of 50,000 lines of Lua take ~0.6 s, after the text is shown.
- Neovim can parse asynchronously, which might avoid it. This has not been tried.

### Scratch buffers stay as long as the view

_Recorded 2026-12-25_

- Every version in the view is kept whole, with its syntax tree once parsed, until another view is drawn.
- If memory becomes a problem, those of files long off the screen could be freed and made again.

### Rows inside a long block can be miscolored without a parser

_Recorded 2026-12-25_

- Vim's `:syntax` looks back only so many lines for the state a row starts in, as few as 10 for scss,
  so a jump into the middle of a longer comment or an embedded `<style>` can color it as something else.
  So can scrolling to a changed line in one, far below the last changed line colored.
- It is what Vim does in the file's own buffer too.
- `:syntax sync fromstart` would get it right, at 160-350 ms per jump near the end of 5000 lines.

## A slow clean filter blocks Neovim

_Recorded 2026-12-26_

- The diff of a single file is read while Neovim waits, and a file with a clean filter goes through it
  each time. So moving onto such a file in the files pane takes as long as its filter does.
- In a review, each refresh reads the files checked off the same way. When many of them have a filter that
  fails, git is run about twice for each, to tell them from the others: 1.8 s for 200 files.
- Reading in the background, as the diff of a directory is, would avoid both.
