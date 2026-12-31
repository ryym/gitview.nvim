# Goal

Let the user commit the staged changes as a fixup of HEAD with one key.

# Context

Gitview can commit (`cc`), amend HEAD (`ca`), and fold `fixup!` commits into the commits they name (`A`), but it
cannot make a `fixup!` commit. The user has to leave Gitview for that, or type the message by hand in the
message window.

A fixup is useful where an amend is not wanted yet, such as to keep a correction apart from the commit it
corrects until it has been reviewed.

# What to implement

A new action, `commit_fixup`, mapped to `cf` in the files, commits and diff panes. It commits what is staged as
`git commit --fixup=HEAD` does.

- It commits at once, with neither a message window nor a confirmation: the message is always
  `fixup! <subject of HEAD>`, and the commit is easy to undo.
- It runs in the background as other commits do. The commit made is reported and the panes are refreshed.
- When git fails, such as with nothing staged or by a failing hook, its error is shown.

It is refused, saying why, when:

- there is no HEAD
- a merge is in progress, as the commit would conclude the merge
- a message window is open, so that the message being written is not affected
- another operation is under way, including a commit

README.md gets the key in its table of actions and a mention in the section on committing.

## Out of scope

- A fixup of a commit other than HEAD.
- `--fixup=amend` and `--fixup=reword`.
- A key to abort a fixup under way. The `commit` action already offers to abort any commit under way.
