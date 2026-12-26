--- When to run the refreshes nothing asked for by hand.
---
--- A request that cannot be met at once is put off, never dropped.
local M = {}

--- The shortest time from the start of one read to an automatic refresh. The
--- triggers come in bursts, such as passing through a tab page.
local INTERVAL_MS = 300

--- @class gitview.AutoRefresh
--- @field private can_run fun(): boolean
--- @field private run fun()
--- @field private due boolean? whether a refresh has been put off
--- @field private waiting boolean? whether a timer is to try again
--- @field private last integer? when the last read started, in milliseconds
local AutoRefresh = {}
AutoRefresh.__index = AutoRefresh

--- @return integer
local function now()
  return math.floor(vim.uv.hrtime() / 1e6)
end

--- @param can_run fun(): boolean whether the panes may change now. `retry` is to
---        be called once they may, unless something else is read then
--- @param run fun() start the refresh, calling `started`
--- @return gitview.AutoRefresh
function M.new(can_run, run)
  return setmetatable({ can_run = can_run, run = run }, AutoRefresh)
end

--- Refresh now, or as soon as possible.
function AutoRefresh:request()
  self.due = true
  self:retry()
end

--- Run the refresh put off, if there is one and it can run.
function AutoRefresh:retry()
  if not self.due or self.waiting or not self.can_run() then
    return
  end
  local wait = self.last and self.last + INTERVAL_MS - now() or 0
  if wait <= 0 then
    self.run()
    return
  end
  self.waiting = true
  vim.defer_fn(function()
    self.waiting = nil
    self:retry()
  end, wait)
end

--- Note that a read has started, whatever for. It covers what was put off.
function AutoRefresh:started()
  self.due = nil
  self.last = now()
end

return M
