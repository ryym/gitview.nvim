local git = require('gitview.git')
local source = require('gitview.diff.source')
local status = require('gitview.status')
local helpers = dofile('tests/helpers.lua')

local test, eq = _G.test, _G.eq

-- The working tree has no revision to read a blob from, so a range ending there
-- reads the new side from the file itself.
test('a range ending at the working tree reads the new side from the file', function()
  helpers.with_repo(function(repo)
    repo.write('a.txt', { 'one' })
    repo.write('b.txt', { 'one' })
    repo.commit('first')
    local sha = assert(git.log(1, repo.root))[1].sha
    repo.write('a.txt', { 'two' })
    repo.git('add', 'a.txt')
    repo.write('a.txt', { 'three' })
    vim.fn.delete(repo.root .. '/b.txt')

    local sources = assert(source.for_range({ old = sha }, repo.root))
    local by_label = {}
    for _, src in ipairs(sources) do
      by_label[src.label] = src
    end
    -- the index's `two` is skipped over: the new side is the working tree
    eq({ 'one' }, by_label['a.txt'].old_lines)
    eq({ 'three' }, by_label['a.txt'].new_lines)
    eq({ 'one' }, by_label['b.txt'].old_lines)
    eq({}, by_label['b.txt'].new_lines)
  end)
end)

-- A buffer loaded before the file was written from outside still holds the old
-- lines until Neovim reloads it. Read from there, the new side would equal the
-- old one and a change git lists would show as none.
test('the working tree is read from disk even when the file is loaded', function()
  helpers.with_repo(function(repo)
    repo.write('a.txt', { 'one' })
    repo.commit('first')
    local sha = assert(git.log(1, repo.root))[1].sha
    local buf = vim.fn.bufadd(repo.root .. '/a.txt')
    vim.fn.bufload(buf)
    repo.write('a.txt', { 'two' })

    local sources = assert(source.for_range({ old = sha }, repo.root))
    eq({ 'two' }, sources[1].new_lines)
    vim.api.nvim_buf_delete(buf, { force = true })
  end)
end)

--- @param repo gitview.TestRepo
--- @param path string
--- @return gitview.Stored
local function stored(repo, path)
  return git.stored({ path }, repo.root)[path]
end

--- What `git add` makes of a file, as `git.stored` gives it.
local function added(repo, path)
  repo.git('add', '--', path)
  local contents, shas = git.batch_show({ ':' .. path }, repo.root)
  return { lines = contents[1], sha = shas[1] }
end

test('stored: a file is read as `git add` would store it', function()
  local crlf, lf = 'a\r\nb\r\n', 'a\nb\n'
  for _, case in ipairs({
    { 'false', nil, crlf },
    { 'false', nil, lf },
    { 'true', nil, crlf },
    { 'true', nil, lf },
    { 'true', nil, nil },
    { 'input', nil, crlf },
    { 'input', nil, lf },
    { 'false', 'text=auto', crlf },
    { 'false', 'text', crlf },
  }) do
    local autocrlf, attribute, index = unpack(case, 1, 3)
    helpers.with_repo(function(repo)
      repo.git('config', 'core.autocrlf', 'false')
      if index then
        repo.write_raw('f', index)
        repo.git('add', 'f')
      end
      if attribute then
        repo.write('.gitattributes', { 'f ' .. attribute })
      end
      repo.git('config', 'core.autocrlf', autocrlf)
      repo.write_raw('f', 'a\r\nB\r\n')
      local got = stored(repo, 'f')
      eq(got.sha, git.stored_hashes({ 'f' }, repo.root).f.sha)
      eq(added(repo, 'f'), got)
    end)
  end
end)

test('stored: neither the index nor the object database is written', function()
  helpers.with_repo(function(repo)
    repo.write('f', { 'one' })
    repo.commit('init')
    repo.write('f', { 'two' })
    local objects, index = repo.git('count-objects', '-v'), repo.read('.git/index')
    eq({ 'two' }, stored(repo, 'f').lines)
    eq(objects, repo.git('count-objects', '-v'))
    eq(index, repo.read('.git/index'))
  end)
end)

test('stored: a byte order mark is kept, and a symlink is its target path', function()
  helpers.with_repo(function(repo)
    repo.write_raw('bom', '\239\187\191a\n')
    vim.uv.fs_symlink('bom', repo.root .. '/link')
    eq({ '\239\187\191a' }, stored(repo, 'bom').lines)
    eq({ 'bom' }, stored(repo, 'link').lines)
    vim.fn.mkdir(repo.root .. '/dir')
    eq({ lines = {} }, stored(repo, 'dir'))
    eq({ lines = {} }, stored(repo, 'gone'))
  end)
end)

test('stored: core.safecrlf does not keep a file from being read', function()
  helpers.with_repo(function(repo)
    repo.write('f', { 'one' })
    repo.git('config', 'core.autocrlf', 'true')
    repo.git('config', 'core.safecrlf', 'true')
    eq({ 'one' }, stored(repo, 'f').lines)
  end)
end)

test('stored: files that cannot be read say why and leave the others alone', function()
  helpers.with_repo(function(repo)
    local paths = {}
    for i = 1, 7 do
      paths[i] = i .. '.txt'
      repo.write(paths[i], { 'one' })
    end
    repo.commit('init')
    for _, path in ipairs(paths) do
      repo.write(path, { 'two' })
    end
    repo.write('.gitattributes', { '3.txt filter=broken', '6.txt filter=broken' })
    repo.git('config', 'filter.broken.clean', 'false')
    repo.git('config', 'filter.broken.required', 'true')
    for path, file in pairs(git.stored(paths, repo.root)) do
      if path == '3.txt' or path == '6.txt' then
        eq({}, file.lines)
        assert(file.err:find('filter', 1, true), file.err)
        assert(not file.err:find('\n'), file.err)
      else
        eq({ { 'two' } }, { file.lines, file.err })
      end
    end
  end)
end)

test('a file that cannot be read is listed apart from the ones that can', function()
  helpers.with_repo(function(repo)
    repo.write('a', { 'one' })
    repo.write('b', { 'one' })
    repo.write('c', { 'one' })
    repo.commit('first')
    local sha = assert(git.log(1, repo.root))[1].sha
    -- Not of the same size, or git reads the file whenever it writes an index
    -- as new as the file.
    repo.write('a', { 'two', 'three' })
    repo.write('b', { 'two', 'three' })
    repo.write('.git/info/attributes', { 'a filter=broken', 'new filter=broken' })
    repo.git('config', 'filter.broken.clean', 'false')
    repo.git('config', 'filter.broken.required', 'true')
    vim.fn.delete(repo.root .. '/c')
    repo.write('new', { 'one' })

    local function check(sources, skipped)
      eq({ 'b', 'c' }, vim.tbl_map(function(src)
        return src.label
      end, sources))
      eq({ 'a', 'new' }, vim.tbl_map(function(f)
        return f.path
      end, skipped.unreadable))
    end
    local entries = assert(status.list(repo.root))
    check(source.for_entries(entries, repo.root))
    check(source.for_range({ old = sha }, repo.root))
    local change = { status = 'M', path = 'a', old_path = 'a', binary = false }
    assert(source.for_range_change({ old = sha }, change, repo.root).stored.err)
    assert(source.for_entry(entries[1], repo.root).stored.err)
  end)
end)

test('an unmerged file is read as it is on disk, for its markers', function()
  helpers.with_repo(function(repo)
    repo.git('config', 'core.autocrlf', 'false')
    repo.write_raw('f', 'one\r\n')
    repo.commit('first')
    local sha = assert(git.log(1, repo.root))[1].sha
    repo.git('checkout', '-qb', 'other')
    repo.write_raw('f', 'theirs\r\n')
    repo.commit('theirs')
    repo.git('checkout', '-q', '-')
    repo.write_raw('f', 'ours\r\n')
    repo.commit('ours')
    pcall(repo.git, 'merge', 'other')
    repo.git('config', 'core.autocrlf', 'true')
    repo.write('.git/info/attributes', { 'f filter=pointer' })
    repo.git('config', 'filter.pointer.clean', 'echo pointer')

    local on_disk = git.blob_lines(repo.read('f'))
    assert(on_disk[1]:find('^<<<<<<<.*\r$'), on_disk[1])
    eq(on_disk, source.for_entries(assert(status.list(repo.root)), repo.root)[1].new_lines)
    eq(on_disk, assert(source.for_range({ old = sha }, repo.root))[1].new_lines)
  end)
end)

test('no file name brings in the contents of another file', function()
  helpers.with_repo(function(repo)
    repo.write('foo', { 'one' })
    repo.write('z', { 'one' })
    repo.commit('first')
    repo.write('foo', { 'two' })
    repo.write('z', { 'zed' })
    repo.write('0:foo', { 'mine' })
    repo.write_raw('a\nb', 'x\n')

    local sources, skipped = source.for_entries(assert(status.list(repo.root)), repo.root)
    local lines = {}
    for _, src in ipairs(sources) do
      lines[src.label] = src.new_lines
    end
    eq({ ['0:foo'] = { 'mine' }, foo = { 'two' }, z = { 'zed' } }, lines)
    eq({ { path = 'a\nb', err = 'its name has a newline' } }, skipped.unreadable)
  end)
end)

test('stored: a split index leaves nothing in the repository', function()
  helpers.with_repo(function(repo)
    repo.write_raw('f', 'one\r\n')
    repo.commit('first')
    repo.git('config', 'core.splitIndex', 'true')
    repo.write_raw('f', 'two\r\n')
    eq({ 'two\r' }, stored(repo, 'f').lines)
    eq({}, vim.fn.glob(repo.root .. '/.git/sharedindex.*', false, true))
  end)
end)
