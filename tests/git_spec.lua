local git = require('gitview.git')
local helpers = dofile('tests/helpers.lua')

local test, eq = _G.test, _G.eq

--- `git diff --raw --numstat -z` emits NUL-separated records.
local function z(...)
  return table.concat({ ... }, '\0') .. '\0'
end

--- @param status string
local function raw(status)
  return (':100644 100644 1234567 89abcde %s'):format(status)
end

test('parses ordinary statuses', function()
  eq(
    {
      { status = 'M', path = 'a.txt', old_path = 'a.txt', binary = false },
      { status = 'A', path = 'b.txt', old_path = 'b.txt', binary = false },
      { status = 'D', path = 'c d.txt', old_path = 'c d.txt', binary = false },
    },
    git.parse_changes(
      z(
        raw('M'),
        'a.txt',
        raw('A'),
        'b.txt',
        raw('D'),
        'c d.txt',
        '1\t1\ta.txt',
        '1\t0\tb.txt',
        '0\t1\tc d.txt'
      )
    )
  )
end)

test('parses the two paths of a rename', function()
  eq(
    {
      { status = 'R', path = 'new.txt', old_path = 'old.txt', binary = false },
      { status = 'M', path = 'z.txt', old_path = 'z.txt', binary = false },
    },
    git.parse_changes(
      z(
        raw('R100'),
        'old.txt',
        'new.txt',
        raw('M'),
        'z.txt',
        '0\t0\t',
        'old.txt',
        'new.txt',
        '1\t1\tz.txt'
      )
    )
  )
end)

test('marks binary files, a rename by its new path', function()
  local changes = git.parse_changes(
    z(
      raw('R090'),
      'old.bin',
      'new.bin',
      raw('M'),
      'a.txt',
      raw('M'),
      'b.bin',
      '-\t-\t',
      'old.bin',
      'new.bin',
      '1\t0\ta.txt',
      '-\t-\tb.bin'
    )
  )
  eq({ true, false, true }, { changes[1].binary, changes[2].binary, changes[3].binary })
end)

test('parses an empty diff', function()
  eq({}, git.parse_changes(''))
end)

test('a content that cannot be read costs the binary flags, not the listing', function()
  helpers.with_repo(function(repo)
    repo.write('a.txt', { 'one' })
    repo.git('add', '-A')
    repo.git('commit', '-qm', 'one')
    local sha = vim.trim(repo.git('rev-parse', 'HEAD:a.txt'))
    repo.write('a.txt', { 'two' })
    repo.git('add', '-A')
    vim.fn.delete(('%s/.git/objects/%s/%s'):format(repo.root, sha:sub(1, 2), sha:sub(3)))
    local changes = assert(git.changed_staged(repo.root))
    eq({ 'a.txt', 'M' }, { changes[1].path, changes[1].status })
  end)
end)

test('parses a cat-file batch stream', function()
  -- `<sha> <type> <size>` then exactly size bytes, then a newline.
  local out = table.concat({
    ('a'):rep(40) .. ' blob 7\nfoo\nbar\n',
    ('b'):rep(40) .. ' blob 4\nbaz\n\n',
  })
  eq({ { 'foo', 'bar' }, { 'baz' } }, git.parse_batch(out))
end)

test('reports missing objects in place', function()
  local out = table.concat({
    'HEAD:gone.txt missing\n',
    ('a'):rep(40) .. ' blob 4\nhey\n\n',
  })
  eq({ false, { 'hey' } }, git.parse_batch(out))
end)

test('a header line inside the content is not mistaken for a header', function()
  -- Content that looks like a batch header must be consumed by its size, not
  -- rescanned; only positional order links a result back to its request.
  local fake = ('c'):rep(40) .. ' blob 99'
  local body = fake .. '\ntail'
  local out = ('a'):rep(40) .. (' blob %d\n'):format(#body) .. body .. '\n'
  eq({ { fake, 'tail' } }, git.parse_batch(out))
end)

test('parses an empty batch', function()
  eq({}, git.parse_batch(''))
end)

test('keeps an empty blob distinct from a missing one', function()
  local out = ('a'):rep(40) .. ' blob 0\n\n'
  eq({ {} }, git.parse_batch(out))
end)

test('parses a NUL-separated path list', function()
  -- The stream is terminated rather than separated, so the trailing empty
  -- field is not a path.
  eq({ 'a.txt', 'dir/b b.txt' }, git.parse_paths(z('a.txt', 'dir/b b.txt')))
  eq({}, git.parse_paths(''))
end)

test('resolves the git directory of a repository and of a worktree', function()
  helpers.with_repo(function(repo)
    repo.write('a.txt', { 'one' })
    repo.commit('init')
    eq(repo.root .. '/.git', git.dir(repo.root))

    -- A linked worktree has a `.git` file rather than a directory, and the
    -- directory it names is the one its index lives in.
    local tree = repo.root .. '/../gitview-test-worktree'
    vim.fn.delete(tree, 'rf')
    repo.git('worktree', 'add', '-q', tree)
    eq(repo.root .. '/.git/worktrees/gitview-test-worktree', git.dir(tree))
    vim.fn.delete(tree, 'rf')
  end)
end)

test('reports no git directory outside a repository', function()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, 'p')
  eq(nil, git.dir(dir))
  vim.fn.delete(dir, 'rf')
end)

test('finds the repository of the current directory, not of the current buffer', function()
  helpers.with_repo(function(repo)
    helpers.with_repo(function(other)
      other.write('a.txt', { 'a' })
      local cwd = vim.fn.getcwd()
      vim.cmd.edit(other.root .. '/a.txt')
      vim.cmd.cd(repo.root)
      local ok, root = pcall(git.current_root)
      vim.cmd.cd(cwd)
      vim.cmd('bwipeout!')
      eq(true, ok)
      eq(repo.root, root)
    end)
  end)
end)

test('tells a repository with a commit from one without', function()
  helpers.with_repo(function(repo)
    eq(false, git.has_head(repo.root))
    repo.write('a.txt', { 'one' })
    repo.commit('init')
    eq(true, git.has_head(repo.root))
  end)
end)

test('async runs git without blocking and hands over what it returned', function()
  helpers.with_repo(function(repo)
    local got
    git.async(function()
      return git.has_head(repo.root), git.dir(repo.root)
    end, function(...)
      got = { ... }
    end)
    -- Both commands are still running: nothing has had a chance to finish them.
    eq(nil, got)
    vim.wait(5000, function()
      return got ~= nil
    end)
    eq({ nil, false, repo.root .. '/.git' }, got)
  end)
end)

test('async finishes at once when no command is run', function()
  local got
  git.async(function()
    return 1, nil, 3
  end, function(...)
    got = { n = select('#', ...), ... }
  end)
  eq({ n = 4, nil, 1, nil, 3 }, got)
end)

test('async hands over an error raised before or after a command', function()
  helpers.with_repo(function(repo)
    for _, after in ipairs({ false, true }) do
      local got
      git.async(function()
        if after then
          git.has_head(repo.root)
        end
        error('boom')
      end, function(...)
        got = { ... }
      end)
      assert(vim.wait(5000, function()
        return got ~= nil
      end))
      eq(1, #got)
      assert(got[1]:find('boom', 1, true), got[1])
    end
  end)
end)

test('run blocks as before outside async', function()
  helpers.with_repo(function(repo)
    eq(false, git.has_head(repo.root))
  end)
end)

--- `git log -z --format=...` separates commits with NUL and the fields within
--- one with a unit separator.
local function log_z(...)
  return table.concat({ ... }, '\0') .. '\0'
end

--- @param ... string
local function rec(...)
  return table.concat({ ... }, '\31')
end

test('parses a commit log', function()
  eq({
    {
      sha = 'abc1234',
      full_sha = 'abc1234ffff',
      parents = { 'def5678' },
      subject = 'do a thing',
      author = 'Ada',
      when = '2 days ago',
    },
  }, git.parse_log(log_z(rec('abc1234', 'abc1234ffff', 'def5678', 'do a thing', 'Ada', '2 days ago'))))
end)

-- The root commit has no parent, and a merge has more than one. Which it is
-- decides what the commit can be compared against.
test('parses the parent list of a root commit and of a merge', function()
  local commits = git.parse_log(log_z(
    rec('m000000', 'm000000ffff', 'p111111 p222222', 'merge', 'Ada', 'now'),
    rec('r000000', 'r000000ffff', '', 'root', 'Ada', 'now')
  ))
  eq({ 'p111111', 'p222222' }, commits[1].parents)
  eq({}, commits[2].parents)
end)

-- A subject may hold anything but a newline, which is why the fields are
-- separated by a unit separator rather than by anything more plausible.
test('keeps a subject containing separators intact', function()
  local commits = git.parse_log(log_z(rec('abc1234', 'abc1234ffff', 'p', 'fix a | b, and "c"', 'Ada', 'now')))
  eq('fix a | b, and "c"', commits[1].subject)
end)

test('parses an empty log', function()
  eq({}, git.parse_log(''))
end)

test('lists the log of a real repository, newest first', function()
  helpers.with_repo(function(repo)
    repo.write('a.txt', { 'one' })
    repo.commit('first')
    repo.write('a.txt', { 'two' })
    repo.commit('second')

    local commits = assert(git.log(10, repo.root))
    eq(2, #commits)
    eq('second', commits[1].subject)
    eq('first', commits[2].subject)
    eq({}, commits[2].parents)
    eq(commits[2].sha, commits[1].parents[1])
    eq(commits[1].sha, commits[1].full_sha:sub(1, #commits[1].sha))
  end)
end)

test('lists the log of a span, without what its start has', function()
  helpers.with_repo(function(repo)
    for _, msg in ipairs({ 'first', 'second', 'third' }) do
      repo.write('a.txt', { msg })
      repo.commit(msg)
    end
    local function subjects(span)
      return vim.tbl_map(function(c)
        return c.subject
      end, assert(git.log(10, repo.root, span)))
    end
    eq({ 'third', 'second' }, subjects({ from = 'HEAD~2' }))
    eq({ 'second' }, subjects({ from = 'HEAD~2', to = 'HEAD~1' }))
    eq({ 'second', 'first' }, subjects({ to = 'HEAD~1' }))
  end)
end)

test('lists the log beside a file named HEAD', function()
  helpers.with_repo(function(repo)
    repo.write('HEAD', { 'a file' })
    repo.commit('first')
    eq('first', assert(git.log(10, repo.root))[1].subject)
  end)
end)

-- A local branch serves as the upstream as well as a remote one would: what is
-- asked is only which commits one has and the other does not.
test('lists the commits the upstream does not have', function()
  helpers.with_repo(function(repo)
    repo.write('a.txt', { 'one' })
    repo.commit('first')
    repo.git('branch', 'base')
    repo.git('branch', '--set-upstream-to=base')
    repo.write('a.txt', { 'two' })
    repo.commit('second')

    local commits = assert(git.log(10, repo.root))
    local upstream = assert(git.upstream(repo.root))
    eq({ sha = commits[2].full_sha, ref = 'refs/heads/base', name = 'base' }, upstream)
    eq({ [commits[1].full_sha] = true }, git.unpushed(10, upstream.sha, repo.root))
  end)
end)

test('lists no unpushed commits when everything is pushed', function()
  helpers.with_repo(function(repo)
    repo.write('a.txt', { 'one' })
    repo.commit('first')
    repo.git('branch', 'base')
    repo.git('branch', '--set-upstream-to=base')

    eq({}, git.unpushed(10, assert(git.upstream(repo.root)).sha, repo.root))
  end)
end)

--- Make `trunk` the default branch, as a clone of a remote whose HEAD is it
--- would.
--- @param repo gitview.TestRepo
local function default_trunk(repo)
  repo.git('branch', 'trunk')
  repo.git('update-ref', 'refs/remotes/origin/trunk', 'trunk')
  repo.git('symbolic-ref', 'refs/remotes/origin/HEAD', 'refs/remotes/origin/trunk')
end

-- The default branch having moved on since does not move the point.
test('finds where HEAD branched off the default branch', function()
  helpers.with_repo(function(repo)
    repo.write('a.txt', { 'one' })
    repo.commit('first')
    default_trunk(repo)
    repo.write('a.txt', { 'two' })
    repo.commit('second')
    repo.git('switch', '-q', 'trunk')
    repo.write('b.txt', { 'one' })
    repo.commit('on trunk')
    repo.git('switch', '-q', '-')

    local commits = assert(git.log(10, repo.root))
    eq({ sha = commits[2].full_sha, ref = 'refs/heads/trunk', name = 'trunk' }, git.branch_point(repo.root))
  end)
end)

test('finds no branch point without origin/HEAD', function()
  helpers.with_repo(function(repo)
    repo.write('a.txt', { 'one' })
    repo.commit('first')
    repo.git('branch', 'trunk')
    repo.write('a.txt', { 'two' })
    repo.commit('second')
    eq(nil, git.branch_point(repo.root))
  end)
end)

test('finds no branch point when HEAD is in the default branch', function()
  helpers.with_repo(function(repo)
    repo.write('a.txt', { 'one' })
    repo.commit('first')
    default_trunk(repo)
    eq(nil, git.branch_point(repo.root))
  end)
end)

-- A linked worktree keeps only its HEAD and index in a directory of its own,
-- and shares the refs with every other worktree.
test('finds the directory the worktrees share', function()
  helpers.with_repo(function(repo)
    repo.write('a.txt', { 'one' })
    repo.commit('first')
    local other = vim.fs.dirname(repo.root) .. '/other'
    repo.git('worktree', 'add', '-q', other)

    local common = repo.root .. '/.git'
    eq(common, git.common_dir(repo.root))
    eq(common, git.common_dir(other))
    assert(git.dir(other) ~= common)
  end)
end)

-- Nothing to compare with is not the same as nothing unpushed.
test('finds no upstream on a branch that tracks nothing', function()
  helpers.with_repo(function(repo)
    repo.write('a.txt', { 'one' })
    repo.commit('first')

    eq(nil, git.upstream(repo.root))
  end)
end)

-- A root commit has no parent to compare with, so it is the one case that
-- cannot go through `git diff`.
test('lists what a root commit added', function()
  helpers.with_repo(function(repo)
    repo.write('a.txt', { 'one' })
    repo.write('b.txt', { 'two' })
    repo.commit('first')

    local commits = assert(git.log(1, repo.root))
    local changes = assert(git.changed_between(git.commit_range(commits[1]), repo.root))
    eq({ 'A', 'A' }, { changes[1].status, changes[2].status })
    eq({ 'a.txt', 'b.txt' }, { changes[1].path, changes[2].path })
  end)
end)

-- `git diff-tree -m` would emit one diff per parent with nothing to tell the
-- blocks apart, so the first parent is named explicitly instead.
test('compares a merge with its first parent only', function()
  helpers.with_repo(function(repo)
    repo.write('base.txt', { 'base' })
    repo.commit('first')
    repo.git('checkout', '-b', 'side')
    repo.write('side.txt', { 'side' })
    repo.commit('on side')
    repo.git('checkout', '-')
    repo.write('main.txt', { 'main' })
    repo.commit('on main')
    repo.git('merge', '--no-ff', 'side', '-m', 'merge side')

    local commits = assert(git.log(1, repo.root))
    eq(2, #commits[1].parents)
    local changes = assert(git.changed_between(git.commit_range(commits[1]), repo.root))
    -- Against the first parent only `side.txt` is new; `main.txt` would appear
    -- as well if the second parent were included.
    eq(1, #changes)
    eq('side.txt', changes[1].path)
  end)
end)

test('reads the whole message of a commit and its stat', function()
  helpers.with_repo(function(repo)
    repo.write('a.txt', { 'one' })
    repo.commit('first')
    repo.write('a.txt', { 'two' })
    repo.write('b.txt', { 'new' })
    repo.git('add', '-A')
    repo.git('commit', '-qm', 'second\n\nwhy it changed\n\nand more\n')

    local commits = assert(git.log(1, repo.root))
    local detail = assert(git.commit_detail(commits[1], git.commit_range(commits[1]), repo.root, 80))
    eq('test <test@example.com>', detail.author)
    assert(detail.date ~= '', 'the date should be read')
    -- the trailing newline git keeps after the body is not a line of it
    eq({ 'second', '', 'why it changed', '', 'and more' }, detail.message)
    eq({
      ' a.txt | 2 +-',
      ' b.txt | 1 +',
      ' 2 files changed, 2 insertions(+), 1 deletion(-)',
    }, detail.stat)
  end)
end)

-- `color.ui = always` colors a stat even when it is not going to a terminal,
-- and a root commit has no parent to compare against.
test('reads the stat of a root commit without colors', function()
  helpers.with_repo(function(repo)
    repo.git('config', 'color.ui', 'always')
    repo.write('a.txt', { 'one' })
    repo.commit('first')

    local commits = assert(git.log(1, repo.root))
    local detail = assert(git.commit_detail(commits[1], git.commit_range(commits[1]), repo.root, 80))
    eq({ 'first' }, detail.message)
    eq({ ' a.txt | 1 +', ' 1 file changed, 1 insertion(+)' }, detail.stat)
  end)
end)

test('keeps the stat graph short', function()
  helpers.with_repo(function(repo)
    local lines = {}
    for i = 1, 100 do
      lines[i] = tostring(i)
    end
    repo.write('a.txt', lines)
    repo.commit('first')

    local commits = assert(git.log(1, repo.root))
    local detail = assert(git.commit_detail(commits[1], git.commit_range(commits[1]), repo.root, 80))
    eq(' a.txt | 100 ' .. ('+'):rep(30), detail.stat[1])
  end)
end)

-- Git shortens a path from its start when the stat is too narrow for it.
test('lays the stat out to the width it is given', function()
  helpers.with_repo(function(repo)
    local path = ('long_'):rep(16) .. 'controller.rb'
    repo.write(path, { 'a' })
    repo.commit('first')

    local commits = assert(git.log(1, repo.root))
    local narrow = assert(git.commit_detail(commits[1], git.commit_range(commits[1]), repo.root, 60))
    assert(narrow.stat[1]:find('^ %.%.%.'), 'a narrow stat should shorten the path')
    local wide = assert(git.commit_detail(commits[1], git.commit_range(commits[1]), repo.root, 200))
    eq((' %s | 1 +'):format(path), wide.stat[1])
  end)
end)

-- The stat has to describe the same comparison as the diff under it.
test('reads the stat of a merge against its first parent', function()
  helpers.with_repo(function(repo)
    repo.write('base.txt', { 'base' })
    repo.commit('first')
    repo.git('checkout', '-b', 'side')
    repo.write('side.txt', { 'side' })
    repo.commit('on side')
    repo.git('checkout', '-')
    repo.write('main.txt', { 'main' })
    repo.commit('on main')
    repo.git('merge', '--no-ff', 'side', '-m', 'merge side')

    local commits = assert(git.log(1, repo.root))
    local detail = assert(git.commit_detail(commits[1], git.commit_range(commits[1]), repo.root, 80))
    eq({ ' side.txt | 1 +', ' 1 file changed, 1 insertion(+)' }, detail.stat)
  end)
end)

-- A range whose ends are two chosen commits is an ordinary comparison of two
-- trees, whatever either end is; only a single commit needs a parent chosen for
-- it.
test('lists what changed between two commits', function()
  helpers.with_repo(function(repo)
    repo.write('a.txt', { 'one' })
    repo.commit('first')
    repo.write('b.txt', { 'two' })
    repo.commit('second')
    repo.write('c.txt', { 'three' })
    repo.commit('third')

    local commits = assert(git.log(3, repo.root))
    local changes = assert(git.changed_between({
      old = commits[3].sha,
      new = commits[1].sha,
    }, repo.root))
    eq({ 'b.txt', 'c.txt' }, vim.tbl_map(function(c)
      return c.path
    end, changes))
  end)
end)

--- A history that forks and merges: `side` and `main` are on branches that
--- diverged, so neither is an ancestor of the other.
--- @param repo gitview.TestRepo
--- @return table<string, string> sha by subject
local function forked(repo)
  repo.write('base.txt', { 'base' })
  repo.commit('first')
  repo.git('checkout', '-q', '-b', 'side')
  repo.write('side.txt', { 'side' })
  repo.commit('on side')
  repo.git('checkout', '-q', '-')
  repo.write('main.txt', { 'main' })
  repo.commit('on main')
  repo.git('merge', '-q', '--no-ff', 'side', '-m', 'merge side')

  local by_subject = {}
  for _, c in ipairs(assert(git.log(10, repo.root))) do
    by_subject[c.subject] = c.sha
  end
  return by_subject
end

test('tells a range along one line of history from one across a fork', function()
  helpers.with_repo(function(repo)
    local sha = forked(repo)
    eq(true, git.is_ancestor(sha['first'], sha['merge side'], repo.root))
    eq(true, git.is_ancestor(sha['on side'], sha['merge side'], repo.root))
    -- the two branch tips
    eq(false, git.is_ancestor(sha['on side'], sha['on main'], repo.root))
    eq(false, git.is_ancestor(sha['on main'], sha['on side'], repo.root))
  end)
end)

-- Across a fork the comparison also undoes whatever the other side did, which
-- is exactly why it is worth saying so rather than presenting it as a stretch
-- of history.
test('a range across a fork also undoes the other side', function()
  helpers.with_repo(function(repo)
    local sha = forked(repo)
    local changes = assert(git.changed_between({
      old = sha['on side'],
      new = sha['on main'],
    }, repo.root))
    local status = {}
    for _, c in ipairs(changes) do
      status[c.path] = c.status
    end
    eq({ ['main.txt'] = 'A', ['side.txt'] = 'D' }, status)
  end)
end)

-- A merge at either end is no special case: only a single commit has to have a
-- parent chosen for it.
test('a range ending at a merge needs no parent chosen', function()
  helpers.with_repo(function(repo)
    local sha = forked(repo)
    local changes = assert(git.changed_between({
      old = sha['first'],
      new = sha['merge side'],
    }, repo.root))
    eq({ 'main.txt', 'side.txt' }, vim.tbl_map(function(c)
      return c.path
    end, changes))
  end)
end)

-- A range with no new revision ends at the working tree, so it takes in what is
-- staged and what is not alike, and what git is not tracking as well.
test('a range can end at the working tree', function()
  helpers.with_repo(function(repo)
    repo.write('staged.txt', { 'one' })
    repo.write('unstaged.txt', { 'one' })
    repo.write('gone.txt', { 'one' })
    repo.commit('first')
    local sha = assert(git.log(1, repo.root))[1].sha
    repo.write('staged.txt', { 'two' })
    repo.git('add', 'staged.txt')
    repo.write('unstaged.txt', { 'two' })
    repo.git('rm', '-q', 'gone.txt')
    repo.write('loose.txt', { 'new' })

    local changes = assert(git.changed_between({ old = sha }, repo.root))
    local status = {}
    for _, c in ipairs(changes) do
      status[c.path] = c.status
    end
    eq({
      ['staged.txt'] = 'M',
      ['unstaged.txt'] = 'M',
      ['gone.txt'] = 'D',
      ['loose.txt'] = 'A',
    }, status)
  end)
end)

-- An untracked file is put in a copy of the index, so git sees it as it sees any
-- other file: the same path the old side had is a modification rather than a
-- deletion beside an addition, and a file moved without `git mv` is a rename.
test('an untracked file is compared as git compares a tracked one', function()
  helpers.with_repo(function(repo)
    repo.write('back.txt', { 'one' })
    repo.write('moved.txt', { 'a', 'b', 'c', 'd' })
    repo.commit('first')
    local sha = assert(git.log(1, repo.root))[1].sha
    repo.git('rm', '-q', 'back.txt')
    repo.commit('second')
    repo.write('back.txt', { 'two' })
    repo.git('mv', 'moved.txt', 'kept.txt')
    repo.git('rm', '-q', '--cached', 'kept.txt')

    local before = repo.git('status', '--porcelain')
    local changes = assert(git.changed_between({ old = sha }, repo.root))
    local status = {}
    for _, c in ipairs(changes) do
      status[c.old_path .. ' -> ' .. c.path] = c.status
    end
    eq({ ['back.txt -> back.txt'] = 'M', ['moved.txt -> kept.txt'] = 'R' }, status)
    -- the real index is left as it was
    eq(before, repo.git('status', '--porcelain'))
  end)
end)

-- The session has listed the untracked files already, and hands them over
-- rather than have the working tree walked again.
test('a range to the working tree takes the untracked files it is given', function()
  helpers.with_repo(function(repo)
    repo.write('a.txt', { 'one' })
    repo.commit('first')
    local sha = assert(git.log(1, repo.root))[1].sha
    repo.write('listed.txt', { 'new' })
    repo.write('unlisted.txt', { 'new' })

    local changes = assert(git.changed_between({ old = sha }, repo.root, { 'listed.txt' }))
    eq({ 'listed.txt' }, vim.tbl_map(function(c)
      return c.path
    end, changes))
  end)
end)

test('an untracked file with glob characters brings in no other file', function()
  helpers.with_repo(function(repo)
    repo.write('a.txt', { 'one' })
    repo.commit('first')
    local sha = assert(git.log(1, repo.root))[1].sha
    repo.write('b[1].txt', { 'new' })
    repo.write('b1.txt', { 'new' })

    local changes = assert(git.changed_between({ old = sha }, repo.root, { 'b[1].txt' }))
    eq({ 'b[1].txt' }, vim.tbl_map(function(c)
      return c.path
    end, changes))
  end)
end)

-- git reads a file whose time is no older than the index's, since its stat
-- cannot tell it apart from the version the index was written with. A copy of
-- the index made at the time of the diff would be newer than such a file.
test('a range to the working tree sees a file rewritten as the index was written', function()
  helpers.with_repo(function(repo)
    -- In the past, so that a copy made now is newer. The rewrite keeps
    -- the size and the time the index has for the file, and the index is
    -- written in that second too, as when an edit follows a commit at once.
    local then_ = os.time() - 10
    local function at_then(path)
      vim.uv.fs_utime(repo.root .. '/' .. path, then_, then_)
    end
    repo.write('a.txt', { 'one' })
    at_then('a.txt')
    repo.commit('first')
    local sha = assert(git.log(1, repo.root))[1].sha
    repo.write('a.txt', { 'two' })
    at_then('a.txt')
    at_then('.git/index')
    repo.write('new.txt', { 'new' })

    local changes = assert(git.changed_between({ old = sha }, repo.root, { 'new.txt' }))
    eq({ 'a.txt', 'new.txt' }, vim.tbl_map(function(c)
      return c.path
    end, changes))
  end)
end)

-- One record per merge stage, so a path both sides changed comes three times.
test('parses the unmerged paths of the index', function()
  local out = z(
    '100644 aaaa 1\tboth.txt',
    '100644 bbbb 2\tboth.txt',
    '100644 cccc 3\tboth.txt',
    '100644 dddd 2\tsp ace.txt'
  )
  eq({ ['both.txt'] = true, ['sp ace.txt'] = true }, git.parse_unmerged(out))
  eq({}, git.parse_unmerged(''))
end)

-- `git diff <commit>` itself lists an unmerged path as `M`, its conflict
-- markers as lines added.
test('a range to the working tree lists an unmerged path as U', function()
  helpers.with_repo(function(repo)
    repo.write('fight.txt', { 'base' })
    repo.write('calm.txt', { 'one' })
    repo.commit('init')
    repo.git('checkout', '-q', '-b', 'other')
    repo.write('fight.txt', { 'theirs' })
    repo.commit('theirs')
    repo.git('checkout', '-q', '-')
    repo.write('fight.txt', { 'ours' })
    repo.commit('ours')
    local sha = assert(git.log(1, repo.root))[1].sha
    vim.system({ 'git', 'merge', 'other' }, { cwd = repo.root, text = true }):wait()
    repo.write('calm.txt', { 'two' })

    local changes = assert(git.changed_between({ old = sha }, repo.root, {}))
    local status = {}
    for _, c in ipairs(changes) do
      status[c.path] = c.status
    end
    eq({ ['calm.txt'] = 'M', ['fight.txt'] = 'U' }, status)
  end)
end)

-- Captured from `git merge-tree --write-tree -z --name-only` on a merge where
-- `d` was deleted on one side and changed on the other, and `f` changed on both.
test('parses a merge redone with conflicts', function()
  local out = table.concat({
    'tree',
    'd',
    'f',
    '',
    '1',
    'd',
    'CONFLICT (modify/delete)',
    'CONFLICT (modify/delete): d deleted in b and modified in a.\n',
    '1',
    'f',
    'Auto-merging',
    'Auto-merging f\n',
    '1',
    'f',
    'CONFLICT (contents)',
    'CONFLICT (content): Merge conflict in f\n',
    '',
  }, '\0')
  eq({
    tree = 'tree',
    conflicts = { d = 'CONFLICT (modify/delete)', f = 'CONFLICT (contents)' },
  }, git.parse_remerge(out))
end)

test('parses a merge redone cleanly', function()
  eq({ tree = 'tree', conflicts = {} }, git.parse_remerge('tree\0'))
end)

test('redoes a merge without touching the working tree or the index', function()
  helpers.with_repo(function(repo)
    repo.write('f', { 'a', 'b', 'c' })
    repo.commit('base')
    repo.git('branch', '-M', 'main')
    repo.git('checkout', '-q', '-b', 'side')
    repo.write('f', { 'a', 'B-side', 'c' })
    repo.commit('side')
    repo.git('checkout', '-q', 'main')
    repo.write('f', { 'a', 'B-main', 'c' })
    repo.write('g', { 'g' })
    repo.commit('main')
    local status = repo.git('status', '--porcelain')

    local r = assert(git.remerge('main', 'side', repo.root))
    eq({ f = 'CONFLICT (contents)' }, r.conflicts)
    local merged = repo.git('show', r.tree .. ':f')
    assert(merged:find('<<<<<<<', 1, true), merged)
    eq('g\n', repo.git('show', r.tree .. ':g'))
    eq(status, repo.git('status', '--porcelain'))
    eq({ 'a', 'B-main', 'c' }, vim.fn.readfile(repo.root .. '/f'))

    local clean = assert(git.remerge('main', 'main~1', repo.root))
    eq({}, clean.conflicts)
  end)
end)

test('changes are listed even when the contents of a file cannot be read', function()
  helpers.with_repo(function(repo)
    repo.write('a', { 'one' })
    repo.write('gone', { 'one' })
    repo.commit('first')
    repo.write('a', { 'two', 'three' })
    vim.fn.delete(repo.root .. '/gone')
    repo.write('new', { 'one' })
    repo.write('.git/info/attributes', { 'a filter=broken', 'new filter=broken' })
    repo.git('config', 'filter.broken.clean', 'false')
    repo.git('config', 'filter.broken.required', 'true')

    local function listed(changes)
      return vim.tbl_map(function(c)
        return c.status .. ' ' .. c.path
      end, assert(changes))
    end
    eq({ 'M a', 'D gone' }, listed(git.changed_unstaged(repo.root)))
    eq({ 'M a', 'D gone', 'A new' }, listed(git.changed_between({ old = 'HEAD' }, repo.root)))
  end)
end)
