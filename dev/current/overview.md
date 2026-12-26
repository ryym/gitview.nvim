# Goal

Have one mechanism decide when an open Gitview reads the repository again and what becomes of the result, so
that its panes cannot stay out of date or stop responding, and a new feature gets this right without having
to know about it.

# Context

A session is one open Gitview: the tab page `:Gitview` opens for a repository, with its panes (the changed
files, the commits and the diff) and what is selected in them. It lasts until the tab page is closed.

A session reads the repository in the background and draws the result later. It is read again after the
session changes something, on request, when its tab page is entered, and when another process writes the
index.

Each part of the session that takes part in this keeps its own flags, and has to remember to set and clear
them. Several bugs come from one being missed:

- **An error during a background read blocks the session.** It goes on taking itself to be reading, so later
  reads or operations never happen.
- **A commit stays at `(loading…)`** when an automatic refresh ends while it is being read. It is only shown
  after moving to another row and back.
- **A change made elsewhere is missed** when it is noticed within 300 ms of another refresh.
- **A change made elsewhere is missed** when it is noticed during a visual selection, and leaving the
  selection does not make up for it.
- **A file opens at its top instead of where it was left** when moving to it right after discarding lines of
  another file.

# What to implement

## Background work always ends

Whether it succeeds or fails, the session can be used again afterwards. This covers reading the status,
reading a view, autosquash and commit. An error is reported rather than leaving the panes as if still
loading.

A view that is still selected when its read ends is drawn, whatever was refreshed meanwhile.

## A needed refresh is never lost

When an automatic refresh cannot run at once, it is put off rather than dropped:

- Soon after another refresh, it runs once the interval has passed.
- During a visual selection, it runs when the selection ends. The lines being selected still do not change
  under the cursor.

Refreshes put off together are run as one. Entering a tab page repeatedly still does not read the
repository each time.

After the session itself changes the index or the working tree, staging and discarding are refused until the
panes have been read again, as they are now.

## Starting at the top after a discard

A file shown before opens where it was left. The exception is after discarding the last change of a file:
the file leaves the list, and the one that takes its place opens at its top. Otherwise the cursor could land
on a change there, and pressing the same key again would discard it unseen.

Only that file opens at its top. A file the user moves to opens where it was left, also right after a
discard.

## Out of scope

- A commit made elsewhere that is missed because it moves HEAD without writing the index afterwards.
- Reading less when nothing has changed.
