--- Helpers for specs that need a real repository.
---
--- Parsers are tested against captured output, which is cheap and exact. What
--- cannot be tested that way is whether the right things were asked of git in
--- the first place, and later, whether a command changed the index the way it
--- was meant to. Those need a repository to look at.
---
--- Loaded with `dofile('tests/helpers.lua')`, since `tests/` is not on the
--- runtimepath and the runner only globs `*_spec.lua`.
local M = {}

--- @class gitview.TestRepo
--- @field root string absolute path
--- @field git fun(...: string): string run a git command, erroring on failure
--- @field write fun(path: string, lines: string[]) create or overwrite a file
--- @field write_raw fun(path: string, text: string)
--- @field read fun(path: string): string
--- @field commit fun(msg: string) stage everything and commit it

--- Run `fn` against a fresh repository, then remove it.
---
--- The repository starts initialised and configured but empty, so a spec
--- decides for itself what HEAD should be — including having no HEAD at all.
---
--- It lives in a temporary directory of its own, outside the repository under
--- development and apart from any other run of the suite. A run sharing it
--- could delete it while this one is running git there, and git would then
--- find the repository under development above it and act on that instead.
--- For the same reason git is kept from looking above it at all, which covers
--- the git the plugin runs too.
---
--- @param fn fun(repo: gitview.TestRepo)
function M.with_repo(fn)
  local parent = vim.fn.tempname()
  vim.fn.mkdir(parent, 'p')
  -- Resolved, as git reports paths: the temporary directory can be reached
  -- through a symlink, as `/var` is on macOS.
  parent = assert(vim.uv.fs_realpath(parent))
  -- Always `test-repo`, which a spec showing the repository's name expects.
  local root = parent .. '/test-repo'
  vim.fn.mkdir(root)
  local ceiling = vim.env.GIT_CEILING_DIRECTORIES
  vim.env.GIT_CEILING_DIRECTORIES = parent

  local repo = { root = root }

  function repo.git(...)
    local out = vim.system({ 'git', ... }, { cwd = root, text = true }):wait()
    if out.code ~= 0 then
      error(('git %s: %s'):format(table.concat({ ... }, ' '), out.stderr or ''), 2)
    end
    return out.stdout
  end

  function repo.write(path, lines)
    local full = root .. '/' .. path
    vim.fn.mkdir(vim.fs.dirname(full), 'p')
    vim.fn.writefile(lines, full)
  end

  function repo.write_raw(path, text)
    local f = assert(io.open(root .. '/' .. path, 'wb'))
    f:write(text)
    f:close()
  end

  function repo.read(path)
    local f = assert(io.open(root .. '/' .. path, 'rb'))
    local text = f:read('*a')
    f:close()
    return text
  end

  function repo.commit(msg)
    repo.git('add', '-A')
    repo.git('commit', '-qm', msg)
  end

  -- Set locally, so the suite neither reads nor writes the user's own
  -- configuration. Signing is turned off explicitly: a global `commit.gpgsign`
  -- would otherwise make every commit here prompt or fail.
  local ok, err = pcall(function()
    repo.git('init', '-q')
    repo.git('config', 'user.email', 'test@example.com')
    repo.git('config', 'user.name', 'test')
    repo.git('config', 'commit.gpgsign', 'false')
    fn(repo)
  end)
  vim.env.GIT_CEILING_DIRECTORIES = ceiling
  vim.fn.delete(parent, 'rf')
  if not ok then
    error(err, 0)
  end
end

--- Run `fn` with a directory that is not, and is not inside, a repository.
---
--- It has to live outside the project: every path under it is inside the
--- repository being developed, where git commands succeed and describe that
--- repository instead of failing.
---
--- @param fn fun(dir: string)
function M.with_non_repo(fn)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, 'p')
  local ok, err = pcall(fn, dir)
  vim.fn.delete(dir, 'rf')
  if not ok then
    error(err, 0)
  end
end

--- Redraw, and wait for what is on screen to get its syntax colors.
function M.redraw_colored()
  vim.cmd.redraw()
  local done = false
  vim.defer_fn(function()
    done = true
  end, 5)
  assert(vim.wait(1000, function()
    return done
  end))
end

--- Color every row of a diff buffer, by showing it whole and without folds.
--- @param buf integer
function M.color_all(buf)
  local lines = vim.o.lines
  local height = vim.api.nvim_buf_line_count(buf)
  vim.o.lines = math.max(lines, height + 5)
  local win = vim.api.nvim_open_win(buf, false, {
    relative = 'editor',
    width = 60,
    height = height,
    row = 0,
    col = 0,
  })
  vim.wo[win].foldenable = false
  M.redraw_colored()
  vim.api.nvim_win_close(win, true)
  vim.o.lines = lines
end

return M
