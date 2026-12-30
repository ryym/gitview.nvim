# Goal

Make a manual refresh always bring the commits pane up to date, even when the selected commit is no longer in the history.

# Context

When the history no longer has the selected commit, as after checking out another branch or a rebase in a terminal,
Gitview keeps showing the old commit list, with `(history changed)` in the winbar, until the cursor moves to another row.
Replacing the list would put another commit under the cursor and so change the diff, with nothing the user did
to account for it.

That reasoning fits the refreshes Gitview runs on its own. But a manual refresh is held back the same way,
so pressing `R` appears to do nothing although the user has explicitly asked for the current state.

# What to implement

- A manual refresh (`R` or `:Gitview run refresh`) replaces the commit list even when the selected commit has left
  the history. This includes a list that is already held back when the refresh is requested.
- The cursor then stays on the same row, or moves to the last row if the new list is shorter. The diff shows whatever
  that row now holds. The same row suits an amend or a rebase, where it often holds the rewritten commit.
- It works the same from every pane, the diff included.

What stays as it is:

- A selected commit that is still in the history stays selected, wherever its row has moved.
- Automatic refreshes, and the re-reads after an operation in Gitview such as staging or committing, still hold
  the list back.
- A refresh while looking into a commit keeps showing that commit's files.
