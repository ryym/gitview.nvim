local config = require('gitview.config')
local dlib = require('gitview.diff.lines')
local hl = require('gitview.diff.highlight')
local indent = require('gitview.diff.indent')
local render = require('gitview.diff.render')

local test, eq = _G.test, _G.eq

test('spaces get a guide per level', function()
  eq({ 0, 2, 4 }, indent.columns('      ', 2, 8))
  eq({ 0, 4 }, indent.columns('     ', 4, 8))
  eq({ 0 }, indent.columns('  ', 2, 8))
  eq({}, indent.columns('', 2, 8))
end)

test('each tab is a level whatever the width', function()
  eq({ 0, 4, 8 }, indent.columns('\t\t\t', 2, 4))
end)

test('the width is the step lines are most often indented by', function()
  eq(2, indent.estimate({ 'a', '  b', '    c', '  d', '    e', '      f' }))
  eq(4, indent.estimate({ 'a', '    b', '        c', '    d', '        e' }))
end)

test('single-column steps and tabs do not count towards the width', function()
  local jsdoc = { '/**', ' * a', ' * b', ' */', 'f() {', '    x', '}' }
  eq(4, indent.estimate(jsdoc))
  eq(nil, indent.estimate({ 'a', '\tb', '\t\tc' }))
end)

--- Show the diff of `old` and `new` in the current window and return what the
--- text area holds of each row, guides drawn as `|`.
--- @param old string[]
--- @param new string[]
--- @param ft string
--- @param leftcol integer? scrolls an unwrapped window by this much
--- @return string[]
local function screen(old, new, ft, leftcol)
  local lines = dlib.build(dlib.hunks(old, new), old, new, 99)
  for _, l in ipairs(lines) do
    l.file = 1
  end
  local view = {
    lines = lines,
    hunk_rows = {},
    rev = 'HEAD',
    files = {
      {
        path = '/tmp/x',
        label = 'x',
        old_buf = hl.ghost_buffer(old, ''),
        new_buf = hl.ghost_buffer(new, ''),
        ft = ft,
        lang = ft,
        row = 0,
      },
    },
  }
  local buf = render.render(view)
  vim.api.nvim_win_set_buf(0, buf)
  render.fix_window(0)
  vim.wo.foldenable = false
  vim.wo.winbar = ''
  vim.wo.wrap = not leftcol
  if leftcol then
    vim.api.nvim_win_set_cursor(0, { 2, leftcol + 3 })
    vim.fn.winrestview({ leftcol = leftcol })
  end
  vim.cmd('redraw!')
  local info = vim.fn.getwininfo(vim.api.nvim_get_current_win())[1]
  local rows = {}
  for r = 1, #lines do
    local s = {}
    for c = 1, 12 do
      local ch = vim.fn.screenstring(info.winrow + r - 1, info.wincol + info.textoff + c - 1)
      s[c] = ch == config.values.indent_guide_char and '|' or ch
    end
    rows[r] = (table.concat(s):gsub('%s+$', ''))
  end
  return rows
end

test('guides are drawn on the screen, through blank lines', function()
  config.values.indent_widths = { gvtest = 2 }
  local old = { 'a {', '  b {', '    c', '', '    d', '  }', '}' }
  local new = vim.deepcopy(old)
  new[3] = '    C'
  local rows = screen(old, new, 'gvtest')
  config.values.indent_widths = {}
  eq({ 'a {', '| b {', '| | c', '| | C', '| |', '| | d', '| }', '}' }, rows)
end)

test('guides scroll with the text, and a wrapped window does not scroll', function()
  config.values.indent_widths = { gvtest = 2 }
  local old = { 'a', '      b', 'c' }
  local new = { 'a', '      b', 'C' }
  local scrolled = screen(old, new, 'gvtest', 3)
  local wrapped = screen(old, new, 'gvtest')
  config.values.indent_widths = {}
  eq(' | b', scrolled[2])
  eq('| | | b', wrapped[2])
end)

test('a file with no configured width is drawn by its estimated one', function()
  local old = { 'a', '   b', '      c', '   d', '      e' }
  local new = vim.deepcopy(old)
  new[1] = 'A'
  eq('|  |  c', screen(old, new, 'gvtest')[4])
end)

test('a filetype listed in no_indent_guide_filetypes gets no guides', function()
  local old = { 'a', '  b', '    c', '  d', '    e' }
  local new = vim.deepcopy(old)
  new[1] = 'A'
  eq('    c', screen(old, new, 'markdown')[4])
end)
