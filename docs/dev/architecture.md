# Architecture

A map for reading the code, for anyone changing the plugin: its parts and the rules
they share. What is known to be missing is in [known gaps](known-gaps.md).

## Premises

Two premises hold up the design:

- **A diff buffer is not valid source code.** It interleaves two versions of a
  file, so no parser can highlight it. Highlights are collected from scratch
  buffers holding each whole version, and replayed as extmarks.
- **A diff buffer's text is source and nothing else.** Line numbers, markers and
  separators are drawn rather than written, so that a yank gives code. Putting
  non-source characters into the buffer is a regression, not a style choice.

The sidebar follows the second as well: a row is a path, or a sha and a subject, and
everything around it is drawn or concealed.

## Parts

| part                        | responsibility                                         |
| --------------------------- | ------------------------------------------------------ |
| `init`, `command`, `config` | The entry points and the configuration                 |
| `actions`, `keymaps`        | What keys can do, and which keys do it                 |
| `ui/session`                | One tab page's state, and redrawing it                 |
| `ui/auto_refresh`           | When a refresh nobody asked for runs                   |
| `ui/list`, `tree`           | A sidebar pane and its rows                            |
| `diff/`                     | Turning versions of files into a drawn view            |
| `git`, `status`             | Every subprocess, and what is uncommitted              |
| `stage`, `index`            | Writing to the index; see [staging](staging.md)        |
| `discard`                   | Throwing away unstaged changes of the working tree     |
| `review`                    | Which files of a review are checked off                |
| `autosquash`                | Folding fixup commits in, by a rebase                  |
| `commit`, `ui/message`      | Committing a message written in the session            |
| `util`, `perf`              | Helpers, and timing; see [performance](performance.md) |

The dependencies run one way:

- **Nothing under `diff/` knows `ui/` exists.**
- **`diff/source` alone reads git and the editor for a view.** It hands the rest of
  `diff/` plain data, so assembling a view looks nothing up for itself.
- **`actions` requires the session only once called**, so that a user's configuration
  can require it without loading the rest. Every key calls an action, so that a user
  can map the same functions.

## How a view is made

For each file:

1. Read the versions to compare.
2. Diff them into a flat list of rows.
3. Load each whole version into a scratch buffer, so that the highlighter sees full
   context rather than a fragment.

Then once for the view, draw the text. Highlights are collected and replayed only for the
rows that reach the screen, right after they do, so the scratch buffers live as long as the
view is shown. Tree-sitter and legacy `:syntax` both produce the same thing, and nothing
downstream knows which ran.

The working tree's version is what `git add` would store for the file, not the bytes on disk.
Line endings and clean filters are then git's to apply, and all versions compare alike. `git.read`
gets it by adding the files to a throwaway index and object database. An unmerged file is the
exception, read as it is on disk.

Three shapes of view replace step 2:

- **Two versions**, for anything committed. Everything downstream takes a range, an old
  revision and a new one, rather than a commit. Which parent a commit is compared with
  is decided in one place.
- **Three versions**, for an uncommitted file: the mixed view. See [below](#the-mixed-view).
- **One version**, for an unmerged file. Its index has no stage 0, so there is no middle
  for a mixed view, and the working tree is what is left to resolve.

### The mixed view

The mixed view diffs HEAD to the index and the index to the working tree. Both diffs share
the index as one side, so every index line is placed by both at once. This is what the rest
relies on:

- **Every row knows where it sits in the index**, which is all that writing back needs.
- **Pairing lines for word diffs stays within one stage.** Across stages it would compare
  HEAD with the working tree, past the index.
- **One layer alone is a projection of these rows**, not a second diff. Building the two-way
  diff directly would give a second path for writing to the index and for finding a row's
  line.

### Rows and folds

- **Not every row stands for a line of a version.** File headers, separators, a commit's
  header and the list of files left out are buffer text too, so that they can be searched and
  yanked. Anything that looks a row up in a version has to check its kind first.
- **Every line of every version is in the buffer.** Unchanged lines are folded rather than
  dropped, so a view's row count follows the size of its files rather than of its diff; see
  [performance](performance.md#folded-rows).
- **Folds are an expression reading the view**, since manual folds would be lost whenever the
  lines are replaced.

## The session

A session is one tab page. It is registered against the tab page and dropped when that closes,
however it closes.

### Panes

A pane is one of the three roles a session gives a window: files, commits or diff. The user
documents call them windows, as users know them; the code and these documents say pane, since
a tab page can hold windows that are no pane, and a pane is told by its buffer.

- **Two list panes rather than two sections of one**, so that a long working tree does not push
  the history off the screen, and each pane carries only the keys that mean something in it.
  What this costs is that neither cursor moves when the focus does, so entering a pane is what
  tells the diff which list it follows.
- **One buffer for the diff, for the life of the session.** A buffer per file would fire the
  `Buf*` autocommands and disturb the alternate buffer and the jumplist on every cursor movement.
  The pane therefore goes back to its start when what it shows changes, and stays put otherwise.
- **What the pane shows is compared by what it names**: a kind and a path or sha. A list index
  will not do, since a refresh can move a file, and one new commit moves every commit below it.
- **The message window is no pane.** Closing a pane closes the session; closing the message window
  drops the message alone.

### Changing the index

After a change everything is rebuilt from git rather than adjusted in place, since the status
letters, the file's versions and which lines count as staged all move together.

The status is read in the background, so the panes show the old index until the read catches up.
Staging from them meanwhile would write that old state back, so the session refuses to stage until
a read has drawn the result.

### Refreshing

A session re-reads the repository on `R`, after changing the index itself, when its tab page is
entered, and when a poll sees the index written. Polls on the refs of the upstream and the
default branch, and on the config, re-read only those refs.

The line none of it may cross is changing what the diff pane shows, since nothing the user did would
account for it:

- **A diff the selection cannot have changed is kept.** A commit or range is named by sha, and a file
  by a path the working tree moves under.
- **A list that no longer names the selected commit is held back** until the cursor leaves that
  commit, since the selection follows the row and another commit would take it.
- **The files pane is allowed to drift.** A file that left the list has nothing left to show.
- **A refresh during a visual selection waits for its end**, as it would take away the lines about to be
  staged.

An automatic refresh that cannot run at once is put off, never dropped: nothing else may come to make
up for it.

While an autosquash or a commit runs, the status, the log and the refs are not read and nothing is
staged, whatever asks, until it ends:

- A rebase half done is not worth drawing, and drawing it would move the lists under the cursor.
- A read or a stage may take the index lock from git or from a hook that writes the index, failing
  the commit. For the same reason neither starts while the status is being read.

### Reviews and ranges

- **A review's ends are fixed by sha when it starts**, or what is committed meanwhile would leave it.
- **The same range can be both reviewed and looked into, and the same commit listed twice**, so which
  list a row is in is part of what the diff pane shows and of the key a cursor position is kept under.
- **During a review the commits pane holds two lists**, the review's commits and the log. Each keeps
  its own cursor, mark and what it looks into while the other is shown, and what is selected always
  belongs to the list shown.
- **A check records what was read, not that something was.** A file that changed is told apart by a
  hash of what the view showed. Whether a file changed is left to git, as a change missed would leave
  unread content marked as read.
- **A range ending at the working tree is read against a copy of the index** with the untracked files
  added, so that git treats them as any other file. The real index is never written for it.
- **An unmerged file in a range ending at the working tree is its conflict**, as a rebase during a
  review leaves it: listed as `U`, shown as the conflict view rather than compared with the old side,
  and not checked off until resolved. `git diff` alone lists it as an ordinary change.

## Invariants

Each of these is guarded by a test. Breaking one is a regression even if everything still looks right.

- Buffer text equals source text, row for row.
- Hunk boundaries match `git diff`.
- No line is emitted twice, and line numbers only increase.
- Highlight ranges stay inside their line and on character boundaries.
- Restricting collection to some rows does not change what those rows get.
- Colors work without `setup()` ever being called.
- Word-level pairing never crosses a file or a stage boundary.
- Unstaging a rename leaves the index equal to HEAD.
- An unmerged path is never written to the index.
- A separator outside an open conflict is not a marker, and a conflict's markers get no syntax.
- A merge shown alone is compared with its automatic merge in a review's list, and otherwise with its
  first parent, saying so.
- A range across a fork is compared, and said to be across one.
- A commit's view reads neither side from the working tree.
- Nothing is staged while a commit or one of its files is selected.
- The diff pane restarts at the top unless it is redrawing the same thing.
- Staging every unstaged row leaves nothing unstaged.
- Rows are never written to the index while whitespace is ignored.
- Rows are staged, unstaged or discarded only from a file still as it was drawn.
- Unchanged lines are folded, never dropped, and an opened fold stays open while the same file is
  redrawn.
- A module a window option can reach through `require` holds no large table; see
  [performance](performance.md#keep-module-state-off-what-vlua-converts).

## Deliberate omissions

Alternatives a reader might reach for, and why they are not used:

- **Parsing `git diff` output instead of using `vim.diff`.** Every version is already in memory as
  lines for highlighting, and `vim.diff` agrees with git on hunk boundaries once `linematch` is off,
  so a parser would add a representation nothing else needs.
- **`linematch` on by default.** It disagrees with `git diff`, and word-level pairing does not need it.
- **`git apply --cached`.** See [staging](staging.md#why-not-a-patch).
- **Committing on writing the message buffer.** `:wa` from another window writes it too, and
  `BufWriteCmd` cannot tell that from `:w` in the message window. `:wq` would also force git to run
  synchronously, blocking Neovim through the hooks.
- **The editor flow of `git commit`, through `GIT_EDITOR`.** It needs a relay that waits for Neovim
  and a git process left waiting, and git commits the index as it was before the editor opened, so
  what is staged while writing would be left out.
- **`FocusGained` as a refresh trigger, and a watcher on the working tree.** See the comments on the
  session's watchers.
