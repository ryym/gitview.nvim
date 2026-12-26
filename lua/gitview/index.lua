--- Writing part of a file's changes into the git index, and choosing the rows
--- to stage, unstage or discard.
---
--- No patch is produced anywhere here. The rest of the plugin never generates
--- unified diff text: it reads blobs into line arrays and hands them to
--- `vim.diff`. The index is written the same way it is read — the new contents
--- are assembled as lines, hashed, and the index entry pointed at the result.
--- That keeps the concepts already in the pipeline and nothing else.
local git = require('gitview.git')

local M = {}

--- What the index records for a file no filter has anything to say about.
local DEFAULT_MODE = '100644'
local EXEC_MODE = '100755'
local LINK_MODE = '120000'

--- @alias gitview.RowOp 'stage'|'unstage'|'discard'

--- Which layers of a mixed view each operation takes. An `index` row is a staged
--- addition and an unstaged deletion at once, so every operation takes it.
local MOVES = {
  stage = { unstaged = true, index = true },
  unstage = { staged = true, index = true },
  discard = { unstaged = true, index = true },
}

--- The rows of a stage, unstage or discard, out of the rows on display.
---
--- Rows come back in display order, which is what keeps several insertions at
--- one index position in the order they are read on screen.
---
--- @param lines gitview.Line[] the view's rows
--- @param first integer 1-based row
--- @param last integer 1-based row, inclusive
--- @param op gitview.RowOp
--- @return gitview.Line[]
function M.selection(lines, first, last, op)
  local moves = MOVES[op]
  local out = {}
  for row = math.max(first, 1), math.min(last, #lines) do
    local l = lines[row]
    if l.stage and moves[l.stage] and l.index_pos then
      out[#out + 1] = l
    end
  end
  return out
end

--- The rows of the change the cursor is in.
---
--- A hunk of a mixed view is a run of added and deleted rows: `mixed.fold` marks
--- one wherever such a run begins, and a run is bounded by context or by the end
--- of the file's rows. Walking out from the cursor finds the same run without
--- having to match a row against `hunk_rows` and guess where it ends.
---
--- @param lines gitview.Line[]
--- @param row integer 1-based
--- @return integer? first nil when the cursor is not on a changed row
--- @return integer? last
function M.hunk_at(lines, row)
  local function changed(i)
    local l = lines[i]
    return l ~= nil and (l.kind == 'add' or l.kind == 'del')
  end
  if not changed(row) then
    return nil
  end
  local first, last = row, row
  while changed(first - 1) do
    first = first - 1
  end
  while changed(last + 1) do
    last = last + 1
  end
  return first, last
end

--- The index contents a set of rows implies.
---
--- `side` is the entire rule. A row read from the index is a line the operation
--- takes out of it; any other row is a line it puts in, in front of the index
--- line at `index_pos`. Which of the five shapes a mixed view can produce the
--- row is does not have to be known:
---
--- | row                     | `side`  | effect                        |
--- | ----------------------- | ------- | ----------------------------- |
--- | unstaged addition       | `new`   | insert before `index_pos`     |
--- | unstaged deletion       | `index` | drop that index line          |
--- | staged addition         | `index` | drop that index line          |
--- | staged deletion         | `old`   | insert before `index_pos`     |
--- | in the index only       | `index` | drop that index line          |
---
--- Positions are read off the rows rather than walked, so rows at the same
--- position cannot shift each other and the order they are applied in does not
--- matter. Only the order of insertions at one position does, and that is the
--- order they are given in.
---
--- @param index_lines string[] the index as it stands
--- @param rows gitview.Line[] in display order
--- @return string[] lines
function M.apply(index_lines, rows)
  local insert, drop = {}, {}
  for _, l in ipairs(rows) do
    if l.side == 'index' then
      drop[l.index_pos] = true
    else
      insert[l.index_pos] = insert[l.index_pos] or {}
      table.insert(insert[l.index_pos], l.text)
    end
  end

  local out = {}
  local n = #index_lines
  -- One position past the end holds whatever was appended to the file.
  for p = 1, n + 1 do
    local added = insert[p]
    if added then
      for _, text in ipairs(added) do
        out[#out + 1] = text
      end
    end
    if p <= n and not drop[p] then
      out[#out + 1] = index_lines[p]
    end
  end
  return out
end

--- Whether contents of no lines mean the index should hold no entry at all.
---
--- An empty blob and a file that is not there are the same thing to this
--- pipeline: reading either gives no lines. They are told apart by the version
--- the operation moves toward — the working tree for a stage, HEAD for an
--- unstage. If that side has no file either, the entry goes; if it has an empty
--- one, an empty blob is what belongs in the index.
---
--- @param op 'stage'|'unstage'
--- @param entry gitview.StatusEntry
--- @param root string
--- @return boolean
local function drops_entry(op, entry, root)
  if op == 'unstage' then
    return entry.head_path == nil
  end
  return vim.fn.filereadable(vim.fs.joinpath(root, entry.path)) == 0
end

--- The mode to record for a path the index has no entry for yet. git keeps only
--- the owner execute bit of what the file system says.
--- @param path string absolute
--- @return string
local function mode_from_disk(path)
  local st = vim.uv.fs_stat(path)
  if st and bit.band(st.mode, 0x40) ~= 0 then
    return EXEC_MODE
  end
  return DEFAULT_MODE
end

--- The lines of a blob, or nil when there is none.
--- @param spec string
--- @param root string
--- @return string[]?
local function read_blob(spec, root)
  local res = git.run({ 'git', 'cat-file', 'blob', spec }, root, { text = false })
  return res.ok and git.blob_lines(res.stdout) or nil
end

--- Whether a file is still as it was when its rows were read.
--- @param op 'stage'|'unstage'
--- @param entry gitview.StatusEntry
--- @param shown gitview.Source what the rows were read from
--- @param in_index boolean whether the index has an entry for it now
--- @param root string
--- @return boolean
local function is_current(op, entry, shown, in_index, root)
  -- An entry that cannot be read is a conflict, which is not the same as none.
  local index_lines = not in_index and {} or read_blob(git.index_spec(entry.path), root)
  if not vim.deep_equal(index_lines, shown.index_lines) then
    return false
  end
  -- Compare HEAD only when unstaging, because staging takes no lines from it.
  if op == 'stage' then
    return true
  end
  local head_lines = read_blob('HEAD:' .. (entry.head_path or entry.path), root)
  return vim.deep_equal(head_lines, entry.head_path and shown.old_lines or nil)
end

--- Move rows of a file across the index, unless what they were read from has changed.
---
--- @param op 'stage'|'unstage' which direction this came from; see `drops_entry`
--- @param entry gitview.StatusEntry
--- @param shown gitview.Source what the rows were read from
--- @param rows gitview.Line[] the rows to move, from `selection`
--- @param root string repository root
--- @return string? why refused, phrased for the user
--- @return gitview.GitError? err
function M.write(op, entry, shown, rows, root)
  local path = entry.path
  local absolute = vim.fs.joinpath(root, path)
  local index_mode = git.index_mode(path, root)
  local stat = vim.uv.fs_lstat(absolute)
  if index_mode == LINK_MODE or (stat and stat.type == 'link') then
    return ('%s is not a regular file; %s it whole'):format(path, op)
  end
  -- Refuse rows of an older state, because the file is written whole: what was
  -- staged elsewhere since would be undone, or a commit made since reversed.
  if not is_current(op, entry, shown, index_mode ~= nil, root) then
    return ('%s has changed since it was read; try again once it is re-read'):format(path)
  end
  local lines = M.apply(shown.index_lines, rows)
  if #lines == 0 and drops_entry(op, entry, root) then
    local err = git.remove_index_entry(path, root)
    if err then
      return nil, { what = 'git update-index --force-remove', stderr = err }
    end
    return nil
  end

  -- Carrying the mode over matters for an executable file; a path the index does
  -- not hold yet has none to carry, so the working tree decides.
  local mode = index_mode or mode_from_disk(absolute)
  local content = #lines == 0 and '' or table.concat(lines, '\n') .. '\n'
  local sha, hash_err = git.hash_object(content, root)
  if not sha then
    return nil, { what = 'git hash-object', stderr = hash_err or '' }
  end
  local err = git.update_index(mode, sha, path, root)
  if err then
    return nil, { what = 'git update-index', stderr = err }
  end
  return nil
end

return M
