# Goal

Discard unstaged changes without leaving the session.

# Context

Changes can be staged and unstaged in Gitview, but throwing one away still means editing the file or
running `git restore` elsewhere.

# What to implement

| key  | action         | pane  | what it discards                             |
| ---- | -------------- | ----- | -------------------------------------------- |
| `dd` | `discard`      | files | the files or directories selected            |
| `dd` | `discard`      | diff  | the line under the cursor, or those selected |
| `dh` | `discard_hunk` | diff  | the hunk                                     |

- Only unstaged changes are discarded, even in a hunk that has staged ones too. So the lines to keep
  can be staged, and the rest of the hunk discarded.
- Discarding an untracked file deletes it.
- Lines can be discarded while whitespace is ignored, unlike staging: the hidden whitespace changes
  just stay in the file. Discarding the whole file discards them too.

## Confirmation

There is no undo, but asking every time would get in the way. It is asked only when:

- an untracked file would be deleted, including by discarding all of its lines
- several files would be discarded at once

## When it is refused

In addition to where staging is refused, such as during a review:

- The file has an unresolved conflict or unsaved changes in Neovim. One such file among several
  refuses them all.
- Only staged changes are shown, so what would be discarded is not on screen.
- Something else is now in the place of a deleted file, and restoring the file would remove it.
- It is a directory of its own: a submodule, or a repository inside this one.
- For lines and hunks, the file has changed since the diff was read.
- For lines and hunks, git converts the file on checkout (`autocrlf`, a smudge filter), so lines of
  the index cannot be put into it as they are.
