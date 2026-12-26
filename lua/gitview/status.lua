--- What is uncommitted, as one entry per file.
---
--- The file list shows a file once whatever it has changed, the way
--- `git status --short` does, rather than once under "staged" and again under
--- "unstaged". A file can differ from HEAD in the index, in the working tree,
--- or both, so each entry carries a status letter for each side; the diff for
--- an entry is always built from all three versions and needs no such split.
local git = require('gitview.git')

local M = {}

--- The letter `git status --short` prints for a side that has not changed.
local UNCHANGED = ' '

--- Both letters of an untracked file. git prints `??`, and the file exists in
--- neither HEAD nor the index, so no other pair would describe it.
local UNTRACKED = '?'

--- The status letter `git diff` gives an unmerged path, and the letter printed
--- for one here.
---
--- git tells seven pairs apart — `UU`, `AA`, `DU`, `UD`, `AU`, `UA`, `DD` — by
--- which of the three merge stages the index holds. Only the fact that the path
--- is unmerged is recorded, so all of them are shown as `UU`.
local UNMERGED = 'U'

--- @class gitview.StatusEntry
--- @field path string repo-relative, as the index and the working tree name it
--- @field head_path string? repo-relative in HEAD; nil for a file HEAD lacks
--- @field index_status string one character, as `git status --short` prints X
--- @field worktree_status string one character, as it prints Y
--- @field binary boolean no diff can be shown
--- @field conflicted boolean an unresolved merge, shown as its working tree has
---        it rather than as a diff. Writing to the index would discard the
---        merge stages.

--- Build the entries from three listings.
---
--- Kept apart from reading git so that the joining rules can be tested against
--- listings that would be tedious to arrange in a real repository.
---
--- A file can appear in both change lists. `git diff` compares the index with
--- the working tree and names paths as the *index* has them, so a rename staged
--- but then edited again is `old -> new` in the first list and `new` in the
--- second: the index path is the only key both agree on.
---
--- @param staged gitview.Change[] HEAD -> index
--- @param unstaged gitview.Change[] index -> working tree
--- @param untracked string[] paths git is not tracking
--- @return gitview.StatusEntry[] sorted by path
function M.entries(staged, unstaged, untracked)
  local entries, by_path = {}, {} --- @type gitview.StatusEntry[], table<string, gitview.StatusEntry>

  local function add(e)
    entries[#entries + 1], by_path[e.path] = e, e
    return e
  end

  for _, c in ipairs(staged) do
    add({
      path = c.path,
      head_path = c.status ~= 'A' and c.old_path or nil,
      index_status = c.status,
      worktree_status = UNCHANGED,
      binary = c.binary,
      conflicted = c.status == UNMERGED,
    })
  end

  for _, c in ipairs(unstaged) do
    local e = by_path[c.old_path]
    if not e then
      -- nothing staged, so HEAD and the index agree on this path
      e = add({
        path = c.old_path,
        head_path = c.old_path,
        index_status = UNCHANGED,
        worktree_status = UNCHANGED,
        binary = false,
        conflicted = false,
      })
    end
    e.worktree_status = c.status
    e.binary = e.binary or c.binary
    e.conflicted = e.conflicted or c.status == UNMERGED
  end

  for _, path in ipairs(untracked) do
    add({
      path = path,
      head_path = nil,
      index_status = UNTRACKED,
      worktree_status = UNTRACKED,
      binary = false,
      conflicted = false,
    })
  end

  -- An unmerged path is reported by both listings, the second of which would
  -- otherwise leave an ordinary letter on the working tree side.
  for _, e in ipairs(entries) do
    if e.conflicted then
      e.index_status, e.worktree_status = UNMERGED, UNMERGED
    end
  end

  table.sort(entries, function(a, b)
    return a.path < b.path
  end)
  return entries
end

--- Whether the index differs from HEAD for this entry.
---
--- An untracked file is in neither, so it counts as unstaged only. Both letters
--- are `?` for it, which is why the test is not simply "not unchanged".
---
--- An unmerged path is not staged either. Its index holds the merge stages but
--- no stage 0, so there is no version of it that a commit would take, and
--- nothing to compare with HEAD. Its working tree side still counts.
---
--- @param e gitview.StatusEntry
--- @return boolean
function M.has_staged(e)
  local x = e.index_status
  return x ~= UNCHANGED and x ~= UNTRACKED and x ~= UNMERGED
end

--- Whether the working tree differs from the index for this entry.
--- @param e gitview.StatusEntry
--- @return boolean
function M.has_unstaged(e)
  return e.worktree_status ~= UNCHANGED
end

--- Whether git is tracking the file at all.
--- @param e gitview.StatusEntry
--- @return boolean
function M.is_untracked(e)
  return e.index_status == UNTRACKED
end

--- Whether the working tree no longer has the file, so its new version is no
--- lines rather than something to read from disk.
--- @param e gitview.StatusEntry
--- @return boolean
function M.is_deleted(e)
  -- Count a moved file too: it is listed under its old path when the new one was
  -- added with `git add -N`.
  return e.worktree_status == 'D' or e.worktree_status == 'R'
end

--- Whether the file is in the working tree and the index has no contents of it.
--- @param e gitview.StatusEntry
--- @return boolean
function M.is_new(e)
  -- Count a file added with `git add -N` too, which the index has as empty.
  return M.is_untracked(e) or e.worktree_status == 'A'
end

--- Whether the index holds a version of the file that can be read.
---
--- Derived from the letter rather than recorded alongside it, so that the two
--- cannot disagree: a staged deletion leaves the index with no version, an
--- untracked file was never in it, and an unmerged path has the three merge
--- stages but no stage 0, which is the only one anything can be read from.
---
--- @param e gitview.StatusEntry
--- @return boolean
function M.in_index(e)
  local x = e.index_status
  return x ~= 'D' and x ~= UNMERGED and x ~= UNTRACKED
end

--- How much of a file to look at before calling it text. This is git's own
--- rule, and using a different one would disagree with the `binary` flag that
--- `git diff --numstat` gives every tracked file.
local SNIFF_BYTES = 8000

--- Whether a file looks binary, by the presence of a NUL byte near its start.
---
--- Tracked files are classified by git itself, but an untracked file is never
--- named by `git diff`, so there is nothing to read the answer from.
---
--- @param path string absolute path
--- @return boolean
function M.looks_binary(path)
  -- Take a symlink for text, since git stores the path it points to.
  local stat = vim.uv.fs_lstat(path)
  if stat and stat.type == 'link' then
    return false
  end
  local f = io.open(path, 'rb')
  if not f then
    return false
  end
  local head = f:read(SNIFF_BYTES) or ''
  f:close()
  return head:find('\0', 1, true) ~= nil
end

--- Every uncommitted change in the repository.
--- @param root string repository root
--- @return gitview.StatusEntry[]? entries
--- @return gitview.GitError? err
function M.list(root)
  local staged, staged_err = git.changed_staged(root)
  if not staged then
    return nil, { what = 'git diff --cached', stderr = staged_err or '' }
  end
  local unstaged, unstaged_err = git.changed_unstaged(root)
  if not unstaged then
    return nil, { what = 'git diff', stderr = unstaged_err or '' }
  end
  local untracked, untracked_err = git.untracked(root)
  if not untracked then
    return nil, { what = 'git ls-files --others', stderr = untracked_err or '' }
  end

  local entries = M.entries(staged, unstaged, untracked)
  for _, e in ipairs(entries) do
    if e.index_status == UNTRACKED then
      e.binary = M.looks_binary(vim.fs.joinpath(root, e.path))
    end
  end
  return entries
end

--- The name to show for an entry. A rename is the one case where the file has
--- two names worth printing, and it names the file as it is now first, as
--- `new.lua <- old.lua`: that is the name to look for, and where it came from
--- is a note on it.
--- @param e gitview.StatusEntry
--- @return string label
--- @return integer? name_end a rename's only: where the name ends in `label`,
---         for what shows the note apart from it
function M.label(e)
  if e.head_path and e.head_path ~= e.path then
    return ('%s <- %s'):format(e.path, e.head_path), #e.path
  end
  return e.path
end

--- The same for a change, which names its two sides differently. Both labels
--- live here because the list, a view's file header and the notice shown in
--- place of a diff all have to agree on what a file is called.
--- @param c gitview.Change
--- @return string label
--- @return integer? name_end
function M.change_label(c)
  if c.status == 'R' or c.status == 'C' then
    return ('%s <- %s'):format(c.path, c.old_path), #c.path
  end
  return c.path
end

return M
