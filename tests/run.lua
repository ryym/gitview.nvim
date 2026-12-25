-- Test runner:
--   nvim --headless --clean -l tests/run.lua [spec file...]
--
-- Tests are spread over `JOBS` processes. `JOBS=1` runs them all in this one.
local MAX_DEFAULT_JOBS = 8

--- @class gitview.TestResult
--- @field index integer position in the whole suite
--- @field file string
--- @field name string
--- @field err string? set when the test failed

-- Absolute, since specs `:lcd` elsewhere and may load a module only then.
local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))
vim.opt.runtimepath:append(root)

local function eq(expected, actual, msg)
  if not vim.deep_equal(expected, actual) then
    error(
      ('%s\n  expected: %s\n  actual:   %s'):format(
        msg or 'mismatch',
        vim.inspect(expected),
        vim.inspect(actual)
      ),
      2
    )
  end
end

--- @param files string[]
--- @param shard integer from 0 to `shards - 1`
--- @param shards integer
--- @param on_result fun(result: gitview.TestResult)
local function run_shard(files, shard, shards, on_result)
  local index = 0
  local current

  _G.eq = eq
  _G.test = function(name, fn)
    index = index + 1
    if index % shards ~= shard then
      return
    end
    local ok, err = pcall(fn)
    on_result({
      index = index,
      file = current,
      name = name,
      err = not ok and tostring(err) or nil,
    })
  end

  -- Most specs read the flat list; those about the tree switch to it themselves.
  require('gitview.config').values.file_list_style = 'flat'

  for _, file in ipairs(files) do
    current = file
    dofile(file)
  end
end

--- @return fun(result: gitview.TestResult) report
--- @return fun(crashes: integer) finish
local function reporter()
  local total, failures = 0, 0
  local last_file

  local function report(result)
    if result.file ~= last_file then
      last_file = result.file
      io.write(result.file .. '\n')
    end
    total = total + 1
    if result.err then
      failures = failures + 1
      io.write(('  FAIL %s\n       %s\n'):format(result.name, result.err))
    else
      io.write(('  ok   %s\n'):format(result.name))
    end
  end

  local function finish(crashes)
    io.write(('\n%d tests, %d failures\n'):format(total, failures))
    if crashes > 0 then
      io.write(('%d test processes crashed; their results are missing\n'):format(crashes))
    end
    if failures > 0 or crashes > 0 then
      vim.cmd('cquit 1')
    end
  end

  return report, finish
end

--- @param files string[]
--- @param jobs integer
local function run_parallel(files, jobs)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, 'p')

  local workers = {}
  for shard = 0, jobs - 1 do
    local output = ('%s/%d'):format(dir, shard)
    local cmd = { vim.v.progpath, '--headless', '--clean', '-l', arg[0] }
    vim.list_extend(cmd, { '--shard', tostring(shard), tostring(jobs), output })
    vim.list_extend(cmd, files)
    workers[#workers + 1] = { proc = vim.system(cmd), output = output }
  end

  local results, crashes = {}, 0
  for shard, worker in ipairs(workers) do
    local done = worker.proc:wait()
    local file = io.open(worker.output, 'rb')
    if done.code == 0 and file then
      vim.list_extend(results, vim.mpack.decode(file:read('*a')))
    else
      crashes = crashes + 1
      io.write(
        ('test process %d/%d crashed (code %d, signal %d)\n%s%s\n'):format(
          shard,
          jobs,
          done.code,
          done.signal,
          done.stdout,
          done.stderr
        )
      )
    end
    if file then
      file:close()
    end
  end
  vim.fn.delete(dir, 'rf')

  table.sort(results, function(a, b)
    return a.index < b.index
  end)
  local report, finish = reporter()
  vim.iter(results):each(report)
  finish(crashes)
end

if arg[1] == '--shard' then
  local results = {}
  run_shard(vim.list_slice(arg, 5), tonumber(arg[2]), tonumber(arg[3]), function(result)
    results[#results + 1] = result
  end)
  local file = assert(io.open(arg[4], 'wb'))
  file:write(vim.mpack.encode(results))
  file:close()
  return
end

local files = #arg > 0 and vim.list_slice(arg, 1) or vim.fn.glob('tests/*_spec.lua', false, true)
local jobs = tonumber(vim.env.JOBS) or math.min(vim.uv.available_parallelism(), MAX_DEFAULT_JOBS)

if jobs > 1 then
  run_parallel(files, jobs)
else
  local report, finish = reporter()
  run_shard(files, 0, 1, report)
  finish(0)
end
