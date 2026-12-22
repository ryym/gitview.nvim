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
