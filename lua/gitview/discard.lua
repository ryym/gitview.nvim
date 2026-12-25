--- Throwing unstaged changes away from the working tree.
local git = require('gitview.git')
local source = require('gitview.diff.source')
local status = require('gitview.status')

local M = {}

local EXEC_MODE = '100755'
local REGULAR_MODES = { ['100644'] = true, [EXEC_MODE] = true }

--- The loaded buffers of a file.
--- @param path string absolute
--- @return integer[]
local function buffers_of(path)
  local real = vim.uv.fs_realpath(path)
  return vim.tbl_filter(function(buf)
    local name = vim.api.nvim_buf_get_name(buf)
    if name == '' or vim.bo[buf].buftype ~= '' or not vim.api.nvim_buf_is_loaded(buf) then
      return false
    end
    return name == path or (real ~= nil and vim.uv.fs_realpath(name) == real)
  end, vim.api.nvim_list_bufs())
end

--- Reload the buffers of a file from disk.
--- @param path string absolute
local function reload(path)
  -- Turn 'autoread' on meanwhile, since `:checktime` asks what to do without it.
  local autoread = vim.go.autoread
  vim.go.autoread = true
  for _, buf in ipairs(buffers_of(path)) do
    pcall(vim.cmd.checktime, buf)
  end
  vim.go.autoread = autoread
end

--- Why the place of a file in the working tree cannot be written to or deleted
--- from, if something other than the file is there.
--- @param e gitview.StatusEntry
--- @param root string
--- @return string? why
local function obstacle(e, root)
  local path = vim.fs.joinpath(root, e.path)
  local stat = vim.uv.fs_lstat(path)
  local blocked = status.is_deleted(e) and stat ~= nil
  for dir in vim.fs.parents(path) do
    if dir == root then
      break
    end
    local parent = vim.uv.fs_lstat(dir)
    blocked = blocked or (parent ~= nil and parent.type ~= 'directory')
  end
  if blocked then
    return ('something else is in the place of %s; move it away first'):format(e.path)
  end
  -- Refuse a directory whatever git calls it: `git restore` deletes a repository
  -- standing where a file was, and does nothing to a submodule.
  if stat and stat.type == 'directory' then
    return ('%s is a directory of its own; only files can be discarded'):format(e.path)
  end
  return nil
end

--- The entries that have something to discard, or why none may be.
--- @param entries gitview.StatusEntry[]
--- @param name string what to call them together
--- @param root string
--- @return gitview.StatusEntry[]? wanted
--- @return string? why
function M.targets(entries, name, root)
  local wanted = vim.tbl_filter(status.has_unstaged, entries)
  for _, e in ipairs(wanted) do
    if e.conflicted then
      return nil, ('%s has an unresolved conflict; resolve it first'):format(e.path)
    end
    local why = obstacle(e, root)
    if why then
      return nil, why
    end
    for _, buf in ipairs(buffers_of(vim.fs.joinpath(root, e.path))) do
      if vim.bo[buf].modified then
        return nil, ('%s has unsaved changes; save or drop them first'):format(e.path)
      end
    end
  end
  if #wanted == 0 then
    return nil, ('nothing to discard in %s'):format(name)
  end
  return wanted
end

--- What to ask before discarding whole files, or nil to go ahead.
--- @param entries gitview.StatusEntry[] from `targets`
--- @return string?
function M.question(entries)
  local new = #vim.tbl_filter(status.is_new, entries)
  if #entries == 1 then
    return new == 1 and ('Delete %s? It is untracked.'):format(entries[1].path) or nil
  end
  local note = new > 0 and (' %d untracked will be deleted.'):format(new) or ''
  return ('Discard the changes of %d files?%s'):format(#entries, note)
end

--- Whether discarding `rows` of a file deletes it.
--- @param entry gitview.StatusEntry
--- @param work_lines string[]
--- @param rows gitview.Line[]
--- @return boolean
function M.deletes(entry, work_lines, rows)
  return status.is_new(entry) and #rows == #work_lines
end

--- Put whole files back to what the index has, and delete the new ones.
--- @param entries gitview.StatusEntry[] from `targets`
--- @param root string
--- @return gitview.GitError? err
function M.files(entries, root)
  local tracked = {}
  for _, e in ipairs(entries) do
    if not status.is_new(e) then
      tracked[#tracked + 1] = e.path
    end
  end
  if #tracked > 0 then
    -- Take the paths literally, or `a[1].txt` would restore `a1.txt` too.
    local res = git.run({
      'git',
      '--literal-pathspecs',
      'restore',
      '--worktree',
      '--pathspec-from-file=-',
      '--pathspec-file-nul',
    }, root, { stdin = table.concat(tracked, '\0') })
    -- Reload even when it failed, since git restores the files it can.
    for _, path in ipairs(tracked) do
      reload(vim.fs.joinpath(root, path))
    end
    if not res.ok then
      return { what = 'git restore', stderr = res.stderr }
    end
  end
  for _, e in ipairs(entries) do
    if status.is_new(e) then
      local ok, err = vim.uv.fs_unlink(vim.fs.joinpath(root, e.path))
      if not ok then
        return { what = 'deleting ' .. e.path, stderr = err or '' }
      end
      if not status.is_untracked(e) then
        local index_err = git.remove_index_entry(e.path, root)
        if index_err then
          return { what = 'git update-index --force-remove', stderr = index_err }
        end
      end
    end
  end
  return nil
end

--- The working tree's lines with some unstaged rows taken back.
---
--- In a run of deletions and additions, the n-th deletion is put back in front of
--- the n-th addition, so that taking back one of several changed lines leaves it
--- in its place among them.
--- @param work string[]
--- @param lines gitview.Line[] every row of the file's view
--- @param rows gitview.Line[] those to discard, out of `lines`
--- @return string[]
function M.apply(work, lines, rows)
  local chosen = {}
  for _, l in ipairs(rows) do
    chosen[l] = true
  end
  local insert, drop = {}, {}
  local pos = 1
  local deleted, added = {}, {}
  local function end_run()
    for n, l in ipairs(deleted) do
      if chosen[l] then
        local at = added[n] or pos
        insert[at] = insert[at] or {}
        table.insert(insert[at], l.text)
      end
    end
    deleted, added = {}, {}
  end
  for _, l in ipairs(lines) do
    if l.side == 'new' then
      added[#added + 1] = l.new_lnum
      drop[l.new_lnum] = chosen[l]
    elseif l.new_lnum then
      end_run()
    elseif l.side == 'index' then
      -- Start another run at a deletion after an addition: 'linematch' splits
      -- a hunk into several with no unchanged line between them.
      if #added > 0 then
        end_run()
      end
      deleted[#deleted + 1] = l
    end
    pos = l.new_lnum and l.new_lnum + 1 or pos
  end
  end_run()

  local out = {}
  for p = 1, #work + 1 do
    vim.list_extend(out, insert[p] or {})
    if p <= #work and not drop[p] then
      out[#out + 1] = work[p]
    end
  end
  return out
end

--- @param path string absolute
--- @param content string
--- @return string? err
local function write_file(path, content)
  vim.fn.mkdir(vim.fs.dirname(path), 'p')
  local f, err = io.open(path, 'wb')
  if not f then
    return err
  end
  local ok, write_err = f:write(content)
  local closed, close_err = f:close()
  if not ok or not closed then
    return write_err or close_err or 'unknown error'
  end
  return nil
end

--- @class gitview.ShownFile what the view being discarded from was built from
--- @field lines gitview.Line[]
--- @field work_lines string[]
--- @field index_lines string[]

--- @class gitview.FileVersions
--- @field work string the working tree's contents, empty when it has no file
--- @field index string? the index's, nil for a new file
--- @field exists boolean whether the working tree has the file
--- @field mode string? as the index has it

--- Read the file as it is now, unless its rows cannot be discarded.
--- @param entry gitview.StatusEntry
--- @param shown gitview.ShownFile
--- @param root string
--- @return gitview.FileVersions? versions
--- @return string? why refused, phrased for the user
--- @return gitview.GitError? err
local function read_versions(entry, shown, root)
  local path = vim.fs.joinpath(root, entry.path)
  local stale = ('%s has changed since it was read; refresh first'):format(entry.path)
  local new = status.is_new(entry)
  local mode = not new and git.index_mode(entry.path, root) or nil
  local stat = vim.uv.fs_lstat(path)
  if (stat and stat.type ~= 'file') or (mode and not REGULAR_MODES[mode]) then
    return nil, ('%s is not a regular file; discard it whole'):format(entry.path)
  end

  local blob
  if not new then
    local spec = ':' .. entry.path
    local raw = git.run({ 'git', 'cat-file', 'blob', spec }, root, { text = false })
    local converted = git.run({ 'git', 'cat-file', '--filters', spec }, root, { text = false })
    for _, res in ipairs({ raw, converted }) do
      if not res.ok then
        return nil, nil, { what = 'git cat-file', stderr = res.stderr }
      end
    end
    if raw.stdout ~= converted.stdout then
      return nil, ('git converts %s on checkout; discard it whole'):format(entry.path)
    end
    blob = raw.stdout
    if not vim.deep_equal(git.blob_lines(blob), shown.index_lines) then
      return nil, stale
    end
  end

  if not vim.deep_equal(source.working_lines(path), shown.work_lines) then
    return nil, stale
  end
  local work = ''
  if stat then
    local f, err = io.open(path, 'rb')
    if not f then
      return nil, nil, { what = 'reading ' .. entry.path, stderr = err or '' }
    end
    work = f:read('*a') or ''
    f:close()
  end
  -- Compare the line count of the bytes too, since `readfile` strips carriage
  -- returns and so does not give the lines to edit.
  if #git.blob_lines(work) ~= #shown.work_lines then
    return nil, stale
  end
  return { work = work, index = blob, exists = stat ~= nil, mode = mode }
end

--- The file's contents with some rows discarded.
--- @param versions {work:string, index:string?}
--- @param lines gitview.Line[] every row of the file's view
--- @param rows gitview.Line[] those to discard, out of `lines`
--- @return string
function M.contents(versions, lines, rows)
  local work = git.blob_lines(versions.work)
  local out = M.apply(work, lines, rows)
  if versions.index and vim.deep_equal(out, git.blob_lines(versions.index)) then
    return versions.index
  end
  -- End the file as the version its last line is from does.
  local model = out[#out] == work[#work] and versions.work or versions.index or '\n'
  local eof = #out > 0 and model:sub(-1) == '\n' and '\n' or ''
  return table.concat(out, '\n') .. eof
end

--- Discard some rows of one file.
--- @param entry gitview.StatusEntry from `targets`
--- @param shown gitview.ShownFile
--- @param rows gitview.Line[] unstaged rows out of `shown.lines`
--- @param root string
--- @return string? why refused, phrased for the user
--- @return gitview.GitError? err
function M.rows(entry, shown, rows, root)
  local versions, why, read_err = read_versions(entry, shown, root)
  if not versions then
    return why, read_err
  end
  if M.deletes(entry, shown.work_lines, rows) then
    return nil, M.files({ entry }, root)
  end
  local path = vim.fs.joinpath(root, entry.path)
  local err = write_file(path, M.contents(versions, shown.lines, rows))
  if err then
    return nil, { what = 'writing ' .. entry.path, stderr = err }
  end
  if not versions.exists and versions.mode == EXEC_MODE then
    vim.uv.fs_chmod(path, tonumber('755', 8))
  end
  reload(path)
  return nil
end

return M
