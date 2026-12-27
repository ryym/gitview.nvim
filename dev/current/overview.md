# Goal

Make the code behind the commits pane easier to change. As features have been added, changes have come to take
longer and to draw more review findings, and one cause is rules that a change has to follow but the code does
not show. This work removes one of them: that what a row compares is worked out again in several places, which
must agree even when the mark or the rows change in between.

# Context

What the diff shows for a row of the commits pane depends on several things: the row, the mark a range starts
from, whether the row is a merge or the working tree, and which list the pane shows (the log, or the commits
of a review).

The code works this out again each time it needs a part of the answer: the two ends, the label, the note in the
winbar, whether the view has been read before, and what to show while it is being read. Someone changing it
has to know two things that nothing tells them:

- **The answer can change halfway.** A view is read in the background, and the user can clear the mark or a
  refresh can move the rows meanwhile. The parts worked out later then belong to another comparison. It has
  been missed before, and is made up for by reading a view from the start again whenever a refresh keeps it
  selected.
- **A new kind of comparison has to be added in several places.**

# What to implement

- What a row compares is decided in one place, as one value. It holds all that the reading and the drawing need
  to know about the comparison.
- Once a view has started being read, the result does not depend on the mark, the rows or the list shown.
- A view still selected after a refresh goes on being read, rather than being started over.
- Looking into a range and starting a review take what they compare from the same place.

What a merge is compared with in a review can only be told by running git. That part is still settled while the
view is read, and until then the comparison says that it is not known yet.

## What must stay the same

- What each row compares, its label, and its note. The one exception is a range between two commits with the same
  parent: it shows no commit header, like any other range, where it used to show that of the newer commit.
- What is shown while a view is being read, and drawing one read before without a placeholder.
- The time to show a view.

## Out of scope

- How the state of the two lists of the commits pane is held.
- Views of the uncommitted files, and of the files in a range being looked into.
