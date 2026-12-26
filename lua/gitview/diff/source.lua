--- Everything a view is built from: which files differ, the contents of each
--- version, and the filetype of each file.
---
--- This is the only part of the pipeline that reads git and the editor. What it
--- hands back is plain data, so `view.build` has nothing left to look up.
local git = require('gitview.git')
local status = require('gitview.status')
local util = require('gitview.util')

local M = {}

--- @class gitview.Source
--- @field path string absolute path
--- @field label string
--- @field name_end integer? see `status.label`
--- @field ft string filetype, resolved here so that building a view needs no
---       editor state
--- @field old_lines string[]
--- @field new_lines string[]
--- @field stored gitview.Stored? what `new_lines` was read as, when it was read
---       from the working tree
--- @field index_lines string[]? given only for a mixed view; see gitview.diff.mixed
--- @field conflicted true? an unmerged file, shown as `new_lines` has it rather
---       than as a diff; see gitview.diff.conflict
--- @field old_rev string? the revision `old_lines` was read from, as git names
---       it: `HEAD` or a commit. nil when there is none to name: a root commit
---       has no old side, and a conflicted file only the working tree's.
--- @field new_rev string? the commit `new_lines` was read from; nil for the
---       working tree

--- @param path string
--- @return string filetype
function M.filetype_of(path)
  local buf = vim.fn.bufnr(path)
  if buf ~= -1 and vim.bo[buf].filetype ~= '' then
    return vim.bo[buf].filetype
  end
  return vim.filetype.match({ filename = path }) or ''
end

--- The repository Gitview acts on, as `git.current_root` finds it, saying so
--- when there is none.
--- @return string? root
function M.repo_root()
  local root = git.current_root()
  if not root then
    util.warn('not inside a git repository')
  end
  return root
end

--- @class gitview.Skipped paths left out of a view, by why they were
--- @field binary string[]
--- @field unreadable? {path:string, err:string}[] files of the working tree git
---        could not read
--- @field conflicts? {path:string, kind:string}[] paths of a merge that
---        conflicted and were left as git left them, so that they have no diff
---        to show; `kind` as `gitview.Remerge` names it

--- A `Skipped` with every group empty: what the error paths report, and what
--- `partition_showable` starts from.
--- @return gitview.Skipped
local function no_skipped()
  return { binary = {} }
end

--- Split a change list into the files that can be shown and those that cannot.
---
--- @generic T: {binary:boolean, path:string}
--- @param entries T[]
--- @return T[] wanted
--- @return gitview.Skipped skipped
local function partition_showable(entries)
  local wanted, skipped = {}, no_skipped()
  for _, e in ipairs(entries) do
    if e.binary then
      skipped.binary[#skipped.binary + 1] = e.path
    else
      wanted[#wanted + 1] = e
    end
  end
  return wanted, skipped
end

--- Take the files that could not be read out of `sources`, and list them.
--- @param sources gitview.Source[]
--- @param root string
--- @param skipped gitview.Skipped changed in place
--- @return gitview.Source[] readable
local function drop_unreadable(sources, root, skipped)
  local readable, unreadable = {}, {}
  for _, src in ipairs(sources) do
    local err = src.stored and src.stored.err
    if err then
      unreadable[#unreadable + 1] = { path = vim.fs.relpath(root, src.path) or src.path, err = err }
    else
      readable[#readable + 1] = src
    end
  end
  skipped.unreadable = unreadable
  return readable
end

--- Read an unmerged file from disk as it is. What git would store is of no use
--- for one: its lines are there to be edited, and a clean filter can take the
--- conflict markers away.
--- @param path string absolute
--- @return gitview.Stored
local function read_conflict(path)
  local stat = vim.uv.fs_stat(path)
  if not stat or stat.type == 'directory' then
    return { lines = {} }
  end
  local f, err = io.open(path, 'rb')
  if not f then
    return { lines = {}, err = err }
  end
  local text = f:read('*a') or ''
  f:close()
  return { lines = git.blob_lines(text) }
end

--- Read the two versions of every change in a range: the file as the old side
--- had it, and as the new side left it.
---
--- A committed side is read from the object database, never from the working
--- tree, which may no longer have the file at all. Only a range ending at the
--- working tree reads it, and then for the new side alone. An unmerged file
--- there is read as its conflict, as `for_entry` reads one.
---
--- @param range gitview.Range
--- @param changes gitview.Change[] not binary; those have nothing to read
--- @param root string repository root
--- @return gitview.Source[]
local function range_sources(range, changes, root)
  -- One `git cat-file` for every version: a process per file is what makes a
  -- large diff slow, not the diffing itself. A version the file does not have is
  -- left out of the request rather than asked for under a spec that would
  -- resolve to something else. A root commit adds every file it lists, so the
  -- old side it does not have is never named.
  local specs, old_spec, new_spec = {}, {}, {}
  local worktree = {}
  for i, c in ipairs(changes) do
    if range.old and c.status ~= 'A' and c.status ~= 'U' then
      specs[#specs + 1] = ('%s:%s'):format(range.old, c.old_path)
      old_spec[i] = #specs
    end
    if range.new and c.status ~= 'D' then
      specs[#specs + 1] = ('%s:%s'):format(range.new, c.path)
      new_spec[i] = #specs
    elseif c.status ~= 'D' and c.status ~= 'U' then
      worktree[#worktree + 1] = c.path
    end
  end
  local blobs, stored = git.read(specs, worktree, root)

  local sources = {}
  for i, c in ipairs(changes) do
    local path = vim.fs.joinpath(root, c.path)
    local label, name_end = status.change_label(c)
    -- Show an unmerged file as its conflict rather than compared with the old
    -- side, where its markers would pass for lines added.
    local conflicted = c.status == 'U' or nil
    local file
    if not range.new then
      file = conflicted and read_conflict(path) or stored[c.path] or { lines = {} }
    end
    sources[#sources + 1] = {
      path = path,
      label = label,
      name_end = name_end,
      ft = M.filetype_of(path),
      old_lines = old_spec[i] and blobs[old_spec[i]] or {},
      new_lines = file and file.lines or new_spec[i] and blobs[new_spec[i]] or {},
      stored = file,
      conflicted = conflicted,
      old_rev = not conflicted and range.old or nil,
      new_rev = range.new,
    }
  end
  return sources
end

--- Every file a range changed, in one view.
--- @param range gitview.Range
--- @param root string repository root
--- @param untracked string[]? passed on to `git.changed_between`
--- @return gitview.Source[]? sources
--- @return gitview.Skipped skipped
--- @return gitview.GitError? err
function M.for_range(range, root, untracked)
  local changes, err = git.changed_between(range, root, untracked)
  if not changes then
    return nil, no_skipped(), { what = 'git diff ' .. (range.new or range.old), stderr = err or '' }
  end
  local wanted, skipped = partition_showable(changes)
  return drop_unreadable(range_sources(range, wanted, root), root, skipped), skipped
end

--- One change of a range, for a view showing a single file.
--- @param range gitview.Range
--- @param change gitview.Change
--- @param root string repository root
--- @return gitview.Source? source nil when there is nothing to read
function M.for_range_change(range, change, root)
  if change.binary then
    return nil
  end
  return range_sources(range, { change }, root)[1]
end

--- Read the versions of every entry: HEAD, the index and the working tree. One
--- diff over all three can show what is staged and what is not at the same time,
--- which is why this differs from the two versions a range has.
---
--- A version the file does not have is empty: an untracked file has neither of
--- the first two, a staged deletion has no index version, and a file deleted
--- from the working tree has no third.
---
--- An unmerged entry has the working tree's alone, conflict markers and all. Its
--- index holds the merge stages and no stage 0, so there is no middle for a
--- mixed view, and HEAD has nothing to say about how the merge went.
---
--- @param entries gitview.StatusEntry[] not binary; those have nothing to read
--- @param root string repository root
--- @return gitview.Source[] sources in the order of `entries`
local function sources_of(entries, root)
  -- As in `range_sources`, a version that does not exist is left out of the
  -- request.
  local specs, head_spec, index_spec = {}, {}, {}
  local worktree = {}
  for i, e in ipairs(entries) do
    if e.head_path and not e.conflicted then
      specs[#specs + 1] = 'HEAD:' .. e.head_path
      head_spec[i] = #specs
    end
    if status.in_index(e) then
      specs[#specs + 1] = git.index_spec(e.path)
      index_spec[i] = #specs
    end
    if status.has_unstaged(e) and not status.is_deleted(e) and not e.conflicted then
      worktree[#worktree + 1] = e.path
    end
  end
  local blobs, stored = git.read(specs, worktree, root)

  local sources = {}
  for i, e in ipairs(entries) do
    local path = vim.fs.joinpath(root, e.path)
    local index_lines = index_spec[i] and blobs[index_spec[i]] or {}
    -- an unchanged working tree is the index, which spares a read
    local file
    if e.conflicted then
      file = read_conflict(path)
    elseif status.has_unstaged(e) then
      file = stored[e.path] or { lines = {} }
    end
    local label, name_end = status.label(e)
    local source = {
      path = path,
      label = label,
      name_end = name_end,
      ft = M.filetype_of(path),
      old_lines = head_spec[i] and blobs[head_spec[i]] or {},
      new_lines = file and file.lines or index_lines,
      stored = file,
    }
    if e.conflicted then
      source.conflicted = true
    else
      source.index_lines = index_lines
      source.old_rev = 'HEAD'
    end
    sources[i] = source
  end
  return sources
end

--- Every entry's versions, for one view of everything uncommitted: three for
--- most, and the working tree's alone for an unmerged one. The sources are in
--- the order of `entries`.
--- @param entries gitview.StatusEntry[]
--- @param root string repository root
--- @return gitview.Source[] sources
--- @return gitview.Skipped skipped
function M.for_entries(entries, root)
  local wanted, skipped = partition_showable(entries)
  return drop_unreadable(sources_of(wanted, root), root, skipped), skipped
end

--- One entry's versions, for a view showing a single file. As in `for_entries`,
--- an unmerged entry has only the working tree's.
--- @param entry gitview.StatusEntry
--- @param root string repository root
--- @return gitview.Source? source nil for a binary file, which has nothing to read
function M.for_entry(entry, root)
  if entry.binary then
    return nil
  end
  return sources_of({ entry }, root)[1]
end

return M
