local commit = require('gitview.commit')
local git = require('gitview.git')
local helpers = dofile('tests/helpers.lua')

local test, eq = _G.test, _G.eq

--- @param message string
--- @param amend boolean
--- @param cwd string
--- @return gitview.GitResult
local function commit_now(message, amend, cwd)
  local res
  commit.start(message, amend, cwd, function(r)
    res = r
  end)
  assert(vim.wait(5000, function()
    return res ~= nil
  end))
  return res
end

test('commit: amending is refused with no HEAD and during a merge', function()
  helpers.with_repo(function(repo)
    eq('there is no commit to amend', commit.refusal(true, repo.root))
    eq(nil, commit.refusal(false, repo.root))
    repo.write('a.txt', { 'a' })
    repo.commit('first')
    eq(nil, commit.refusal(true, repo.root))
    repo.git('checkout', '-q', '-b', 'side')
    repo.write('a.txt', { 'side' })
    repo.commit('side')
    repo.git('checkout', '-q', '-')
    repo.write('a.txt', { 'main' })
    repo.commit('main')
    pcall(repo.git, 'merge', '-q', 'side')
    assert(commit.refusal(true, repo.root):match('merge'))
    eq(nil, commit.refusal(false, repo.root))
  end)
end)

test('commit: the initial message is MERGE_MSG, SQUASH_MSG or HEAD as it is', function()
  helpers.with_repo(function(repo)
    eq({}, commit.initial_message(false, repo.root))
    repo.write('a.txt', { 'a' })
    repo.git('add', '-A')
    repo.git('commit', '-q', '-m', 'subject', '-m', 'body')
    eq({ 'subject', '', 'body' }, commit.initial_message(true, repo.root))

    local dir = assert(git.dir(repo.root))
    vim.fn.writefile({ 'squashed', '# comment' }, dir .. '/SQUASH_MSG')
    eq({ 'squashed', '# comment' }, commit.initial_message(false, repo.root))
    vim.fn.writefile({ 'merged', '' }, dir .. '/MERGE_MSG')
    eq({ 'merged' }, commit.initial_message(false, repo.root))
  end)
end)

test('commit: comment lines are stripped unless commit.cleanup says otherwise', function()
  helpers.with_repo(function(repo)
    eq({ '--cleanup=strip' }, commit.cleanup_args(repo.root))
    repo.git('config', 'commit.cleanup', 'default')
    eq({ '--cleanup=strip' }, commit.cleanup_args(repo.root))
    repo.git('config', 'commit.cleanup', 'whitespace')
    eq({}, commit.cleanup_args(repo.root))

    repo.write('a.txt', { 'a' })
    repo.git('add', '-A')
    assert(commit_now('kept\n# comment\n', false, repo.root).ok)
    eq('kept\n# comment\n\n', repo.git('log', '-1', '--format=%B'))
  end)
end)

test('commit: commits and amends the message given', function()
  helpers.with_repo(function(repo)
    repo.write('a.txt', { 'a' })
    repo.git('add', '-A')
    assert(commit_now('first\n\n# dropped\nbody\n', false, repo.root).ok)
    eq('first\n\nbody\n\n', repo.git('log', '-1', '--format=%B'))
    eq('first', vim.trim(repo.git('log', '-1', '--format=%s')))

    assert(commit_now('amended\n', true, repo.root).ok)
    eq('amended', vim.trim(repo.git('log', '--format=%s')))
    assert(commit.describe_head(repo.root):match('^%x+ amended$'))

    local res = commit_now('nothing\n', false, repo.root)
    assert(not res.ok)
    assert(res.stderr ~= '' or res.stdout ~= '')
  end)
end)

test('commit: a hook cannot open the terminal', function()
  helpers.with_repo(function(repo)
    repo.write('a.txt', { 'a' })
    repo.git('add', '-A')
    local hook = repo.root .. '/.git/hooks/pre-commit'
    vim.fn.writefile({
      '#!/bin/sh',
      'if : < /dev/tty; then echo opened >&2; exit 1; fi',
      'echo no-tty >&2',
      'exit 1',
    }, hook)
    vim.uv.fs_chmod(hook, tonumber('755', 8))
    local res = commit_now('msg\n', false, repo.root)
    assert(not res.ok)
    assert(res.stderr:match('no%-tty'), res.stderr)
  end)
end)

test('commit: terminating stops the hooks as well', function()
  helpers.with_repo(function(repo)
    repo.write('a.txt', { 'a' })
    repo.git('add', '-A')
    local hook = repo.root .. '/.git/hooks/pre-commit'
    vim.fn.writefile({ '#!/bin/sh', 'sleep 30', 'exit 0' }, hook)
    vim.uv.fs_chmod(hook, tonumber('755', 8))
    local res
    local started = vim.uv.now()
    local proc = commit.start('msg\n', false, repo.root, function(r)
      res = r
    end)
    vim.wait(200)
    git.terminate(proc)
    assert(vim.wait(5000, function()
      return res ~= nil
    end))
    assert(not res.ok)
    assert(vim.uv.now() - started < 5000)
    assert(not git.has_head(repo.root))
  end)
end)

test('commit: a signed commit is read without its signature check', function()
  if vim.fn.executable('ssh-keygen') == 0 then
    return
  end
  local git = require('gitview.git')
  helpers.with_repo(function(repo)
    local key = vim.fs.dirname(repo.root) .. '/key'
    local made = vim.system({ 'ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', key }):wait()
    assert(made.code == 0, made.stderr)
    repo.git('config', 'gpg.format', 'ssh')
    repo.git('config', 'user.signingkey', key .. '.pub')
    repo.git('config', 'log.showSignature', 'true')
    repo.write('a.txt', { 'one' })
    repo.git('add', 'a.txt')
    repo.git('commit', '-qS', '-m', 'signed')
    local sha = vim.trim(repo.git('rev-parse', '--short', 'HEAD'))
    assert(repo.git('log', '--format=%h') ~= sha .. '\n', 'expected git to print the check')

    local commits = assert(git.log(10, repo.root))
    eq({ sha }, vim.tbl_map(function(c)
      return c.sha
    end, commits))
    eq({ 'signed' }, commit.initial_message(true, repo.root))
    eq(sha .. ' signed', commit.describe_head(repo.root))
    local detail = assert(git.commit_detail(commits[1], git.commit_range(commits[1]), repo.root, 80))
    eq('test <test@example.com>', detail.author)
  end)
end)
