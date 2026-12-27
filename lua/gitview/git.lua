local perf = require('gitview.perf')

local M = {}

--- @class gitview.Change
--- @field status 'A'|'M'|'D'|'R'|'C'|'T'|'U' `U` is an unmerged path
--- @field path string repo-relative path in the working tree
--- @field old_path string repo-relative path in the revision (differs on rename)
--- @field binary boolean

--- Split blob contents into lines. An empty blob is an empty file, so it has no
--- lines at all; `vim.split` would otherwise report a single empty one and the
--- diff would show a phantom line.
--- @param text string
--- @return string[]
function M.blob_lines(text)
  if text == '' then
    return {}
  end
  return vim.split((text:gsub('\n$', '')), '\n', { plain = true })
end

--- @class gitview.GitResult
--- @field ok boolean
--- @field code integer the exit status, for a command whose failure is not all
---        a non-zero one says
--- @field stdout string
--- @field stderr string what to show the user when `ok` is false

--- The coroutines started by `M.async`, each with the function that resumes it.
--- Weak, so that a coroutine abandoned mid-way does not stay alive through here.
--- @type table<thread, fun(out: vim.SystemCompleted)>
local async_threads = setmetatable({}, { __mode = 'k' })

--- Every subprocess goes through here, so that stderr is never thrown away and
--- so that one place decides whether a call blocks.
---
--- Inside `M.async` it does not: the coroutine yields until the process exits
--- and Neovim goes on running meanwhile. Anywhere else it waits, which is what
--- every caller that needs the answer before it can go on wants.
---
--- @param cmd string[]
--- @param cwd string
--- @param opts? table extra `vim.system` options; `text = false` reads stdout raw
--- @return gitview.GitResult
function M.run(cmd, cwd, opts)
  local sys = vim.tbl_extend('force', { text = true, cwd = cwd }, opts or {})
  local resume = async_threads[coroutine.running()]
  -- The subcommand and its first argument say which of the calls a view makes
  -- this was; the rest is revisions and paths.
  local span = perf.start('git', { cmd = table.concat(cmd, ' ', 2, math.min(#cmd, 3)) })
  local out --- @type vim.SystemCompleted
  if resume then
    vim.system(cmd, sys, function(done)
      vim.schedule(function()
        resume(done)
      end)
    end)
    out = coroutine.yield()
  else
    out = vim.system(cmd, sys):wait()
  end
  span:finish()
  return {
    ok = out.code == 0,
    code = out.code,
    stdout = out.stdout or '',
    stderr = vim.trim(out.stderr or ''),
  }
end

--- `M.run` for a git command that takes files as pathspecs. They are matched
--- literally, or `a[1].txt` would name `a1.txt` too.
---
--- Not every command gets this: git passes the setting on to its children, and
--- a hook that an autosquash runs may use patterns of its own.
--- @param args string[] argv after `git`
--- @param cwd string
--- @param opts? table as for `M.run`
--- @return gitview.GitResult
function M.run_on_paths(args, cwd, opts)
  return M.run(vim.list_extend({ 'git', '--literal-pathspecs' }, args), cwd, opts)
end

--- `M.run` for `git log`, whose output is the given format alone, whatever
--- `log.showSignature` says.
--- @param args string[] argv after `git log`
--- @param cwd string
--- @return gitview.GitResult
function M.run_log(args, cwd)
  return M.run(vim.list_extend({ 'git', 'log', '--no-show-signature' }, args), cwd)
end

--- Start a command that can be stopped with `M.terminate`, and hand its result
--- to `done` once it exits.
---
--- It runs in a session of its own (setsid), with no controlling terminal, so
--- that what it runs cannot read from Neovim's terminal, and its whole process
--- group can be signalled.
--- @param cmd string[]
--- @param cwd string
--- @param opts? table extra `vim.system` options
--- @param done fun(res: gitview.GitResult)
--- @return vim.SystemObj
function M.start(cmd, cwd, opts, done)
  local sys = vim.tbl_extend('force', { text = true, cwd = cwd, detach = true }, opts or {})
  return vim.system(cmd, sys, function(out)
    vim.schedule(function()
      done({
        ok = out.code == 0 and out.signal == 0,
        code = out.code,
        stdout = out.stdout or '',
        stderr = vim.trim(out.stderr or ''),
      })
    end)
  end)
end

--- Ask a command started by `M.start` to stop, with its children. `SIGKILL` is
--- never sent: git could not remove its lock files.
--- @param proc vim.SystemObj
function M.terminate(proc)
  pcall(vim.uv.kill, -proc.pid, 'sigterm')
end

--- Run `fn` without blocking on the git commands it runs, and hand what it
--- returns, or the error it raised, to `done`.
---
--- `fn` is ordinary synchronous code: every `M.run` inside it yields rather than
--- waits. So `done` may be called before this returns, when `fn` runs no command.
--- Between commands the rest of Neovim runs, so by the time `done` is called the
--- editor may be in any state; checking that the result is still wanted is the
--- caller's business.
---
--- @param fn fun(): ...
--- @param done fun(err: string?, ...) `err`, with a traceback, when `fn` raised an
---        error, and otherwise what it returned
function M.async(fn, done)
  local co = coroutine.create(fn)
  local function finish(ok, ...)
    if not ok then
      done(debug.traceback(co, tostring((...))))
    elseif coroutine.status(co) == 'dead' then
      done(nil, ...)
    end
  end
  async_threads[co] = function(out)
    finish(coroutine.resume(co, out))
  end
  finish(coroutine.resume(co))
end

--- @param cwd string
--- @return string? root absolute path of the repository root
function M.root(cwd)
  local res = M.run({ 'git', 'rev-parse', '--show-toplevel' }, cwd)
  return res.ok and vim.trim(res.stdout) or nil
end

--- The repository Gitview acts on: that of the current directory, whatever
--- the current buffer is.
--- @return string? root absolute path of the repository root
function M.current_root()
  return M.root(vim.fn.getcwd())
end

--- @param cwd string
--- @return string? dir absolute path of the directory git keeps the repository in
function M.dir(cwd)
  -- Neither the location nor the shape of the git directory follows from the
  -- root: `.git` is a file pointing elsewhere in a worktree and in a submodule,
  -- and `--git-dir` on its own answers relatively whenever it can.
  local res = M.run({ 'git', 'rev-parse', '--absolute-git-dir' }, cwd)
  return res.ok and vim.trim(res.stdout) or nil
end

--- @param cwd string
--- @return string? dir absolute path of the directory every worktree of the
---         repository shares, which holds the refs and the config
function M.common_dir(cwd)
  -- The same as `M.dir` but in a linked worktree, whose own directory holds
  -- only its HEAD and its index.
  local res = M.run({ 'git', 'rev-parse', '--path-format=absolute', '--git-common-dir' }, cwd)
  return res.ok and vim.trim(res.stdout) or nil
end

--- Whether the repository has a commit yet.
---
--- Before the first commit there is no HEAD to restore from, so the commands
--- that take a file out of the index have to be chosen differently. The
--- condition belongs to the repository rather than to any one file.
---
--- @param cwd string
--- @return boolean
function M.has_head(cwd)
  return M.run({ 'git', 'rev-parse', '--verify', '--quiet', 'HEAD' }, cwd).ok
end

--- The commit HEAD is on, by sha: in full, and abbreviated as `log` writes it.
---
--- For something that has to go on naming the commit HEAD is on now, after
--- HEAD itself has moved.
--- @param cwd string
--- @return {full_sha:string, sha:string}?
function M.head(cwd)
  -- Both forms in one call, which rules out `--verify`: it takes one revision
  -- only.
  local res = M.run({ 'git', 'rev-parse', 'HEAD', '--short', 'HEAD' }, cwd)
  local full, short = (res.ok and res.stdout or ''):match('^(%x+)\n(%x+)')
  return full and { full_sha = full, sha = short } or nil
end

--- Parse the stream `git cat-file --batch` writes.
---
--- Each object is a header line `<sha> <type> <size>` followed by exactly
--- `size` bytes and a newline; a spec that resolves to nothing yields
--- `<spec> missing` instead. Objects come back in the order they were asked
--- for, so results are matched by position rather than by parsing the spec back
--- out of the header.
---
--- @param out string raw stdout, which must not have been newline-converted
--- @return (string[]|false)[] contents
--- @return (string|false)[] shas
function M.parse_batch(out)
  local results, shas = {}, {}
  local pos = 1
  while pos <= #out do
    local nl = out:find('\n', pos, true)
    if not nl then
      break
    end
    local header = out:sub(pos, nl - 1)
    local sha, size = header:match('^(%x+) %w+ (%d+)$')
    shas[#shas + 1] = sha or false
    if size then
      local body = out:sub(nl + 1, nl + tonumber(size))
      results[#results + 1] = M.blob_lines(body)
      pos = nl + 1 + tonumber(size) + 1 -- content, then its trailing newline
    else
      -- `<spec> missing`, or anything else we cannot make sense of
      results[#results + 1] = false
      pos = nl + 1
    end
  end
  return results, shas
end

--- The spec of the index's version of a file.
--- @param path string repo-relative
--- @return string
function M.index_spec(path)
  -- Name the stage, or a path such as `0:foo` would be read as naming one.
  return ':0:' .. path
end

--- Ask one `git cat-file` about many objects. Spawning a process per file
--- dominates the cost of a large diff.
--- @param mode '--batch'|'--batch-check'
--- @param specs string[]
--- @param cwd string
--- @param env table<string, string>?
--- @return string? stdout nil when the command failed
--- @return integer[] slots the index in `specs` each answer is for
local function cat_file(mode, specs, cwd, env)
  local asked, slots = {}, {}
  for i, spec in ipairs(specs) do
    -- Leave out a path with a newline, since it would be taken for two specs
    -- and shift every answer after it.
    if not spec:find('\n', 1, true) then
      asked[#asked + 1] = spec
      slots[#slots + 1] = i
    end
  end
  if #asked == 0 then
    return '', slots
  end
  -- `text = true` would rewrite CRLF and desynchronise the byte counts in the
  -- headers, so the stream is read raw.
  local res = M.run({ 'git', 'cat-file', mode }, cwd, {
    text = false,
    env = env,
    stdin = table.concat(asked, '\n') .. '\n',
  })
  return res.ok and res.stdout or nil, slots
end

--- Put the answers back at the places of what was asked.
--- @generic T
--- @param answers T[]
--- @param slots integer[]
--- @param count integer
--- @return (T|false)[]
local function in_slots(answers, slots, count)
  local out = {}
  for i = 1, count do
    out[i] = false
  end
  for k, i in ipairs(slots) do
    out[i] = answers[k] or false
  end
  return out
end

--- Read many blobs at once.
--- @param specs string[] revision specs, e.g. `HEAD:src/init.lua`
--- @param cwd string
--- @param env table<string, string>?
--- @return (string[]|false)[] contents per spec, `false` when it does not exist
---         or cannot be asked for
--- @return (string|false)[] shas
function M.batch_show(specs, cwd, env)
  local out, slots = cat_file('--batch', specs, cwd, env)
  local contents, shas = M.parse_batch(out or '')
  return in_slots(contents, slots, #specs), in_slots(shas, slots, #specs)
end

--- The hashes of many blobs, without their contents.
--- @param specs string[]
--- @param cwd string
--- @param env table<string, string>?
--- @return (string|false)[] shas per spec, as `batch_show` gives them
local function batch_shas(specs, cwd, env)
  local out, slots = cat_file('--batch-check', specs, cwd, env)
  local shas = {}
  for _, line in ipairs(vim.split(out or '', '\n', { plain = true, trimempty = true })) do
    shas[#shas + 1] = line:match('^(%x+) blob ') or false
  end
  return in_slots(shas, slots, #specs)
end

--- Parse `git diff --raw --numstat -z`, or `--raw -z` alone, which leaves
--- `binary` false throughout.
---
--- Fields are NUL-separated. The raw records come first, each the metadata
--- `:<mode> <mode> <sha> <sha> <status>` and then a path, or the old and new
--- paths of a rename or a copy, whose status carries a similarity score. The
--- numstat records follow, `added<TAB>deleted<TAB>path`, with `-` for both
--- counts of a binary file. A rename leaves that path empty, and its old and new
--- paths follow as fields.
---
--- @param out string
--- @return gitview.Change[]
function M.parse_changes(out)
  local fields = vim.split(out, '\0', { plain = true, trimempty = true })
  local changes = {}
  local i = 1
  while fields[i] and vim.startswith(fields[i], ':') do
    local letter = assert(fields[i]:match(' (%a)%d*$'))
    local renamed = letter == 'R' or letter == 'C'
    changes[#changes + 1] = {
      status = letter,
      old_path = fields[i + 1],
      path = fields[i + (renamed and 2 or 1)],
      binary = false,
    }
    i = i + (renamed and 3 or 2)
  end
  local binary = {}
  while fields[i] do
    local added, path = fields[i]:match('^([^\t]*)\t[^\t]*\t(.*)$')
    if path == '' then
      path = fields[i + 2]
      i = i + 2
    end
    if added == '-' then
      binary[path] = true
    end
    i = i + 1
  end
  for _, c in ipairs(changes) do
    c.binary = binary[c.path] or false
  end
  return changes
end

--- Split the NUL-separated path list `-z` produces.
---
--- The stream ends with a separator rather than delimiting between paths, so
--- the final field is empty and is dropped. A path may contain anything but
--- NUL, which is the whole reason for asking for this format.
---
--- @param out string
--- @return string[]
function M.parse_paths(out)
  return vim.split(out, '\0', { plain = true, trimempty = true })
end

--- List a change set, whatever command names it.
---
--- `git diff` and `git diff-tree` print the same records, so both are read by the
--- same parser and differ only in how the two sides are named.
---
--- @param prefix string[] the git command, up to but not including the format
--- @param args string[] what to compare, appended after the format flags
--- @param cwd string
--- @param opts? table passed on to `M.run`
--- @return gitview.Change[]? changes
--- @return string? err why the command failed
local function changes_of(prefix, args, cwd, opts)
  local function listing(formats, config)
    local cmd = vim.list_extend({ prefix[1] }, config or {})
    vim.list_extend(cmd, prefix, 2)
    vim.list_extend(cmd, formats)
    cmd[#cmd + 1] = '-z'
    return M.run(vim.list_extend(cmd, args), cwd, opts)
  end
  local res = listing({ '--raw', '--numstat', '--find-renames' })
  if not res.ok then
    -- Read no contents, since one file whose contents cannot be read would fail
    -- the whole list: neither to count lines, nor to find renames, nor to tell
    -- a file merely touched from one changed.
    res = listing({ '--raw', '--no-renames' }, { '-c', 'diff.autoRefreshIndex=false' })
  end
  if not res.ok then
    return nil, res.stderr
  end
  return M.parse_changes(res.stdout)
end

--- @param args string[] what to compare, as passed to `git diff`
--- @param cwd string
--- @return gitview.Change[]? changes
--- @return string? err why the command failed
local function diff_changes(args, cwd)
  return changes_of({ 'git', 'diff' }, args, cwd)
end

--- List everything that differs between HEAD and the index.
--- @param cwd string
--- @return gitview.Change[]? changes
--- @return string? err
function M.changed_staged(cwd)
  return diff_changes({ '--cached' }, cwd)
end

--- List everything that differs between the index and the working tree.
--- @param cwd string
--- @return gitview.Change[]? changes
--- @return string? err
function M.changed_unstaged(cwd)
  return diff_changes({}, cwd)
end

--- The file mode the index records for a path, from `git ls-files -s`, whose
--- records are `<mode> <sha> <stage><TAB><path>`.
---
--- `nil` means the index has no entry, which is the case for an untracked file
--- and for a staged deletion. There is then no mode to carry over and the
--- caller has to choose one.
---
--- @param path string repo-relative
--- @param cwd string
--- @return string? mode six octal digits
function M.index_mode(path, cwd)
  local res = M.run_on_paths({ 'ls-files', '-s', '--', path }, cwd)
  if not res.ok then
    return nil
  end
  return res.stdout:match('^(%d+) ')
end

--- Write `content` into the object database as it is and return its hash.
--- @param content string as git stores it, with nothing left to convert
--- @param cwd string
--- @return string? sha
--- @return string? err
function M.hash_object(content, cwd)
  local res = M.run({ 'git', 'hash-object', '-w', '--stdin' }, cwd, {
    stdin = content,
  })
  if not res.ok then
    return nil, res.stderr
  end
  return vim.trim(res.stdout)
end

--- Point the index entry for `path` at an object already in the database.
---
--- `--add` covers a path the index does not hold yet, which is how the first
--- lines of an untracked file get staged.
---
--- @param mode string
--- @param sha string
--- @param path string repo-relative
--- @param cwd string
--- @return string? err
function M.update_index(mode, sha, path, cwd)
  local spec = ('%s,%s,%s'):format(mode, sha, path)
  local res = M.run({ 'git', 'update-index', '--add', '--cacheinfo', spec }, cwd)
  if res.ok then
    return nil
  end
  return res.stderr
end

--- Drop the index entry for `path` without touching the working tree.
---
--- `--force-remove` is the only form that works for a path the working tree
--- still has; plain `--remove` keeps the entry while the file is there.
---
--- @param path string repo-relative
--- @param cwd string
--- @return string? err
function M.remove_index_entry(path, cwd)
  local res = M.run({ 'git', 'update-index', '--force-remove', '--', path }, cwd)
  if res.ok then
    return nil
  end
  return res.stderr
end

--- @class gitview.Commit
--- @field sha string abbreviated
--- @field full_sha string unabbreviated, as other commands than `log` print it
--- @field parents string[] abbreviated; empty for the root commit
--- @field subject string
--- @field author string
--- @field when string relative date, as `%ar` prints it

--- `-z` already spends NUL on separating the records, so the fields within one
--- are separated by a unit separator: a subject can hold anything but a
--- newline, and that includes every other plausible delimiter.
local LOG_FORMAT = '%h%x1f%H%x1f%p%x1f%s%x1f%an%x1f%ar'

--- Parse the stream `git log -z --format=LOG_FORMAT` writes.
---
--- `-z` terminates every record rather than delimiting between them, so the
--- last field is empty and is dropped, as in `parse_paths`. `%p` is a
--- space-separated parent list and is empty for the root commit.
---
--- @param out string
--- @return gitview.Commit[]
function M.parse_log(out)
  local commits = {}
  for _, rec in ipairs(vim.split(out, '\0', { plain = true, trimempty = true })) do
    local f = vim.split(rec, '\31', { plain = true })
    commits[#commits + 1] = {
      sha = f[1],
      full_sha = f[2] or '',
      parents = (f[3] and f[3] ~= '') and vim.split(f[3], ' ', { plain = true }) or {},
      subject = f[4] or '',
      author = f[5] or '',
      when = f[6] or '',
    }
  end
  return commits
end

--- The most recent commits, newest first.
---
--- A repository with no HEAD has no log, and `git log` fails outright there
--- rather than printing nothing, so the caller has to know whether there is a
--- HEAD before asking.
---
--- @param count integer? how many to ask for; nil for all of them
--- @param cwd string
--- @param span? {from:string?, to:string?} the log of `from..to` rather than of
---        HEAD: `to`, HEAD by default, without what `from` has
--- @return gitview.Commit[]? commits
--- @return string? err
function M.log(count, cwd, span)
  local args = { '-z', '--format=' .. LOG_FORMAT }
  if count then
    vim.list_extend(args, { '-n', tostring(count) })
  end
  args[#args + 1] = span and span.to or 'HEAD'
  if span and span.from then
    args[#args + 1] = '^' .. span.from
  end
  -- End the revisions, or a file named as one, such as `HEAD`, makes them
  -- ambiguous.
  args[#args + 1] = '--'
  local res = M.run_log(args, cwd)
  if not res.ok then
    return nil, res.stderr
  end
  return M.parse_log(res.stdout)
end

--- Fold the `fixup!` and `amend!` commits after `base` into the commits they
--- name, as `git rebase -i --autosquash` does with its todo list left as it is.
--- Nothing is asked of the user, and a dirty working tree is refused by git.
---
--- @param base string? the commit the rebase starts on; nil to rewrite from the
---        root commit
--- @param cwd string
--- @return gitview.GitResult
function M.autosquash(base, cwd)
  return M.run({
    'git',
    'rebase',
    -- Pass `-i` along: `--autosquash` works without it only from git 2.44.
    '-i',
    '--autosquash',
    -- Refuse a dirty working tree rather than stash it, whatever
    -- `rebase.autoStash` says: the user did not ask for their changes to move.
    '--no-autostash',
    base or '--root',
  }, cwd, {
    -- Take the todo list as autosquash ordered it. No other editor is called
    -- for a fixup or an `amend!`, but should one be, an editor with no terminal
    -- to draw on would hang the rebase rather than fail it.
    env = { GIT_SEQUENCE_EDITOR = ':', GIT_EDITOR = ':' },
  })
end

--- @class gitview.Upstream the branch the current one tracks
--- @field sha string full; the commit it points at
--- @field ref string full, as `refs/remotes/origin/main`
--- @field name string short, as `origin/main`

--- What the current branch tracks, if anything.
---
--- Nil when there is none: a branch that tracks nothing, a detached HEAD, an
--- upstream that has been deleted. Those are ordinary states rather than
--- failures, so the caller has nothing to report.
---
--- One `rev-parse` answers all three, since each option applies to the
--- arguments after it. `--abbrev-ref` comes last: once given, it is not undone
--- by `--symbolic-full-name`.
---
--- @param cwd string
--- @return gitview.Upstream?
function M.upstream(cwd)
  local res = M.run({
    'git',
    'rev-parse',
    '@{upstream}',
    '--symbolic-full-name',
    '@{upstream}',
    '--abbrev-ref',
    '@{upstream}',
  }, cwd)
  if not res.ok then
    return nil
  end
  local lines = vim.split(vim.trim(res.stdout), '\n', { plain = true })
  return { sha = lines[1], ref = lines[2], name = lines[3] }
end

--- The commits HEAD has and `upstream` does not, as a set of full shas.
---
--- Capped like the log, and listed in the same order, so whichever of the first
--- `count` commits of the log are unpushed are among the first `count` here.
---
--- @param count integer
--- @param upstream string the commit the upstream points at, resolved once with
---        `M.upstream` so that both answers are about the same one
--- @param cwd string
--- @return table<string, true>?
function M.unpushed(count, upstream, cwd)
  local res = M.run({ 'git', 'rev-list', '-n', tostring(count), 'HEAD', '--not', upstream }, cwd)
  if not res.ok then
    return nil
  end
  local set = {}
  for _, sha in ipairs(vim.split(res.stdout, '\n', { plain = true, trimempty = true })) do
    set[sha] = true
  end
  return set
end

--- @class gitview.BranchPoint where HEAD branched off the default branch
--- @field sha string full; the merge base of HEAD and the branch
--- @field ref string full, as `refs/heads/main`
--- @field name string short, as `main`

--- Where HEAD branched off the default branch, taken as the local branch named
--- after what `origin/HEAD` points at.
---
--- Nil when there is no such branch, or HEAD is already in it.
---
--- @param cwd string
--- @return gitview.BranchPoint?
function M.branch_point(cwd)
  local res = M.run({ 'git', 'rev-parse', 'HEAD', '--symbolic-full-name', 'refs/remotes/origin/HEAD' }, cwd)
  if not res.ok then
    return nil
  end
  local lines = vim.split(vim.trim(res.stdout), '\n', { plain = true })
  local name = lines[2] and lines[2]:match('^refs/remotes/origin/(.+)$')
  if not name then
    return nil
  end
  local ref = 'refs/heads/' .. name
  local base = M.run({ 'git', 'merge-base', 'HEAD', ref }, cwd)
  if not base.ok then
    return nil
  end
  local sha = vim.trim(base.stdout)
  if sha == lines[1] then
    return nil
  end
  return { sha = sha, ref = ref, name = name }
end

--- @class gitview.Range the two revisions a view compares
--- @field old string? nil when the new side has no parent, i.e. a root commit
--- @field new string? nil for the working tree. The two are never both nil: a
---        range ending at the working tree starts at a commit

--- The range of one commit against its first parent.
---
--- For a merge that is what `git show` does. `git diff-tree -m` would instead
--- concatenate one diff per parent, and `--no-commit-id` removes the headers
--- that would tell the blocks apart; `--first-parent` is a rev-list option that
--- `diff-tree` rejects. Naming the parent explicitly avoids the question.
---
--- @param commit gitview.Commit
--- @return gitview.Range
function M.commit_range(commit)
  return { old = commit.parents[1], new = commit.sha }
end

--- The command that compares the two sides of a range, before its options.
--- Both print the same records for the same options, so whatever is asked of a
--- range is asked the same way of a root commit.
---
--- @param range gitview.Range
--- @return string[]
local function range_command(range)
  if not range.old then
    return { 'git', 'diff-tree', '--no-commit-id', '-r', '--root' }
  end
  return { 'git', 'diff' }
end

--- What `range_command` compares, after its options. `git diff` given one
--- revision compares it with the working tree, which is how a range ends there.
--- @param range gitview.Range
--- @return string[]
local function range_args(range)
  if not range.old then
    local new = assert(range.new, 'a range starting nowhere must end at a commit')
    return { new }
  end
  return { range.old, range.new }
end

--- @type table<string, string>
local object_dirs = {}

--- @param cwd string
--- @return string? dir absolute path of the object database
--- @return string? err
local function object_dir(cwd)
  if not object_dirs[cwd] then
    local res = M.run({ 'git', 'rev-parse', '--path-format=absolute', '--git-path', 'objects' }, cwd)
    if not res.ok then
      return nil, res.stderr
    end
    object_dirs[cwd] = vim.trim(res.stdout)
  end
  return object_dirs[cwd]
end

--- @param lines string[]
--- @return boolean
local function has_crlf(lines)
  for _, line in ipairs(lines) do
    if line:byte(-1) == 13 then
      return true
    end
  end
  return false
end

--- @class gitview.Stored a file of the working tree as git would store it
--- @field lines string[]? empty when there is no file; nil when only the hash
---        was asked for
--- @field sha string? the blob's; nil when there is no file
--- @field err string? why the file could not be read, on one line

--- Tell the files that git can be asked to read from those it need not be.
--- @param paths string[]
--- @param root string
--- @return string[] wanted
--- @return table<string, gitview.Stored> settled the rest, by path
local function to_read(paths, root)
  local wanted, settled = {}, {}
  for _, path in ipairs(paths) do
    local stat, _, code = vim.uv.fs_lstat(vim.fs.joinpath(root, path))
    if code == 'ENOENT' or code == 'ENOTDIR' or (stat and stat.type == 'directory') then
      settled[path] = { lines = {} }
    elseif path:find('\n', 1, true) then
      settled[path] = { lines = {}, err = 'its name has a newline' }
    else
      wanted[#wanted + 1] = path
    end
  end
  return wanted, settled
end

--- Add files of the working tree to a throwaway index and object database, and
--- read back what git made of them.
--- @param paths string[]
--- @param indexed (string|false)[] per path, the hash the index has it under, for
---        git to choose the line endings by
--- @param root string
--- @param with_lines boolean
--- @return table<string, gitview.Stored> by path
local function add_apart(paths, indexed, root, with_lines)
  local found = {} --- @type table<string, gitview.Stored>
  if #paths == 0 then
    return found
  end
  local function fail(path, err)
    found[path] = { lines = {}, err = vim.trim(err):match('^[^\n]*') }
  end
  local objects, objects_err = object_dir(root)
  if not objects then
    for _, path in ipairs(paths) do
      fail(path, objects_err or '')
    end
    return found
  end

  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, 'p')
  local env = {
    GIT_INDEX_FILE = vim.fs.joinpath(dir, 'index'),
    GIT_OBJECT_DIRECTORY = dir,
    -- Quote the path, or a `:` in it would separate two.
    GIT_ALTERNATE_OBJECT_DIRECTORIES = '"' .. objects:gsub('[\\"]', '\\%0') .. '"',
  }
  local function update_index(args, stdin)
    local cmd = {
      'git',
      -- Turn the split index off, since it would put a file in the repository.
      '-c',
      'core.splitIndex=false',
      '-c',
      'core.safecrlf=false',
      -- Do not compress objects, since they are thrown away.
      '-c',
      'core.looseCompression=0',
      'update-index',
      '-z',
    }
    return M.run(vim.list_extend(cmd, args), root, { env = env, stdin = stdin })
  end

  -- Start from these entries alone rather than a copy of the index, since
  -- writing one can make git read files other than these.
  local entries = {}
  for i, path in ipairs(paths) do
    if indexed[i] then
      entries[#entries + 1] = '100644 ' .. indexed[i] .. '\t' .. path .. '\0'
    end
  end
  local seeded = #entries == 0 or update_index({ '--index-info' }, table.concat(entries))
  if seeded ~= true and not seeded.ok then
    vim.fn.delete(dir, 'rf')
    for _, path in ipairs(paths) do
      fail(path, seeded.stderr)
    end
    return found
  end

  -- Halve the paths until a file that cannot be added is on its own, since it
  -- leaves out the others given with it.
  local function add(first, last)
    local res = update_index(
      { '--add', '--replace', '--stdin' },
      table.concat(paths, '\0', first, last) .. '\0'
    )
    if res.ok then
      return
    end
    if first == last then
      fail(paths[first], res.stderr)
      return
    end
    local middle = math.floor((first + last) / 2)
    add(first, middle)
    add(middle + 1, last)
  end
  add(1, #paths)

  local added = vim.tbl_filter(function(path)
    return not found[path]
  end, paths)
  local specs = vim.tbl_map(M.index_spec, added)
  local contents, shas
  if with_lines then
    contents, shas = M.batch_show(specs, root, env)
  else
    shas = batch_shas(specs, root, env)
  end
  for i, path in ipairs(added) do
    if shas[i] and (not contents or contents[i]) then
      found[path] = { lines = contents and contents[i], sha = shas[i] }
    else
      fail(path, 'git could not read it back')
    end
  end
  vim.fn.delete(dir, 'rf')
  return found
end

--- @param lines string[]
--- @return boolean
local function has_crlf(lines)
  for _, line in ipairs(lines) do
    if line:byte(-1) == 13 then
      return true
    end
  end
  return false
end

--- Read blobs, and files of the working tree as `git add` would store them, with
--- line endings converted and clean filters applied. Neither the index nor the
--- object database is written.
--- @param specs string[] as for `batch_show`
--- @param paths string[] repo-relative
--- @param root string repository root
--- @return (string[]|false)[] contents per spec, as `batch_show` returns them
--- @return table<string, gitview.Stored> stored by path
function M.read(specs, paths, root)
  local wanted, settled = to_read(paths, root)
  -- Read the index's versions of the files along with `specs`, to spare a
  -- process.
  local all, at = vim.list_extend({}, specs), {}
  for i, spec in ipairs(specs) do
    at[spec] = i
  end
  for _, path in ipairs(wanted) do
    local spec = M.index_spec(path)
    if not at[spec] then
      all[#all + 1] = spec
      at[spec] = #all
    end
  end
  local blobs, shas = M.batch_show(all, root)
  -- Hand over only the versions with CRLF line endings. The others make no
  -- difference to git, and leaving them out spares a process when none has any.
  local indexed = {}
  for i, path in ipairs(wanted) do
    local k = at[M.index_spec(path)]
    indexed[i] = blobs[k] and has_crlf(blobs[k]) and shas[k]
  end
  return blobs, vim.tbl_extend('error', settled, add_apart(wanted, indexed, root, true))
end

--- The files of the working tree alone, as `read` reads them.
--- @param paths string[]
--- @param root string
--- @return table<string, gitview.Stored> by path
function M.stored(paths, root)
  return (select(2, M.read({}, paths, root)))
end

--- The hashes alone of files of the working tree, as `stored` gives them.
--- @param paths string[]
--- @param root string
--- @return table<string, gitview.Stored> by path, without lines
function M.stored_hashes(paths, root)
  local wanted, settled = to_read(paths, root)
  local indexed = batch_shas(vim.tbl_map(M.index_spec, wanted), root)
  return vim.tbl_extend('error', settled, add_apart(wanted, indexed, root, false))
end

--- What changed between a commit and the working tree, untracked files
--- included.
---
--- `git diff <rev>` only compares the paths the index names, so an untracked
--- file would be left out. It is put in a copy of the index as an intent to add
--- (`git add -N`), which names the path without taking its contents, and the diff
--- is run against that copy through `GIT_INDEX_FILE`. git then treats the file as
--- any other: an addition, a modification of a path the old side had, or one end
--- of a rename. The real index is never written, so nothing the user staged moves.
---
--- The copy is taken rather than started empty because the diff lists the paths
--- the index names; an empty one would report every tracked file as deleted.
---
--- @param old string
--- @param untracked string[]
--- @param cwd string
--- @return gitview.Change[]? changes
--- @return string? err
local function changed_since(old, untracked, cwd)
  if #untracked == 0 then
    return changes_of({ 'git', 'diff' }, { old }, cwd)
  end
  local dir = M.dir(cwd)
  if not dir then
    return nil, 'the git directory could not be found'
  end
  local index = vim.fn.tempname()
  local real = vim.fs.joinpath(dir, 'index')
  -- git replaces the index by renaming a finished one over it, so a copy is of
  -- one whole version or another, never of a write under way.
  local copied, copy_err = vim.uv.fs_copyfile(real, index)
  if not copied then
    return nil, 'could not copy the index: ' .. tostring(copy_err)
  end
  -- The copy keeps the index's own time. git takes an entry whose file is no
  -- older than the index as possibly changed, and reads it; a copy made just
  -- now would be newer than every file, and a file rewritten to the same size
  -- within the second the index was written would pass for unchanged.
  local stat = vim.uv.fs_stat(real)
  if stat then
    vim.uv.fs_utime(index, stat.atime.sec, stat.mtime.sec + stat.mtime.nsec / 1e9)
  end
  local opts = { env = { GIT_INDEX_FILE = index } }
  -- The paths go in on stdin, since a working tree can hold more of them than a
  -- command line does.
  local added = M.run_on_paths(
    { 'add', '--intent-to-add', '--pathspec-from-file=-', '--pathspec-file-nul' },
    cwd,
    vim.tbl_extend('force', opts, { stdin = table.concat(untracked, '\0') })
  )
  local changes, err
  if added.ok then
    changes, err = changes_of({ 'git', 'diff' }, { old }, cwd, opts)
  else
    err = added.stderr
  end
  os.remove(index)
  return changes, err
end

--- What changed between the two sides of a range.
---
--- A root commit has no old side to name, and is the one case that needs
--- `diff-tree --root`. Every other range, including one whose ends are merges,
--- is an ordinary comparison of two trees, or of a tree and the working tree.
---
--- A range ending at the working tree lists an unmerged path as `U`.
---
--- @param range gitview.Range
--- @param cwd string
--- @param untracked string[]? for a range ending at the working tree, the files
---        git is not tracking, when the caller has already listed them. Read
---        here otherwise, which walks the whole working tree
--- @return gitview.Change[]? changes
--- @return string? err
function M.changed_between(range, cwd, untracked)
  if range.new or not range.old then
    return changes_of(range_command(range), range_args(range), cwd)
  end
  if not untracked then
    local err
    untracked, err = M.untracked(cwd)
    if not untracked then
      return nil, err
    end
  end
  local changes, err = changed_since(range.old, untracked, cwd)
  if not changes then
    return nil, err
  end
  -- `git diff <commit>` lists an unmerged path as an ordinary change of the
  -- working tree, conflict markers and all, so which paths are unmerged is
  -- asked of the index. A failure only costs telling them apart.
  local unmerged = M.unmerged(cwd)
  if unmerged then
    for _, c in ipairs(changes) do
      if unmerged[c.path] then
        -- Drop a rename into it, which says nothing about the conflict. Its
        -- source goes unlisted until the conflict is resolved, too short a
        -- time to be worth listing the deletion on its own.
        c.status, c.old_path = 'U', c.path
      end
    end
  end
  return changes
end

--- Parse `git ls-files --unmerged -z`: a `mode sha stage<TAB>path` record per
--- merge stage, so one to three per path.
--- @param out string
--- @return table<string, true> paths
function M.parse_unmerged(out)
  local paths = {}
  for _, record in ipairs(vim.split(out, '\0', { plain = true, trimempty = true })) do
    local path = record:match('^[^\t]*\t(.*)$')
    if path then
      paths[path] = true
    end
  end
  return paths
end

--- The paths the index holds merge stages for: the conflicts left to resolve.
--- Read from the index alone, without a walk of the working tree.
--- @param cwd string
--- @return table<string, true>? paths
--- @return string? err
function M.unmerged(cwd)
  local res = M.run({ 'git', 'ls-files', '--unmerged', '-z' }, cwd)
  if not res.ok then
    return nil, res.stderr
  end
  return M.parse_unmerged(res.stdout)
end

--- @class gitview.CommitDetail what a commit says beyond its row in the log
--- @field author string name and email
--- @field date string the author date, as `git show` prints it
--- @field message string[] the subject, then the body as it was written
--- @field stat string[] `--stat` of the commit's range: a row per file, then a
---        summary
--- @field stat_width integer the columns the stat was laid out to fill

--- Read the whole message of a commit and the stat of its range.
---
--- The stat is git's own rather than one counted from the view: it covers the
--- binary files and the renames the view leaves out, and it describes the
--- commit rather than how the view happens to be drawn, so ignoring whitespace
--- does not change it.
---
--- Git shortens a path that does not fit the stat's width from its start, and
--- without a terminal to measure it takes the width to be 80 columns.
---
--- @param commit gitview.Commit
--- @param range gitview.Range what the commit is compared in, for its stat
--- @param cwd string
--- @param width integer columns the stat may take
--- @return gitview.CommitDetail? detail
--- @return gitview.GitError? err
function M.commit_detail(commit, range, cwd, width)
  local log = M.run_log({ '-1', '--format=%an <%ae>%x1f%ad%x1f%B', commit.sha }, cwd)
  if not log.ok then
    return nil, { what = 'git log ' .. commit.sha, stderr = log.stderr }
  end
  local f = vim.split(log.stdout, '\31', { plain = true })

  local cmd = range_command(range)
  -- `color.ui = always` colors output that is not going to a terminal as well.
  -- The graph would otherwise take up to 40 columns, which is a lot of `+` to
  -- read past above the diff that shows the same lines.
  vim.list_extend(cmd, { '--stat=' .. width, '--stat-graph-width=30', '--no-color', '--find-renames' })
  local stat = M.run(vim.list_extend(cmd, range_args(range)), cwd)
  if not stat.ok then
    return nil, { what = 'git diff --stat ' .. commit.sha, stderr = stat.stderr }
  end

  return {
    author = f[1] or '',
    date = f[2] or '',
    message = vim.split((f[3] or ''):gsub('%s+$', ''), '\n', { plain = true }),
    stat = vim.split(stat.stdout:gsub('\n$', ''), '\n', { plain = true, trimempty = true }),
    stat_width = width,
  }
end

--- Whether `a` is an ancestor of `b`.
---
--- This is what tells a range that spans one line of history from one whose ends
--- sit on branches that diverged. `git diff` compares the two trees either way,
--- but only in the first case does the result read as "what happened between
--- these two commits": across a fork it also undoes whatever the other side did.
--- `git diff a...b` would read better there, but it would mean two rules for what
--- a range means, and the winbar could no longer state it as a pair of revisions.
---
--- @param a string
--- @param b string
--- @param cwd string
--- @return boolean
function M.is_ancestor(a, b, cwd)
  return M.run({ 'git', 'merge-base', '--is-ancestor', a, b }, cwd).ok
end

--- The commit a revision names, by full sha: a branch, a tag, a sha, `HEAD~2`
--- and the like.
---
--- @param rev string
--- @param cwd string
--- @return string? sha nil when it names no commit
function M.resolve_commit(rev, cwd)
  -- `^{commit}` peels an annotated tag to the commit it points at, and turns
  -- down a tree or a blob, which `--verify` alone would let through.
  local res = M.run(
    { 'git', 'rev-parse', '--verify', '--quiet', '--end-of-options', rev .. '^{commit}' },
    cwd
  )
  return res.ok and vim.trim(res.stdout) or nil
end

--- The best common ancestor of two commits.
---
--- When there are several, as after a criss-cross merge, git gives one of them,
--- and that one is taken: any of them leaves out what both sides have.
---
--- @param a string
--- @param b string
--- @param cwd string
--- @return string? sha nil when the two share no history
function M.merge_base(a, b, cwd)
  local res = M.run({ 'git', 'merge-base', a, b }, cwd)
  return res.ok and vim.trim(res.stdout) or nil
end

--- The names of the branches, the remote ones too, and of the tags, as they
--- would be typed.
---
--- @param cwd string
--- @return string[]
function M.ref_names(cwd)
  local res = M.run({
    'git',
    'for-each-ref',
    '--format=%(refname:short)',
    'refs/heads',
    'refs/remotes',
    'refs/tags',
  }, cwd)
  return res.ok and vim.split(res.stdout, '\n', { trimempty = true }) or {}
end

--- What `M.can_remerge` found, once it has asked.
--- @type boolean?
M.remerge_supported = nil

--- Whether this git can redo a merge with `M.remerge`: 2.39 or later, where
--- `merge-tree --write-tree -z` says which kind of conflict each path had in a
--- form meant to be read.
---
--- Asked once, and remembered for the life of the editor.
--- @param cwd string
--- @return boolean
function M.can_remerge(cwd)
  if M.remerge_supported == nil then
    local out = M.run({ 'git', 'version' }, cwd).stdout
    local major, minor = out:match('(%d+)%.(%d+)')
    major, minor = tonumber(major), tonumber(minor)
    M.remerge_supported = major ~= nil and (major > 2 or (major == 2 and minor >= 39))
  end
  return M.remerge_supported
end

--- @class gitview.Remerge a merge redone by git, as `M.remerge` gives it
--- @field tree string what the merge comes to before anyone touches it, with
---        conflict markers in the files that conflicted
--- @field conflicts table<string, string> the kind of conflict each path had, by
---        path, as git names it: `CONFLICT (modify/delete)` and the like

--- Parse what `git merge-tree --write-tree -z --name-only` writes.
---
--- The tree comes first, then the paths that conflicted, then an empty field,
--- then a record per message: how many paths it is about, the paths, the kind of
--- message and the message. Only the kind is read of a message, which git keeps
--- stable; the message itself is free-form.
--- @param out string
--- @return gitview.Remerge
function M.parse_remerge(out)
  local f = vim.split(out, '\0', { plain = true })
  local conflicted = {}
  local i = 2
  while f[i] and f[i] ~= '' do
    conflicted[f[i]] = true
    i = i + 1
  end
  local conflicts = {}
  i = i + 1
  while f[i] and f[i] ~= '' do
    local n = tonumber(f[i]) or 0
    local kind = f[i + n + 1] or ''
    for j = i + 1, i + n do
      if conflicted[f[j]] and not conflicts[f[j]] and vim.startswith(kind, 'CONFLICT') then
        conflicts[f[j]] = kind
      end
    end
    i = i + n + 3
  end
  -- Every conflicted path has a message saying why; this is in case one is not.
  for path in pairs(conflicted) do
    conflicts[path] = conflicts[path] or 'CONFLICT'
  end
  return { tree = f[1], conflicts = conflicts }
end

--- Redo the merge of two commits in the object database, as `git merge` would
--- before anyone resolves it. Neither the working tree nor the index is touched.
---
--- The tree and the blobs it writes are referenced by nothing, and go at the
--- next `git gc` once old enough. One already written is not written again.
--- @param p1 string the first parent
--- @param p2 string the second
--- @param cwd string
--- @return gitview.Remerge? remerge
--- @return gitview.GitError? err
function M.remerge(p1, p2, cwd)
  -- Unrelated histories are refused rather than allowed: in a shallow clone the
  -- merge base may only be out of reach, and merging from an empty base would
  -- then make every difference a conflict.
  local res = M.run({ 'git', 'merge-tree', '--write-tree', '-z', '--name-only', p1, p2 }, cwd)
  -- 1 is a merge with conflicts, which is as good an answer as a clean one.
  if res.code ~= 0 and res.code ~= 1 then
    return nil, { what = 'git merge-tree', stderr = res.stderr }
  end
  return M.parse_remerge(res.stdout)
end

--- The tree with nothing in it, for a range to start from when the commit it
--- starts at has no parent.
---
--- Asked of the repository rather than written down: its name depends on the
--- object format, and differs between a SHA-1 and a SHA-256 repository. Writing
--- it is not needed either, since git knows the empty tree without storing it.
---
--- @param cwd string
--- @return string? sha
function M.empty_tree(cwd)
  local res = M.run({ 'git', 'hash-object', '-t', 'tree', '--stdin' }, cwd, { stdin = '' })
  if not res.ok then
    return nil
  end
  return vim.trim(res.stdout)
end

--- Files git is not tracking and has not been told to ignore.
---
--- `git diff` never reports these, so they are the one part of the working tree
--- that has to be asked for separately.
---
--- @param cwd string the repository root; paths come back relative to it
--- @return string[]? paths
--- @return string? err
function M.untracked(cwd)
  local res = M.run({ 'git', 'ls-files', '--others', '--exclude-standard', '-z' }, cwd)
  if not res.ok then
    return nil, res.stderr
  end
  return M.parse_paths(res.stdout)
end

return M
