local index = require('gitview.index')
local mixed = require('gitview.diff.mixed')
local source = require('gitview.diff.source')
local status = require('gitview.status')
local helpers = dofile('tests/helpers.lua')

local test, eq = _G.test, _G.eq

--- @param fields table
--- @return gitview.Line
local function row(fields)
  return vim.tbl_extend('force', { text = '', kind = 'add', side = 'new' }, fields)
end

test('apply: an insertion goes in front of its index position', function()
  eq(
    { 'a', 'x', 'b' },
    index.apply({ 'a', 'b' }, { row({ text = 'x', index_pos = 2 }) })
  )
end)

test('apply: a row read from the index drops that line', function()
  eq(
    { 'a', 'c' },
    index.apply({ 'a', 'b', 'c' }, { row({ kind = 'del', side = 'index', index_pos = 2 }) })
  )
end)

test('apply: an insertion one past the end is an append', function()
  eq({ 'a', 'x' }, index.apply({ 'a' }, { row({ text = 'x', index_pos = 2 }) }))
end)

test('apply: a replaced line drops and inserts at the same position', function()
  eq({ 'a', 'B', 'c' }, index.apply({ 'a', 'b', 'c' }, {
    row({ kind = 'del', side = 'index', index_pos = 2 }),
    row({ text = 'B', index_pos = 2 }),
  }))
end)

test('apply: several insertions at one position keep the order given', function()
  eq({ 'x', 'y', 'z', 'a' }, index.apply({ 'a' }, {
    row({ text = 'x', index_pos = 1 }),
    row({ text = 'y', index_pos = 1 }),
    row({ text = 'z', index_pos = 1 }),
  }))
end)

-- Positions are read off the rows, so rows further down cannot be shifted by
-- what rows above them did.
test('apply: rows at many positions do not shift each other', function()
  eq({ 'X', 'b', 'c', 'Y' }, index.apply({ 'a', 'b', 'c', 'd' }, {
    row({ kind = 'del', side = 'index', index_pos = 1 }),
    row({ text = 'X', index_pos = 1 }),
    row({ kind = 'del', side = 'index', index_pos = 4 }),
    row({ text = 'Y', index_pos = 4 }),
  }))
end)

test('apply: no rows leaves the index as it stands', function()
  eq({ 'a', 'b' }, index.apply({ 'a', 'b' }, {}))
end)

local layers = {
  row({ stage = 'unstaged', index_pos = 1 }),
  row({ stage = 'staged', index_pos = 1 }),
  row({ stage = 'index', kind = 'del', side = 'index', index_pos = 1 }),
  row({ kind = 'context', side = 'index', index_pos = 1 }),
  row({ kind = 'blank' }),
}

test('selection: staging takes the unstaged layer and the index-only rows', function()
  eq({ layers[1], layers[3] }, index.selection(layers, 1, #layers, 'stage'))
end)

test('selection: unstaging takes the staged layer and the index-only rows', function()
  eq({ layers[2], layers[3] }, index.selection(layers, 1, #layers, 'unstage'))
end)

test('selection: a range outside the rows is clamped rather than an error', function()
  eq({ layers[1], layers[3] }, index.selection(layers, -5, 99, 'stage'))
  eq({}, index.selection(layers, 4, 5, 'stage'))
end)

test('hunk_at: a run of changed rows is found from anywhere inside it', function()
  local lines = {
    row({ kind = 'context' }),
    row({ kind = 'del' }),
    row({ kind = 'add' }),
    row({ kind = 'add' }),
    row({ kind = 'context' }),
  }
  for r = 2, 4 do
    local first, last = index.hunk_at(lines, r)
    eq({ 2, 4 }, { first, last })
  end
end)

test('hunk_at: a context row ends a run, and is in none', function()
  local lines = {
    row({ kind = 'add' }),
    row({ kind = 'context' }),
    row({ kind = 'add' }),
  }
  eq({ 1, 1 }, { index.hunk_at(lines, 1) })
  eq(nil, index.hunk_at(lines, 2))
  eq({ 3, 3 }, { index.hunk_at(lines, 3) })
end)

--- The mixed view's rows for one file of a real repository, untrimmed so that
--- every row is addressable by position.
--- @param repo gitview.TestRepo
--- @param path string
--- @return gitview.Line[] rows
--- @return gitview.StatusEntry entry
--- @return gitview.Source src
local function view_rows(repo, path)
  local entry
  for _, e in ipairs(assert(status.list(repo.root))) do
    if e.path == path then
      entry = e
    end
  end
  assert(entry, 'no entry for ' .. path)
  local src = assert(source.for_entry(entry, repo.root))
  return mixed.merge(src.old_lines, src.index_lines, src.new_lines), entry, src
end

--- Apply one operation to every row of the view that it moves, then write it.
--- @param repo gitview.TestRepo
--- @param path string
--- @param op 'stage'|'unstage'
--- @return string? why
local function apply_all(repo, path, op)
  local rows, entry, src = view_rows(repo, path)
  local picked = index.selection(rows, 1, #rows, op)
  local why, err = index.write(op, entry, src, picked, repo.root)
  eq(nil, err)
  return why
end

test('staging one line of a CRLF file changes that line alone', function()
  for _, autocrlf in ipairs({ 'false', 'true', 'input' }) do
    helpers.with_repo(function(repo)
      repo.git('config', 'core.autocrlf', 'false')
      repo.write_raw('f.txt', 'a\r\nb\r\nc\r\n')
      repo.commit('init')
      repo.git('config', 'core.autocrlf', autocrlf)
      repo.write_raw('f.txt', 'a\r\nB\r\nc\r\n')
      local rows = view_rows(repo, 'f.txt')
      eq(2, #index.selection(rows, 1, #rows, 'stage'))

      eq(nil, apply_all(repo, 'f.txt', 'stage'))
      eq('M  f.txt\n', repo.git('status', '--short'))
      eq('1\t1\tf.txt\n', repo.git('diff', '--cached', '--numstat'))
      eq(nil, apply_all(repo, 'f.txt', 'unstage'))
      eq('', repo.git('diff', '--cached'))
    end)
  end
end)

test('staging a line of a filtered file writes what the filter gives, once', function()
  helpers.with_repo(function(repo)
    repo.git('config', 'filter.x.clean', 'sed s/^/x/')
    repo.write('.gitattributes', { 'f.txt filter=x' })
    repo.write('f.txt', { 'a' })
    repo.commit('init')
    repo.write('f.txt', { 'a', 'b' })
    eq(nil, apply_all(repo, 'f.txt', 'stage'))
    eq('xa\nxb\n', repo.git('show', ':f.txt'))
    eq('', repo.git('diff'))
  end)
end)

test('staging every unstaged row leaves nothing unstaged', function()
  helpers.with_repo(function(repo)
    repo.write('f.txt', { 'a', 'b', 'c', 'd' })
    repo.commit('init')
    repo.write('f.txt', { 'a', 'B', 'c', 'd', 'e' })
    repo.git('add', 'f.txt')
    repo.write('f.txt', { 'A', 'B', 'd', 'e', 'f' })

    eq(nil, apply_all(repo, 'f.txt', 'stage'))
    -- The index now equals the working tree, whatever was staged before.
    eq('', repo.git('diff'))
    eq('M  f.txt\n', repo.git('status', '--short'))
  end)
end)

test('unstaging every staged row leaves nothing staged', function()
  helpers.with_repo(function(repo)
    repo.write('f.txt', { 'a', 'b', 'c', 'd' })
    repo.commit('init')
    repo.write('f.txt', { 'a', 'B', 'c', 'd', 'e' })
    repo.git('add', 'f.txt')
    repo.write('f.txt', { 'A', 'B', 'd', 'e', 'f' })

    eq(nil, apply_all(repo, 'f.txt', 'unstage'))
    eq('', repo.git('diff', '--cached'))
    eq(' M f.txt\n', repo.git('status', '--short'))
  end)
end)

-- Staging one row at a time is the case the index positions have to survive:
-- each write moves every position below it.
test('staging one row at a time converges on a clean working tree', function()
  helpers.with_repo(function(repo)
    repo.write('f.txt', { 'one', 'two', 'three', 'four', 'five' })
    repo.commit('init')
    repo.write('f.txt', { 'ONE', 'two', 'four', 'inserted', 'five', 'last' })

    for _ = 1, 20 do
      local rows, entry, src = view_rows(repo, 'f.txt')
      local picked = index.selection(rows, 1, #rows, 'stage')
      if #picked == 0 then
        break
      end
      eq({}, { index.write('stage', entry, src, { picked[1] }, repo.root) })
    end

    eq('', repo.git('diff'))
    eq({ 'ONE', 'two', 'four', 'inserted', 'five', 'last' }, vim.fn.readfile(repo.root .. '/f.txt'))
  end)
end)

test('staging part of an untracked file creates the index entry', function()
  helpers.with_repo(function(repo)
    repo.write('kept.txt', { 'x' })
    repo.commit('init')
    repo.write('new.txt', { 'one', 'two' })

    local rows, entry, src = view_rows(repo, 'new.txt')
    local picked = index.selection(rows, 1, 1, 'stage')
    eq(1, #picked)
    eq({}, { index.write('stage', entry, src, picked, repo.root) })
    eq('AM new.txt\n', repo.git('status', '--short'))
    eq('one\n', repo.git('show', ':new.txt'))
  end)
end)

-- Unstaging all of a file HEAD does not have has to leave no entry at all. An
-- empty blob would report a staged empty file plus unstaged additions.
test('unstaging all of an added file takes it out of the index', function()
  helpers.with_repo(function(repo)
    repo.write('kept.txt', { 'x' })
    repo.commit('init')
    repo.write('new.txt', { 'one', 'two' })
    repo.git('add', 'new.txt')

    eq(nil, apply_all(repo, 'new.txt', 'unstage'))
    eq('?? new.txt\n', repo.git('status', '--short'))
    eq({ 'one', 'two' }, vim.fn.readfile(repo.root .. '/new.txt'))
  end)
end)

test('staging the deletion of every line removes the index entry', function()
  helpers.with_repo(function(repo)
    repo.write('gone.txt', { 'one', 'two' })
    repo.commit('init')
    vim.fn.delete(repo.root .. '/gone.txt')

    eq(nil, apply_all(repo, 'gone.txt', 'stage'))
    eq('D  gone.txt\n', repo.git('status', '--short'))
  end)
end)

test('an executable file keeps its mode', function()
  helpers.with_repo(function(repo)
    repo.write('run.sh', { 'echo one' })
    vim.fn.setfperm(repo.root .. '/run.sh', 'rwxr-xr-x')
    repo.commit('init')
    repo.write('run.sh', { 'echo one', 'echo two' })

    eq(nil, apply_all(repo, 'run.sh', 'stage'))
    assert(repo.git('ls-files', '-s', '--', 'run.sh'):match('^100755 '), 'mode lost')
  end)
end)

test('the mode is not taken from a file the path matches as a pattern', function()
  helpers.with_repo(function(repo)
    repo.write('a1.txt', { 'one' })
    vim.fn.setfperm(repo.root .. '/a1.txt', 'rwxr-xr-x')
    repo.write('a[1].txt', { 'one' })
    repo.commit('init')
    repo.write('a[1].txt', { 'one', 'two' })

    eq(nil, apply_all(repo, 'a[1].txt', 'stage'))
    assert(repo.git('ls-files', '-s', '--', ':(literal)a[1].txt'):match('^100644 '), 'mode changed')
  end)
end)

-- An untracked executable has no index entry to carry a mode over from, so the
-- working tree is the only thing that can say what it is.
test('an untracked executable is staged as executable', function()
  helpers.with_repo(function(repo)
    repo.write('kept.txt', { 'x' })
    repo.commit('init')
    repo.write('run.sh', { 'echo one' })
    vim.fn.setfperm(repo.root .. '/run.sh', 'rwxr-xr-x')

    eq(nil, apply_all(repo, 'run.sh', 'stage'))
    assert(repo.git('ls-files', '-s', '--', 'run.sh'):match('^100755 '), 'mode lost')
  end)
end)

test('rows of a symlink are refused, whichever side is one', function()
  helpers.with_repo(function(repo)
    local function link(target, path)
      vim.fn.delete(repo.root .. '/' .. path)
      vim.uv.fs_symlink(target, repo.root .. '/' .. path)
    end
    link('old', 'link')
    link('old', 'was')
    repo.write('file', { 'one' })
    repo.commit('init')
    link('new', 'link')
    link('new', 'file')
    link('new', 'untracked')
    vim.fn.delete(repo.root .. '/was')
    repo.write('was', { 'one' })
    for _, path in ipairs({ 'link', 'file', 'untracked', 'was' }) do
      eq(path .. ' is not a regular file; stage it whole', apply_all(repo, path, 'stage'))
    end
    eq('', repo.git('diff', '--cached'))

    repo.git('add', 'link')
    eq('link is not a regular file; unstage it whole', apply_all(repo, 'link', 'unstage'))
    eq('new', repo.git('show', ':link'))
  end)
end)

test('rows are refused once the index or HEAD has changed since they were read', function()
  local cases = {
    { op = 'stage', change = { 'add', 'f.txt' } },
    { op = 'unstage', change = { 'add', 'f.txt' } },
    { op = 'unstage', change = { 'reset', '-q' } },
    { op = 'unstage', change = { 'commit', '-qm', 'outside' } },
    { op = 'stage', change = { 'rm', '-q', '--cached', '-f', 'f.txt' } },
  }
  for _, case in ipairs(cases) do
    helpers.with_repo(function(repo)
      repo.write('f.txt', { 'one', 'two', 'three' })
      repo.commit('init')
      repo.write('f.txt', { 'ONE', 'two', 'three' })
      repo.git('add', 'f.txt')
      repo.write('f.txt', { 'ONE', 'two', 'THREE' })
      local rows, entry, src = view_rows(repo, 'f.txt')
      local picked = index.selection(rows, 1, #rows, case.op)

      repo.git(unpack(case.change))
      local before = repo.git('ls-files', '-s')
      local why, err = index.write(case.op, entry, src, picked, repo.root)
      eq(nil, err)
      assert(why and why:find('has changed since', 1, true), why)
      eq(before, repo.git('ls-files', '-s'))
    end)
  end
end)

test('rows are staged after another file has changed in the index', function()
  helpers.with_repo(function(repo)
    repo.write('f.txt', { 'one' })
    repo.write('g.txt', { 'one' })
    repo.commit('init')
    repo.write('f.txt', { 'ONE' })
    repo.write('g.txt', { 'ONE' })
    local rows, entry, src = view_rows(repo, 'f.txt')
    local picked = index.selection(rows, 1, #rows, 'stage')
    repo.git('add', 'g.txt')
    eq({}, { index.write('stage', entry, src, picked, repo.root) })
    eq('M  f.txt\nM  g.txt\n', repo.git('status', '--short'))
  end)
end)

test('rows of a file added with intent to add can be staged', function()
  helpers.with_repo(function(repo)
    repo.write('kept.txt', { 'x' })
    repo.commit('init')
    repo.write('new.txt', { 'one', 'two' })
    repo.git('add', '-N', 'new.txt')
    eq(nil, apply_all(repo, 'new.txt', 'stage'))
    eq('one\ntwo\n', repo.git('show', ':new.txt'))
  end)
end)

test('unstaging rows of a new file is refused once it is committed', function()
  helpers.with_repo(function(repo)
    repo.write('kept.txt', { 'x' })
    repo.commit('init')
    repo.write('new.txt', { 'one', 'two' })
    repo.git('add', 'new.txt')
    local rows, entry, src = view_rows(repo, 'new.txt')
    local picked = index.selection(rows, 1, #rows, 'unstage')
    repo.git('commit', '-qm', 'outside')
    local why = index.write('unstage', entry, src, picked, repo.root)
    assert(why and why:find('has changed since', 1, true), why)
    eq('', repo.git('status', '--short'))
  end)
end)

test('rows are unstaged after another file is committed, and staged after any commit', function()
  helpers.with_repo(function(repo)
    repo.write('f.txt', { 'one', 'two', 'three' })
    repo.write('g.txt', { 'one' })
    repo.commit('init')
    repo.write('f.txt', { 'ONE', 'two', 'three' })
    repo.write('g.txt', { 'ONE' })
    repo.git('add', 'f.txt', 'g.txt')
    local rows, entry, src = view_rows(repo, 'f.txt')
    repo.git('commit', '-qm', 'outside', '--', 'g.txt')
    eq({}, { index.write('unstage', entry, src, index.selection(rows, 1, #rows, 'unstage'), repo.root) })
    eq(' M f.txt\n', repo.git('status', '--short'))

    repo.git('add', 'f.txt')
    repo.write('f.txt', { 'ONE', 'two', 'THREE' })
    rows, entry, src = view_rows(repo, 'f.txt')
    repo.git('commit', '-qm', 'outside')
    eq({}, { index.write('stage', entry, src, index.selection(rows, 1, #rows, 'stage'), repo.root) })
    eq('M  f.txt\n', repo.git('status', '--short'))
  end)
end)

test('rows of an untracked file are refused once it has a conflict', function()
  helpers.with_repo(function(repo)
    repo.write('kept.txt', { 'x' })
    repo.commit('init')
    repo.write('new.txt', { 'one', 'two' })
    local rows, entry, src = view_rows(repo, 'new.txt')
    local sha = vim.trim(repo.git('hash-object', '-w', 'new.txt'))
    local info = {}
    for stage = 1, 3 do
      info[stage] = ('100644 %s %d\tnew.txt\n'):format(sha, stage)
    end
    vim.fn.system({ 'git', '-C', repo.root, 'update-index', '--index-info' }, table.concat(info))
    local before = repo.git('ls-files', '-s')
    local why = index.write('stage', entry, src, index.selection(rows, 1, #rows, 'stage'), repo.root)
    assert(why and why:find('has changed since', 1, true), why)
    eq(before, repo.git('ls-files', '-s'))
  end)
end)

test('unstaging rows of a new file is refused once an empty version is committed', function()
  helpers.with_repo(function(repo)
    repo.write('kept.txt', { 'x' })
    repo.commit('init')
    repo.write('new.txt', { 'one', 'two' })
    repo.git('add', 'new.txt')
    local rows, entry, src = view_rows(repo, 'new.txt')
    local picked = index.selection(rows, 1, #rows, 'unstage')

    repo.write('new.txt', {})
    repo.git('add', 'new.txt')
    repo.git('commit', '-qm', 'outside')
    repo.write('new.txt', { 'one', 'two' })
    repo.git('add', 'new.txt')
    local why = index.write('unstage', entry, src, picked, repo.root)
    assert(why and why:find('has changed since', 1, true), why)
    eq('M  new.txt\n', repo.git('status', '--short'))
  end)
end)
