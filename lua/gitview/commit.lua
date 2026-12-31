--- Committing from Gitview, with the result the CLI's `git commit` would give.
local git = require('gitview.git')

local M = {}

--- @param cwd string
--- @param name string
--- @return string? path of a file in the git directory, when it exists
local function git_file(cwd, name)
  local dir = git.dir(cwd)
  local path = dir and vim.fs.joinpath(dir, name)
  return path and vim.uv.fs_stat(path) and path or nil
end

--- Why HEAD cannot be amended or fixed up now, if it cannot.
--- @param cwd string
--- @return string?
function M.head_refusal(cwd)
  if not git.has_head(cwd) then
    return 'there is no commit yet'
  end
  if git_file(cwd, 'MERGE_HEAD') then
    return 'a merge is in progress; finish it first'
  end
  return nil
end

--- @param text string
--- @return string[]
local function lines_of(text)
  local lines = vim.split(text, '\n', { plain = true })
  while #lines > 0 and lines[#lines] == '' do
    lines[#lines] = nil
  end
  return lines
end

--- The message to start writing from: what git left for the next commit, or
--- HEAD's own for an amend.
--- @param amend boolean
--- @param cwd string
--- @return string[]
function M.initial_message(amend, cwd)
  if amend then
    local res = git.run_log({ '-1', '--format=%B', 'HEAD' }, cwd)
    return res.ok and lines_of(res.stdout) or {}
  end
  local path = git_file(cwd, 'MERGE_MSG') or git_file(cwd, 'SQUASH_MSG')
  if not path then
    return {}
  end
  local file = io.open(path, 'r')
  if not file then
    return {}
  end
  local text = file:read('*a')
  file:close()
  return lines_of(text)
end

--- The arguments cleaning a message up as the CLI does a message written in an
--- editor.
--- @param cwd string
--- @return string[]
function M.cleanup_args(cwd)
  local res = git.run({ 'git', 'config', '--get', 'commit.cleanup' }, cwd)
  local mode = res.ok and vim.trim(res.stdout) or ''
  -- Strip comment lines by default, as the CLI does after an editor: with `-F`
  -- git would default to `whitespace`, which keeps them.
  if mode == '' or mode == 'default' then
    return { '--cleanup=strip' }
  end
  return {}
end

--- Start committing `message` in the background.
--- @param message string
--- @param amend boolean
--- @param cwd string
--- @param done fun(res: gitview.GitResult)
--- @return vim.SystemObj
function M.start(message, amend, cwd, done)
  local cmd = { 'git', 'commit' }
  if amend then
    cmd[#cmd + 1] = '--amend'
  end
  vim.list_extend(cmd, M.cleanup_args(cwd))
  vim.list_extend(cmd, { '-F', '-' })
  return git.start(cmd, cwd, { stdin = message }, done)
end

--- Start committing what is staged as a fixup of HEAD in the background.
--- @param cwd string
--- @param done fun(res: gitview.GitResult)
--- @return vim.SystemObj
function M.start_fixup(cwd, done)
  return git.start({ 'git', 'commit', '--fixup=HEAD' }, cwd, nil, done)
end

--- HEAD as the user would name it after committing: `a1b2c3d subject`.
--- @param cwd string
--- @return string?
function M.describe_head(cwd)
  local res = git.run_log({ '-1', '--format=%h %s', 'HEAD' }, cwd)
  return res.ok and vim.trim(res.stdout) or nil
end

return M
