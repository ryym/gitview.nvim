--- The window a commit message is written in, above the diff pane. Writing its
--- buffer writes nothing.
local util = require('gitview.util')

local M = {}

local HEIGHT = 10

--- @param name string
--- @param lines string[] the message to start from, which does not count as a change
--- @return integer buf
function M.create_buffer(name, lines)
  local buf = vim.api.nvim_create_buf(false, true)
  -- `acwrite` rather than `nofile`, so that a modified message stops `:q` as any
  -- unsaved buffer does: Neovim drops a `nofile` one silently.
  vim.bo[buf].buftype = 'acwrite'
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].swapfile = false
  vim.api.nvim_buf_set_name(buf, name)
  vim.b[buf].gitview_commit = true
  local levels = vim.bo[buf].undolevels
  vim.bo[buf].undolevels = -1
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].undolevels = levels
  vim.bo[buf].modified = false
  vim.api.nvim_create_autocmd('BufWriteCmd', {
    buffer = buf,
    callback = function()
      util.info('nothing is written; run the `commit` action to commit')
    end,
  })
  return buf
end

--- Open `buf` above `win` and enter it.
--- @param buf integer
--- @param win integer
--- @return integer
function M.open_window(buf, win)
  local opened = vim.api.nvim_open_win(buf, true, { split = 'above', win = win, height = HEIGHT })
  util.configure_window_options(opened, { winfixheight = true })
  -- Set once the buffer is in its window, so that `FileType` runs there.
  vim.bo[buf].filetype = 'gitcommit'
  vim.bo[buf].modified = false
  return opened
end

--- @param buf integer
--- @return integer[] the windows showing `buf`, in any tab page
function M.windows(buf)
  return vim.fn.win_findbuf(buf)
end

--- @param buf integer
--- @param title string
function M.set_title(buf, title)
  for _, win in ipairs(M.windows(buf)) do
    util.configure_window_options(win, { winbar = util.escape_statusline(title) })
  end
end

--- Keep the message from being edited while it is being committed, or let it be again.
--- @param buf integer
--- @param title string
--- @param locked boolean
function M.lock(buf, title, locked)
  vim.bo[buf].modifiable = not locked
  M.set_title(buf, title)
end

--- @param buf integer
--- @return string
function M.text(buf)
  return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n') .. '\n'
end

--- Leave a message that was not committed in `:messages`, so that it is not lost.
--- @param why string
--- @param text string
function M.keep(why, text)
  util.warn(('%s; the message was:\n%s'):format(why, vim.trim(text)))
end

return M
