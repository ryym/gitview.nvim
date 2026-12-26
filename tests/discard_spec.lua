local discard = require('gitview.discard')
local mixed = require('gitview.diff.mixed')
local source = require('gitview.diff.source')
local status = require('gitview.status')
local helpers = dofile('tests/helpers.lua')

local test, eq = _G.test, _G.eq

--- @param repo gitview.TestRepo
--- @param path string
--- @return gitview.StatusEntry
local function entry_for(repo, path)
  for _, e in ipairs(assert(status.list(repo.root))) do
    if e.path == path then
      return e
    end
  end
  error('no entry for ' .. path)
end

--- @param repo gitview.TestRepo
--- @param path string
--- @return string
local function read(repo, path)
  local f = assert(io.open(repo.root .. '/' .. path, 'rb'))
  local text = f:read('*a')
  f:close()
  return text
end

--- @param repo gitview.TestRepo
--- @param path string
--- @param text string
local function write_raw(repo, path, text)
  local f = assert(io.open(repo.root .. '/' .. path, 'wb'))
  f:write(text)
  f:close()
end

--- The view of one file, as the session hands it over.
--- @return gitview.ShownFile
local function shown_of(entry, repo)
  local src = assert(source.for_entry(entry, repo.root))
  return {
    lines = (assert(mixed.build(src.old_lines, src.index_lines, src.new_lines, 3))),
    work_lines = src.new_lines,
    index_lines = src.index_lines,
  }
end

--- Discard the unstaged rows whose text is in `texts`, or all of them.
--- @param repo gitview.TestRepo
--- @param path string
--- @param texts string[]?
--- @param shown gitview.ShownFile?
--- @return string? why
local function discard_rows(repo, path, texts, shown)
  local entry = entry_for(repo, path)
  shown = shown or shown_of(entry, repo)
  local rows = vim.tbl_filter(function(l)
    local unstaged = l.stage == 'unstaged' or l.stage == 'index'
    return unstaged and (not texts or vim.tbl_contains(texts, l.text))
  end, shown.lines)
  local why, err = discard.rows(entry, shown, rows, repo.root)
  eq(nil, err)
  return why
end

--- @param repo gitview.TestRepo
--- @param paths string[]
local function discard_files(repo, paths)
  local entries = vim.tbl_map(function(p)
    return entry_for(repo, p)
  end, paths)
  eq(nil, discard.files(assert(discard.targets(entries, 'x', repo.root)), repo.root))
end

test('discard: any choice of rows leaves the other lines in place', function()
  local head = { 'a', 'b', 'c', 'd' }
  local index = { 'a', 'B', 'c', 'x', 'd' }
  local work = { 'new', 'a', 'B', 'C', 'y', 'd', 'end' }
  local lines = mixed.merge(head, index, work)
  local unstaged = vim.tbl_filter(function(l)
    return l.stage == 'unstaged' or l.stage == 'index'
  end, lines)
  eq(index, discard.apply(work, lines, unstaged))
  eq(work, discard.apply(work, lines, {}))
  for i, row in ipairs(unstaged) do
    local rest = vim.list_slice(unstaged)
    table.remove(rest, i)
    local once = discard.apply(work, lines, { row })
    eq(#work + (row.side == 'new' and -1 or 1), #once)
    eq(#index + (row.side == 'new' and 1 or -1), #discard.apply(work, lines, rest))
  end
end)

--- Discard rows picked by sign and text, `-b` or `+B`, one call after another.
--- @param index string[]
--- @param work string[]
--- @param calls string[][]
--- @param opts? table
--- @return string[]
local function discard_in_turn(index, work, calls, opts)
  for _, picks in ipairs(calls) do
    local lines = mixed.merge(index, index, work, opts)
    local rows = vim.tbl_filter(function(l)
      local sign = l.kind == 'add' and '+' or '-'
      return l.stage ~= nil and vim.tbl_contains(picks, sign .. l.text)
    end, lines)
    eq(#picks, #rows)
    work = discard.apply(work, lines, rows)
  end
  return work
end

test('discard: a line taken back keeps its place among the lines changed with it', function()
  local index, work = { 'a', 'b', 'c', 'end' }, { 'A', 'B', 'C', 'end' }
  for i, text in ipairs({ 'a', 'b', 'c' }) do
    local expected = vim.list_slice(work)
    expected[i] = text
    local del, add = '-' .. text, '+' .. text:upper()
    eq(expected, discard_in_turn(index, work, { { del, add } }))
    eq(expected, discard_in_turn(index, work, { { del }, { add } }))
    eq(expected, discard_in_turn(index, work, { { add }, { del } }))
  end
end)

test('discard: lines taken back stay in order where the counts differ', function()
  eq({ 'X', 'b', 'c' }, discard_in_turn({ 'a', 'b', 'c' }, { 'X' }, { { '-b', '-c' } }))
  eq({ 'a', 'b', 'Y', 'Z' }, discard_in_turn({ 'a', 'b' }, { 'X', 'Y', 'Z' }, { { '-a', '-b', '+X' } }))
end)

test('discard: the contents end as the version of their last line does', function()
  local function contents(index, work, picks)
    local git = require('gitview.git')
    local index_lines = git.blob_lines(index)
    local lines = mixed.merge(index_lines, index_lines, git.blob_lines(work))
    local rows = vim.tbl_filter(function(l)
      return l.stage ~= nil and vim.tbl_contains(picks, l.text)
    end, lines)
    return discard.contents({ index = index, work = work }, lines, rows)
  end
  eq('one\ntwo\nthree', contents('one\ntwo\n', 'ONE\ntwo\nthree', { 'one', 'ONE' }))
  eq('ONE\ntwo\n', contents('one\ntwo\n', 'ONE\ntwo\nthree', { 'three' }))
  eq('one\ntwo', contents('one\ntwo', 'ONE\ntwo\nthree\n', { 'one', 'ONE', 'three' }))
end)

test('discard: rows go from the working tree and the index stays', function()
  helpers.with_repo(function(repo)
    repo.write('f.txt', { 'one', 'two', 'three' })
    repo.commit('init')
    repo.write('f.txt', { 'ONE', 'two', 'three' })
    repo.git('add', 'f.txt')
    repo.write('f.txt', { 'ONE', 'TWO', 'three', 'four' })
    eq(nil, discard_rows(repo, 'f.txt', { 'two', 'TWO' }))
    eq('ONE\ntwo\nthree\nfour\n', read(repo, 'f.txt'))
    eq('ONE\ntwo\nthree\n', repo.git('show', ':f.txt'))
  end)
end)

test('discard: the final newline stays as the file has it', function()
  helpers.with_repo(function(repo)
    repo.write('f.txt', { 'one', 'two' })
    repo.commit('init')
    write_raw(repo, 'f.txt', 'ONE\ntwo\nthree')
    eq(nil, discard_rows(repo, 'f.txt', { 'one', 'ONE' }))
    eq('one\ntwo\nthree', read(repo, 'f.txt'))
    eq(nil, discard_rows(repo, 'f.txt'))
    eq('', repo.git('status', '--short'))
  end)
end)

test('discard: the line before a discarded last line keeps its newline', function()
  helpers.with_repo(function(repo)
    repo.write('f.txt', { 'one', 'two' })
    repo.commit('init')
    write_raw(repo, 'f.txt', 'ONE\ntwo\nthree')
    eq(nil, discard_rows(repo, 'f.txt', { 'three' }))
    eq('ONE\ntwo\n', read(repo, 'f.txt'))
  end)
end)

test('discard: a deleted file is not put back over something else', function()
  helpers.with_repo(function(repo)
    repo.write('f', { 'x' })
    repo.write('d/g', { 'x' })
    repo.commit('init')
    vim.fn.delete(repo.root .. '/f')
    vim.fn.delete(repo.root .. '/d', 'rf')
    repo.write('f/untracked', { 'mine' })
    repo.write('d', { 'mine' })
    for _, path in ipairs({ 'f', 'd/g' }) do
      eq(
        { nil, ('something else is in the place of %s; move it away first'):format(path) },
        { discard.targets({ entry_for(repo, path) }, path, repo.root) }
      )
    end
  end)
end)

test('discard: a directory that git lists as one entry is refused', function()
  helpers.with_repo(function(repo)
    local function nested(path)
      repo.write(path .. '/x', { 'mine' })
      repo.git('-C', path, 'init', '-q')
      repo.git('-C', path, 'add', '.')
      repo.git('-C', path, '-c', 'user.name=t', '-c', 'user.email=t@example.com', 'commit', '-qm', 'x')
    end
    repo.write('f', { 'x' })
    nested('sub')
    repo.commit('init')
    vim.fn.delete(repo.root .. '/f')
    nested('f')
    nested('untracked')
    repo.write('sub/x', { 'more' })
    for _, path in ipairs({ 'f', 'sub', 'untracked/' }) do
      eq(
        { nil, path .. ' is a directory of its own; only files can be discarded' },
        { discard.targets({ entry_for(repo, path) }, path, repo.root) }
      )
    end
  end)
end)

test('discard: a file is not put back where its directory is a symlink now', function()
  helpers.with_repo(function(repo)
    repo.write('d/g', { 'x' })
    repo.write('else/keep', { 'x' })
    repo.commit('init')
    vim.fn.delete(repo.root .. '/d', 'rf')
    vim.uv.fs_symlink('else', repo.root .. '/d')
    eq(
      { nil, 'something else is in the place of d/g; move it away first' },
      { discard.targets({ entry_for(repo, 'd/g') }, 'd/g', repo.root) }
    )
  end)
end)

test('discard: a moved file is not put back over something else', function()
  helpers.with_repo(function(repo)
    repo.write('f', { 'one', 'two', 'three' })
    repo.commit('init')
    vim.uv.fs_rename(repo.root .. '/f', repo.root .. '/g')
    repo.git('add', '-N', 'g')
    repo.write('f/new', { 'mine' })
    eq(
      { nil, 'something else is in the place of f; move it away first' },
      { discard.targets({ entry_for(repo, 'f') }, 'f', repo.root) }
    )
  end)
end)

test('discard: carriage returns of other lines are kept', function()
  helpers.with_repo(function(repo)
    write_raw(repo, 'f.txt', 'one\n')
    repo.commit('init')
    write_raw(repo, 'f.txt', 'one\r\ntwo\r\nthree\r\n')
    eq(nil, discard_rows(repo, 'f.txt', { 'two\r' }))
    eq('one\r\nthree\r\n', read(repo, 'f.txt'))
  end)
end)

test('discard: part of a deleted file brings it back with its mode', function()
  helpers.with_repo(function(repo)
    repo.write('d/f.sh', { 'one', 'two' })
    vim.uv.fs_chmod(repo.root .. '/d/f.sh', tonumber('755', 8))
    repo.commit('init')
    vim.fn.delete(repo.root .. '/d', 'rf')
    eq(nil, discard_rows(repo, 'd/f.sh', { 'two' }))
    eq('two\n', read(repo, 'd/f.sh'))
    eq('', repo.git('diff', '--summary'))
  end)
end)

test('discard: all of an untracked file deletes it, part of it does not', function()
  helpers.with_repo(function(repo)
    repo.write('kept', { 'x' })
    repo.commit('init')
    repo.write('new.txt', { 'one', 'two' })
    eq(nil, discard_rows(repo, 'new.txt', { 'one' }))
    eq('two\n', read(repo, 'new.txt'))
    eq(nil, discard_rows(repo, 'new.txt'))
    eq('', repo.git('status', '--short'))
  end)
end)

test('discard: rows are refused once the file or the index has changed', function()
  helpers.with_repo(function(repo)
    repo.write('f.txt', { 'one' })
    repo.commit('init')
    repo.write('f.txt', { 'two' })
    local shown = shown_of(entry_for(repo, 'f.txt'), repo)
    repo.write('f.txt', { 'zero', 'two' })
    local why = 'f.txt has changed since it was read; refresh first'
    eq(why, discard_rows(repo, 'f.txt', nil, shown))
    eq('zero\ntwo\n', read(repo, 'f.txt'))

    repo.write('f.txt', { 'other' })
    repo.git('add', 'f.txt')
    repo.write('f.txt', { 'two' })
    eq(why, discard_rows(repo, 'f.txt', nil, shown))
    eq('two\n', read(repo, 'f.txt'))
  end)
end)

test('discard: rows are refused where git converts the file', function()
  helpers.with_repo(function(repo)
    repo.write('f.txt', { 'one' })
    repo.commit('init')
    repo.git('config', 'core.autocrlf', 'true')
    write_raw(repo, 'f.txt', 'two\r\n')
    eq('git converts f.txt on checkout; discard it whole', discard_rows(repo, 'f.txt'))
    eq('two\r\n', read(repo, 'f.txt'))
    discard_files(repo, { 'f.txt' })
    eq('one\r\n', read(repo, 'f.txt'))
  end)
end)

test('discard: rows are refused where git converts the file when it is added', function()
  helpers.with_repo(function(repo)
    repo.write('f.txt', { 'one' })
    repo.commit('init')
    repo.git('config', 'core.autocrlf', 'input')
    write_raw(repo, 'f.txt', 'two\r\n')
    eq('git converts f.txt when it is added; discard it whole', discard_rows(repo, 'f.txt'))
    eq('two\r\n', read(repo, 'f.txt'))
  end)
end)

test('discard: one line of a CRLF file goes back with its line ending', function()
  helpers.with_repo(function(repo)
    write_raw(repo, 'f.txt', 'a\r\nb\r\nc\r\n')
    repo.commit('init')
    write_raw(repo, 'f.txt', 'a\r\nB\r\nC\r\n')
    eq(nil, discard_rows(repo, 'f.txt', { 'b\r', 'B\r' }))
    eq('a\r\nb\r\nC\r\n', read(repo, 'f.txt'))
  end)
end)

test('discard: rows are never written through a symlink', function()
  helpers.with_repo(function(repo)
    repo.write('f.txt', { 'one' })
    repo.write('target', { 'mine' })
    repo.commit('init')
    vim.fn.delete(repo.root .. '/f.txt')
    vim.uv.fs_symlink('target', repo.root .. '/f.txt')
    eq('f.txt is not a regular file; discard it whole', discard_rows(repo, 'f.txt'))
    eq('mine\n', read(repo, 'target'))
  end)
end)

test('discard: whole files go back to the index, untracked ones go', function()
  helpers.with_repo(function(repo)
    repo.write('a[1].txt', { 'one' })
    repo.write('a1.txt', { 'one' })
    repo.write('gone.txt', { 'one' })
    repo.commit('init')
    repo.write('a[1].txt', { 'staged' })
    repo.git('add', '--', ':(literal)a[1].txt')
    repo.write('a[1].txt', { 'work' })
    repo.write('a1.txt', { 'edited' })
    vim.fn.delete(repo.root .. '/gone.txt')
    repo.write('new.txt', { 'x' })
    repo.write('intent.txt', { 'x' })
    repo.git('add', '-N', 'intent.txt')
    discard_files(repo, { 'a[1].txt', 'gone.txt', 'new.txt', 'intent.txt' })
    eq('staged\n', read(repo, 'a[1].txt'))
    eq(' M a1.txt\nM  a[1].txt\n', repo.git('status', '--short'))
  end)
end)

test('discard: files with nothing unstaged are left out, a conflict refuses all', function()
  local function entry(path, fields)
    return vim.tbl_extend('force', {
      path = path,
      index_status = ' ',
      worktree_status = 'M',
    }, fields or {})
  end
  local staged = entry('s', { index_status = 'M', worktree_status = ' ' })
  eq({ entry('a') }, (discard.targets({ staged, entry('a') }, 'x', '/none')))
  eq({ nil, 'nothing to discard in x' }, { discard.targets({ staged }, 'x', '/none') })
  local conflict = entry('c', { index_status = 'U', worktree_status = 'U', conflicted = true })
  eq(
    { nil, 'c has an unresolved conflict; resolve it first' },
    { discard.targets({ entry('a'), conflict }, 'x', '/none') }
  )
end)

test('discard: a buffer is reloaded, and one with unsaved changes refuses', function()
  helpers.with_repo(function(repo)
    repo.write('f.txt', { 'one' })
    repo.commit('init')
    repo.write('f.txt', { 'one', 'two' })
    local buf = vim.fn.bufadd(repo.root .. '/f.txt')
    vim.fn.bufload(buf)
    local ok, err = pcall(function()
      vim.api.nvim_buf_set_lines(buf, 0, 0, false, { 'unsaved' })
      eq(
        { nil, 'f.txt has unsaved changes; save or drop them first' },
        { discard.targets({ entry_for(repo, 'f.txt') }, 'f.txt', repo.root) }
      )
      vim.api.nvim_buf_call(buf, function()
        vim.cmd('silent edit!')
      end)
      discard_files(repo, { 'f.txt' })
      eq({ 'one' }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
    end)
    vim.api.nvim_buf_delete(buf, { force = true })
    assert(ok, err)
  end)
end)
