local session = require('gitview.ui.session')
local actions = require('gitview.actions')
local helpers = dofile('tests/helpers.lua')

local test, eq = _G.test, _G.eq

--- @param s gitview.Session
local function settle(s)
  local done = vim.wait(5000, function()
    return not s.reading and not s.committing
  end)
  assert(done, 'the status read or the commit never ended')
end

--- Run `fn` as `helpers.with_session` does, and end a commit it leaves running.
--- @param setup fun(repo: gitview.TestRepo)
--- @param fn fun(s: gitview.Session, repo: gitview.TestRepo)
local function with_session(setup, fn)
  helpers.with_session(setup, function(s, repo)
    local ok, err = pcall(fn, s, repo)
    local notify = vim.notify
    vim.notify = function() end
    if s.committing then
      require('gitview.git').terminate(s.committing.proc)
    end
    settle(s)
    session.close(s)
    vim.notify = notify
    if not ok then
      error(err, 0)
    end
  end)
end

--- What `fn` said through `vim.notify`, without the prefix.
--- @param fn fun()
--- @return string[]
local function notified(fn)
  local notify = vim.notify
  local messages = {}
  vim.notify = function(msg)
    messages[#messages + 1] = (msg:gsub('^gitview: ', ''))
  end
  local ok, err = pcall(fn)
  vim.notify = notify
  assert(ok, err)
  return messages
end

--- Answer `vim.fn.confirm` with `choice` while `fn` runs.
--- @param choice integer
--- @param fn fun()
--- @return string[] the questions asked
local function confirming(choice, fn)
  local confirm = vim.fn.confirm
  local asked = {}
  vim.fn.confirm = function(question)
    asked[#asked + 1] = question
    return choice
  end
  local ok, err = pcall(fn)
  vim.fn.confirm = confirm
  assert(ok, err)
  return asked
end

--- A staged change on top of one commit.
local function staged(repo)
  repo.write('a.txt', { 'a' })
  repo.commit('first')
  repo.write('a.txt', { 'a', 'b' })
  repo.git('add', '-A')
end

--- A pre-commit hook that holds the commit until `release` is called.
--- @param repo gitview.TestRepo
--- @param code? integer what the hook exits with once released
--- @return fun() release
local function holding_hook(repo, code)
  local gate = repo.root .. '/.git/gate'
  local hook = repo.root .. '/.git/hooks/pre-commit'
  vim.fn.writefile({
    '#!/bin/sh',
    ('while [ ! -f %q ]; do sleep 0.05; done'):format(gate),
    'exit ' .. (code or 0),
  }, hook)
  vim.uv.fs_chmod(hook, tonumber('755', 8))
  return function()
    vim.fn.writefile({}, gate)
  end
end

--- @param repo gitview.TestRepo
--- @param lines string[]
local function failing_hook(repo, lines)
  local hook = repo.root .. '/.git/hooks/pre-commit'
  vim.fn.writefile(vim.list_extend({ '#!/bin/sh' }, lines), hook)
  vim.uv.fs_chmod(hook, tonumber('755', 8))
end

--- @param s gitview.Session
--- @return string
local function title(s)
  local win = vim.fn.win_findbuf(s.message.buf)[1]
  return vim.api.nvim_eval_statusline(vim.wo[win].winbar, { winid = win, use_winbar = true }).str
end

--- @param s gitview.Session
--- @param lines string[]
local function write(s, lines)
  vim.api.nvim_buf_set_lines(s.message.buf, 0, -1, false, lines)
end

--- @param repo gitview.TestRepo
--- @return string
local function head_message(repo)
  return repo.git('log', '-1', '--format=%B')
end

test('message: `cc` opens the message window above the diff, and goes back to it', function()
  with_session(staged, function(s)
    vim.api.nvim_set_current_win(s.files_win)
    vim.cmd.normal('cc')
    local buf = s.message.buf
    local win = vim.api.nvim_get_current_win()
    eq(buf, vim.api.nvim_win_get_buf(win))
    eq('gitview://Gitview:message', vim.api.nvim_buf_get_name(buf))
    eq('gitcommit', vim.bo[buf].filetype)
    eq(false, vim.bo[buf].modified)
    eq('Commit', title(s))
    -- Above the diff, in the same column.
    local above, diff = vim.fn.win_screenpos(win), vim.fn.win_screenpos(s.diff_win)
    eq(above[2], diff[2])
    assert(above[1] < diff[1])

    vim.api.nvim_set_current_win(s.diff_win)
    vim.cmd.normal('ca')
    eq(win, vim.api.nvim_get_current_win())
    eq('Commit', title(s))
  end)
end)

test('message: `gC` commits, closes the window and goes back to where it was opened from', function()
  with_session(staged, function(s, repo)
    vim.api.nvim_set_current_win(s.diff_win)
    actions.start_commit()
    local buf = s.message.buf
    write(s, { 'second', '', '# dropped' })
    local said = notified(function()
      vim.cmd.normal('gC')
      settle(s)
    end)
    eq('second\n\n', head_message(repo))
    assert(said[1]:match('^committed %x+ second$'), said[1])
    eq(nil, s.message)
    eq(false, vim.api.nvim_buf_is_valid(buf))
    eq(s.diff_win, vim.api.nvim_get_current_win())
    eq('second', s.commits[1].subject)
  end)
end)

test('message: an amend starts from HEAD and takes what is staged', function()
  with_session(staged, function(s, repo)
    actions.start_amend()
    eq({ 'first' }, vim.api.nvim_buf_get_lines(s.message.buf, 0, -1, false))
    eq(false, vim.bo[s.message.buf].modified)
    eq('Amend ' .. vim.trim(repo.git('rev-parse', '--short', 'HEAD')), title(s))
    notified(function()
      actions.commit()
      settle(s)
    end)
    eq('first\n\n', head_message(repo))
    eq('1\n', repo.git('rev-list', '--count', 'HEAD'))
    eq('a\nb\n', repo.git('show', 'HEAD:a.txt'))
  end)
end)

test('message: an amend of the message alone redraws the commits', function()
  with_session(staged, function(s)
    actions.start_amend()
    write(s, { 'renamed' })
    notified(function()
      actions.commit()
      settle(s)
    end)
    eq('renamed', s.commits[1].subject)
  end)
end)

test('message: an amend is refused once HEAD has moved', function()
  with_session(staged, function(s, repo)
    actions.start_amend()
    write(s, { 'rewritten' })
    repo.git('commit', '-qm', 'elsewhere')
    local said = notified(function()
      actions.commit()
      settle(s)
    end)
    assert(said[1]:match('HEAD has moved'), said[1])
    eq('elsewhere\n\n', head_message(repo))
    eq(true, vim.bo[s.message.buf].modifiable)
    eq({ 'rewritten' }, vim.api.nvim_buf_get_lines(s.message.buf, 0, -1, false))
  end)
end)

test('message: amending is refused with no HEAD', function()
  with_session(function(repo)
    repo.write('a.txt', { 'a' })
  end, function(s)
    local said = notified(function()
      actions.start_amend()
    end)
    eq({ 'there is no commit yet' }, said)
    eq(nil, s.message)
    -- Nothing is staged, which is left to git.
    actions.start_commit()
    assert(s.message)
  end)
end)

test('message: writing commits nothing and closes nothing', function()
  with_session(staged, function(s, repo)
    actions.start_commit()
    local win = vim.api.nvim_get_current_win()
    write(s, { 'draft' })
    notified(function()
      vim.cmd.write()
      pcall(vim.cmd, 'wq')
      vim.api.nvim_set_current_win(s.diff_win)
      vim.cmd.wall()
    end)
    eq('first\n\n', head_message(repo))
    assert(vim.api.nvim_win_is_valid(win))
    eq(true, vim.bo[s.message.buf].modified)
  end)
end)

test('message: a modified message stops `:q`, and `:q!` drops it', function()
  with_session(staged, function(s)
    actions.start_commit()
    local win = vim.api.nvim_get_current_win()
    -- Not modified yet: closes.
    vim.cmd.quit()
    eq(nil, s.message)

    actions.start_commit()
    win = vim.api.nvim_get_current_win()
    write(s, { 'draft' })
    local ok, err = pcall(vim.cmd.quit)
    assert(not ok and tostring(err):match('E37'), tostring(err))
    assert(vim.api.nvim_win_is_valid(win))
    vim.cmd('quit!')
    eq(false, vim.api.nvim_win_is_valid(win))
    eq(nil, s.message)
  end)
end)

test('message: `q` asks once about the message and the review', function()
  with_session(staged, function(s)
    actions.start_commit()
    write(s, { 'draft' })
    local asked = confirming(2, function()
      session.close_asked(s)
    end)
    eq({ 'Discard the commit message?' }, asked)
    assert(vim.api.nvim_tabpage_is_valid(s.tab))

    local said
    asked = confirming(1, function()
      said = notified(function()
        session.close_asked(s)
      end)
    end)
    eq({ 'Discard the commit message?' }, asked)
    eq({}, said)
    eq(false, vim.api.nvim_tabpage_is_valid(s.tab))
  end)
end)

test('message: closing a pane leaves the message in :messages', function()
  with_session(staged, function(s)
    actions.start_commit()
    write(s, { 'draft' })
    local said = notified(function()
      vim.api.nvim_win_close(s.commits_win, true)
      vim.wait(1000, function()
        return not vim.api.nvim_tabpage_is_valid(s.tab)
      end)
    end)
    eq(false, vim.api.nvim_tabpage_is_valid(s.tab))
    assert(said[1]:match('the message was:\ndraft$'), said[1])
  end)
end)

test('message: a failing hook keeps the message to edit again', function()
  with_session(staged, function(s, repo)
    failing_hook(repo, { 'echo hook said no >&2', 'exit 1' })
    actions.start_commit()
    local win = vim.api.nvim_get_current_win()
    write(s, { 'second' })
    local said = notified(function()
      actions.commit()
      settle(s)
    end)
    assert(said[1]:match('git commit failed\nhook said no'), said[1])
    assert(vim.api.nvim_win_is_valid(win))
    eq(true, vim.bo[s.message.buf].modifiable)
    eq('Commit', title(s))
    eq('first\n\n', head_message(repo))
  end)
end)

test('message: nothing is read or written while committing, and it can be aborted', function()
  with_session(staged, function(s, repo)
    holding_hook(repo)
    actions.start_commit()
    write(s, { 'second' })
    actions.commit()
    assert(s.committing)
    eq(false, vim.bo[s.message.buf].modifiable)
    eq('Committing…', title(s))

    local said = notified(function()
      session.refresh(s)
      vim.api.nvim_set_current_win(s.files_win)
      session.select(s, 1)
      vim.cmd.normal('u')
      vim.api.nvim_set_current_win(s.commits_win)
      vim.cmd.normal('A')
    end)
    eq(nil, s.reading)
    eq('a commit is running; the repository is read again once it ends', said[1])
    eq('a commit is running; try again once it ends', said[2])
    eq('a commit is running; try again once it ends', said[3])
    eq('M  a.txt\n', repo.git('status', '--short'))

    -- No is the default.
    eq({ 'Abort the commit?' }, confirming(2, actions.commit))
    assert(s.committing)
    said = notified(function()
      confirming(1, actions.commit)
      settle(s)
    end)
    eq({ 'the commit was aborted' }, said)
    eq(true, vim.bo[s.message.buf].modifiable)
    eq({ 'second' }, vim.api.nvim_buf_get_lines(s.message.buf, 0, -1, false))
    eq('first\n\n', head_message(repo))
  end)
end)

test('message: committing is refused during a status read', function()
  with_session(staged, function(s, repo)
    actions.start_commit()
    write(s, { 'second' })
    session.refresh(s)
    assert(s.reading)
    local said = notified(function()
      actions.commit()
    end)
    eq({ 'the status is being read; try again in a moment' }, said)
    eq(nil, s.committing)
    eq(true, vim.bo[s.message.buf].modifiable)
    settle(s)
    eq('first\n\n', head_message(repo))
  end)
end)

test('message: answering the abort once the commit has ended does nothing', function()
  with_session(staged, function(s, repo)
    local release = holding_hook(repo)
    actions.start_commit()
    write(s, { 'second' })
    actions.commit()
    local said = notified(function()
      local confirm = vim.fn.confirm
      vim.fn.confirm = function()
        release()
        settle(s)
        return 1
      end
      local ok, err = pcall(actions.commit)
      vim.fn.confirm = confirm
      assert(ok, err)
    end)
    eq(1, #said)
    assert(said[1]:match('^committed'), said[1])
    eq('second\n\n', head_message(repo))
  end)
end)

test('message: `cc` goes to the message window moved to another tab page', function()
  with_session(staged, function(s)
    actions.start_commit()
    vim.cmd.wincmd('T')
    local win = vim.api.nvim_get_current_win()
    vim.api.nvim_set_current_tabpage(s.tab)
    vim.api.nvim_set_current_win(s.files_win)
    vim.cmd.normal('cc')
    eq(win, vim.api.nvim_get_current_win())
    vim.cmd('quit!')
  end)
end)

test('message: a running commit goes on once its window is closed', function()
  with_session(staged, function(s, repo)
    local release = holding_hook(repo)
    actions.start_commit()
    write(s, { 'second' })
    actions.commit()
    vim.cmd('quit!')
    assert(s.committing)
    notified(function()
      release()
      settle(s)
    end)
    eq('second\n\n', head_message(repo))
    eq(nil, s.message)
  end)
end)

test('message: a failure once the window is closed leaves the message in :messages', function()
  with_session(staged, function(s, repo)
    local release = holding_hook(repo, 1)
    actions.start_commit()
    write(s, { 'second' })
    actions.commit()
    vim.cmd('quit!')
    local said = notified(function()
      release()
      settle(s)
    end)
    assert(said[#said]:match('the message was:\nsecond$'), said[#said])
    eq(nil, s.message)
    eq('first\n\n', head_message(repo))
  end)
end)

test('message: `cf` commits what is staged as a fixup of HEAD from any pane', function()
  for _, pane in ipairs({ 'files_win', 'commits_win', 'diff_win' }) do
    with_session(staged, function(s, repo)
      repo.write('a.txt', { 'a', 'b', 'unstaged' })
      vim.api.nvim_set_current_win(s[pane])
      local said = notified(function()
        vim.cmd.normal('cf')
        eq(nil, s.message)
        settle(s)
      end)
      eq(1, #said)
      assert(said[1]:match('^committed %x+ fixup! first$'), said[1])
      eq('fixup! first\n\n', head_message(repo))
      eq('a\nb\n', repo.git('show', 'HEAD:a.txt'))
      eq('fixup! first', s.commits[1].subject)
      eq(s[pane], vim.api.nvim_get_current_win())
    end)
  end
end)

test('message: a fixup is refused while a message is being written', function()
  with_session(staged, function(s, repo)
    actions.start_commit()
    write(s, { 'draft' })
    local said = notified(actions.commit_fixup)
    eq({ 'a commit message is being written; commit it or close its window first' }, said)
    eq(nil, s.committing)
    eq({ 'draft' }, vim.api.nvim_buf_get_lines(s.message.buf, 0, -1, false))
    eq('first\n\n', head_message(repo))
    vim.cmd('quit!')
  end)
end)

test('message: a fixup is refused with no HEAD and during a status read', function()
  with_session(function(repo)
    repo.write('a.txt', { 'a' })
    repo.git('add', '-A')
  end, function(s)
    eq({ 'there is no commit yet' }, notified(actions.commit_fixup))
    session.refresh(s)
    assert(s.reading)
    eq({ 'the status is being read; try again in a moment' }, notified(actions.commit_fixup))
    eq(nil, s.committing)
  end)
end)

test('message: a failing fixup shows what git said', function()
  with_session(staged, function(s, repo)
    failing_hook(repo, { 'echo hook said no >&2', 'exit 1' })
    local said = notified(function()
      actions.commit_fixup()
      settle(s)
    end)
    eq({ 'git commit --fixup=HEAD failed\nhook said no' }, said)

    repo.git('reset', '-q', '--hard')
    failing_hook(repo, { 'exit 0' })
    said = notified(function()
      actions.commit_fixup()
      settle(s)
    end)
    eq(1, #said)
    assert(said[1]:match('nothing to commit'), said[1])
    eq('first\n\n', head_message(repo))
  end)
end)

test('message: a fixup under way refuses another, and `commit` aborts it', function()
  with_session(staged, function(s, repo)
    holding_hook(repo)
    actions.commit_fixup()
    assert(s.committing)
    eq({ 'a commit is running; try again once it ends' }, notified(actions.commit_fixup))
    local said = notified(function()
      eq({ 'Abort the commit?' }, confirming(1, actions.commit))
      settle(s)
    end)
    eq({ 'the commit was aborted' }, said)
    eq('first\n\n', head_message(repo))
  end)
end)
