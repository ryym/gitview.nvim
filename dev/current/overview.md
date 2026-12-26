# Goal

Show and stage the working tree as git would store it, so that a file with CRLF line endings, among
others, shows only the lines that changed and keeps its contents when some of them are staged.

# Context

Git can store a file differently from what is on disk. It may convert line endings (`core.autocrlf`,
the `text` attribute) or run a clean filter such as Git LFS's.

Gitview compares the stored contents of HEAD and the index with lines it reads from the disk itself.
That reading always drops the `\r` of CRLF line endings, whatever git would do. For a file committed
with CRLF:

- Changing one line shows every line as changed.
- Staging lines writes LF into the index for the whole file, and the file still differs afterwards.

A byte order mark is dropped the same way, and a symlink is shown as the file it points to.

The rules for what git converts depend on the config, the attributes and what the index already has.
So rather than imitate them, let git do the conversion, and read the result.

# What to implement

- The working tree's side of a diff is what `git add` would store for the file. This applies to every
  view that shows the working tree, including reviews. A file with an unresolved conflict is the
  exception. It is shown as it is on disk, since that is what is left to edit.
- Staging and unstaging lines leaves the other lines of the file as they are in the index, down to
  their line endings.
- Showing a diff changes neither the index nor the repository's objects.

## Changes in behavior

- A file whose line endings alone changed shows them as changed lines, when git would store the change.
  It had an empty diff.
- `\r` appears as `^M` wherever the stored contents have it. It is not hidden, as in `git diff`.
- A changed symlink shows the path it points to.
- Clean filters run each time a file is shown, as they do for `git diff`.

## When git cannot read a file

A file git fails to add, such as an unreadable one or one whose required filter fails, is reported as
such. It is never shown as unchanged, and does not keep other files from being shown.

## Discarding lines

Lines can be discarded only when the file on disk is the same as what git stores for it. Otherwise
it is refused, and the whole file can be discarded instead. This is already so for a file git converts
on checkout, and now also covers one it converts only when adding, as with `core.autocrlf=input`.

## Out of scope

- A file without a final newline still gains one in the index when some of its lines are staged.
- Reading a single file in the background, to keep a slow filter from blocking.
