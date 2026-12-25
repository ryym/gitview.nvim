local dlib = require('gitview.diff.lines')
local helpers = dofile('tests/helpers.lua')
local hl = require('gitview.diff.highlight')
local render = require('gitview.diff.render')

local test, eq = _G.test, _G.eq

local OLD = {
  'local M = {}',
  '',
  'local doc = [[',
  'plain prose',
  ']]',
  '',
  'function M.add(a, b)',
  '  return a + b',
  'end',
  '',
  'return M',
}
local NEW = {
  'local M = {}',
  '',
  'local doc = [[',
  'plain and tidy prose',
  ']]',
  '',
  'function M.add(a, b, c)',
  '  return a + b',
  'end',
  '',
  'return M',
}

--- @param context integer? defaults to 3, which keeps the fixture fold-free
--- @param old string[]? defaults to `OLD`
--- @param new string[]? defaults to `NEW`
--- @return integer bufnr, gitview.View
local function build(context, old, new)
  old, new = old or OLD, new or NEW
  local hunks = dlib.hunks(old, new)
  local lines, hunk_rows = dlib.build(hunks, old, new, context or 3)
  for _, l in ipairs(lines) do
    if dlib.source_kinds[l.kind] then
      l.file = 1
    end
  end
  local old_buf = hl.ghost_buffer(old, 'lua')
  local new_buf = hl.ghost_buffer(new, 'lua')
  local view = {
    lines = lines,
    hunk_rows = hunk_rows,
    rev = 'HEAD',
    files = {
      {
        path = '/tmp/x.lua',
        label = 'x.lua',
        old_buf = old_buf,
        new_buf = new_buf,
        lang = 'lua',
        row = 1,
      },
    },
  }
  local buf = render.render(view)
  return buf, view
end

local function marks(buf, ns_name, row)
  local ns = vim.api.nvim_get_namespaces()[ns_name]
  return vim.api.nvim_buf_get_extmarks(buf, ns, { row, 0 }, { row, -1 }, { details = true })
end

test('every line of the view is written into the buffer verbatim', function()
  local buf, view = build()
  local text = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  eq(#view.lines, #text)
  for i, l in ipairs(view.lines) do
    eq(l.text, text[i], 'row ' .. i)
  end
  eq(false, vim.bo[buf].modifiable)
end)

test('a deleted line inside a long string is still highlighted as a string', function()
  -- The whole point of the ghost buffers: this line means nothing on its own,
  -- only the surrounding `[[ ]]` makes it a string.
  local buf, view = build()
  helpers.color_all(buf)
  local row
  for i, l in ipairs(view.lines) do
    if l.kind == 'del' and l.text:find('plain prose') then
      row = i - 1
    end
  end
  assert(row, 'expected a deleted line inside the long string')
  local groups = {}
  for _, m in ipairs(marks(buf, 'gitview.syntax', row)) do
    groups[#groups + 1] = m[4].hl_group
  end
  assert(
    vim.tbl_contains(groups, '@string.lua'),
    'expected @string.lua, got ' .. vim.inspect(groups)
  )
end)

test('diff background is a range mark, not line_hl_group', function()
  -- line_hl_group is painted outside extmark priority order and would hide the
  -- word-level highlights entirely.
  local buf, view = build()
  local row
  for i, l in ipairs(view.lines) do
    if l.kind == 'add' then
      row = i - 1
      break
    end
  end
  local found
  for _, m in ipairs(marks(buf, 'gitview.diff', row)) do
    if m[4].hl_group == 'GitviewAdd' then
      found = m[4]
    end
    eq(nil, m[4].line_hl_group, 'line_hl_group must not be used')
  end
  assert(found, 'no GitviewAdd range mark')
  eq(true, found.hl_eol)
  eq(row + 1, found.end_row)
end)

test('word-level marks outrank the line background', function()
  local buf, view = build()
  local line_prio, word_prio
  for i, l in ipairs(view.lines) do
    if l.kind == 'add' and l.text:find('a, b, c') then
      for _, m in ipairs(marks(buf, 'gitview.diff', i - 1)) do
        if m[4].hl_group == 'GitviewAdd' then
          line_prio = m[4].priority
        elseif m[4].hl_group == 'GitviewAddText' then
          word_prio = m[4].priority
        end
      end
    end
  end
  assert(line_prio and word_prio, 'expected both a line and a word mark')
  assert(word_prio > line_prio, 'word mark must win')
end)

test('syntax marks sit above the line background and below the word marks', function()
  local buf, view = build()
  helpers.color_all(buf)
  local syn, line_prio, word_prio
  for i, l in ipairs(view.lines) do
    if l.kind == 'add' and l.text:find('a, b, c') then
      syn = marks(buf, 'gitview.syntax', i - 1)[1][4].priority
      for _, m in ipairs(marks(buf, 'gitview.diff', i - 1)) do
        if m[4].hl_group == 'GitviewAdd' then
          line_prio = m[4].priority
        elseif m[4].hl_group == 'GitviewAddText' then
          word_prio = m[4].priority
        end
      end
    end
  end
  assert(line_prio < syn, 'syntax must beat the line background')
  assert(syn < word_prio, 'word marks must beat syntax')
end)

test('highlight ranges never exceed the line they are on', function()
  local buf, view = build()
  helpers.color_all(buf)
  for i, l in ipairs(view.lines) do
    for _, m in ipairs(marks(buf, 'gitview.syntax', i - 1)) do
      assert(m[4].end_col <= #l.text, ('row %d: end_col %d > %d'):format(i, m[4].end_col, #l.text))
    end
  end
end)

test('the view is dropped when the buffer goes away', function()
  local buf = build()
  assert(render.view_of(buf), 'view should be registered')
  vim.api.nvim_buf_delete(buf, { force = true })
  eq(nil, render.view_of(buf))
end)

-- `v:lua.require(...).fn()` converts the whole module into a Vim value on every
-- call, so a table on it would be copied each time a window option is evaluated.
test('the module holds no table for window options to copy', function()
  build()
  for key, value in pairs(render) do
    assert(type(value) ~= 'table', ('render.%s is a table'):format(key))
  end
end)

test('the gutter is numbered for source lines and blank for the rest', function()
  local buf, view = build(1)
  local win = vim.api.nvim_open_win(buf, false, {
    relative = 'editor',
    width = 40,
    height = 10,
    row = 1,
    col = 1,
  })
  render.set_window_defaults(win)
  render.fix_window(win)
  vim.g.statusline_winid = win

  local source_row, folded_row
  for i, l in ipairs(view.lines) do
    if l.folded then
      folded_row = folded_row or i
    elseif not source_row then
      source_row = i
    end
  end
  assert(folded_row, 'expected the fixture to fold a range')

  vim.v.lnum = source_row
  local real = render.statuscolumn()
  assert(real:find('%d'), 'a source line should show numbers, got ' .. vim.inspect(real))

  vim.v.lnum = folded_row
  local closed = render.statuscolumn()
  eq(nil, closed:find('%d'), 'a closed fold has no line numbers')
  -- the highlight-group markers take no width on screen
  local function width(s)
    return vim.api.nvim_strwidth((s:gsub('%%#%S-#', '')))
  end
  eq(width(real), width(closed), 'and keeps the gutter the same width')

  vim.api.nvim_win_call(win, function()
    vim.cmd(folded_row .. 'foldopen')
  end)
  -- evaluating 'foldexpr' moved it
  vim.v.lnum = folded_row
  local opened = render.statuscolumn()
  assert(opened:find('%d'), 'an opened fold shows its numbers')
  assert(opened:find('GitviewFoldBar', 1, true), 'and a bar marking its rows')
  eq(width(real), width(opened), 'in a gutter of the same width')
  vim.v.lnum = source_row
  eq(nil, render.statuscolumn():find('GitviewFoldBar', 1, true), 'a row outside a fold has no bar')

  vim.api.nvim_win_close(win, true)
  eq(#view.lines, #vim.api.nvim_buf_get_lines(buf, 0, -1, false))
end)

test('the bar of an opened fold bends at its first and last rows', function()
  local buf, view = build(0)
  local win = vim.api.nvim_open_win(buf, false, {
    relative = 'editor',
    width = 40,
    height = 10,
    row = 1,
    col = 1,
  })
  render.set_window_defaults(win)
  render.fix_window(win)
  vim.g.statusline_winid = win

  local first, last
  for i, l in ipairs(view.lines) do
    if l.folded then
      first = first or i
      last = i
    elseif first then
      break
    end
  end
  assert(first and last - first >= 2, 'expected the fixture to fold three rows or more')
  vim.api.nvim_win_call(win, function()
    vim.cmd(first .. 'foldopen')
  end)

  local function bar(row)
    vim.v.lnum = row
    return render.statuscolumn():match('%%#GitviewFoldBar#(.-) $')
  end
  eq('╭', bar(first))
  for row = first + 1, last - 1 do
    eq('│', bar(row))
  end
  eq('╰', bar(last))

  vim.api.nvim_win_close(win, true)
end)

--- The first and last row of every closed fold in `win`.
--- @param win integer
--- @return integer[][]
local function closed_folds(win)
  return vim.api.nvim_win_call(win, function()
    local out = {}
    local row, last = 1, vim.api.nvim_buf_line_count(0)
    while row <= last do
      local first = vim.fn.foldclosed(row)
      if first ~= -1 then
        local stop = vim.fn.foldclosedend(row)
        out[#out + 1] = { first, stop }
        row = stop + 1
      else
        row = row + 1
      end
    end
    return out
  end)
end

test('each run of unchanged lines away from a change is a closed fold', function()
  local buf, view = build(1)
  local win = vim.api.nvim_open_win(buf, false, {
    relative = 'editor',
    width = 40,
    height = 10,
    row = 1,
    col = 1,
  })
  render.set_window_defaults(win)
  render.fix_window(win)

  local runs = {}
  for i, l in ipairs(view.lines) do
    local prev = view.lines[i - 1]
    if l.folded then
      if prev and prev.folded then
        runs[#runs][2] = i
      else
        runs[#runs + 1] = { i, i }
      end
    end
  end
  assert(#runs > 0, 'expected the fixture to fold a range')
  eq(runs, closed_folds(win))

  vim.api.nvim_win_close(win, true)
end)

--- Open `buf` in a window of `width` columns and read the foldtext of the fold
--- over `first`..`last`.
--- @param buf integer
--- @param width integer
--- @param first integer
--- @param last integer
--- @return [string, string][] chunks
--- @return integer room the columns right of the gutter
local function foldtext_of(buf, width, first, last)
  local win = vim.api.nvim_open_win(buf, false, {
    relative = 'editor',
    width = width,
    height = 10,
    row = 1,
    col = 1,
  })
  render.set_window_defaults(win)
  render.fix_window(win)
  local chunks = vim.api.nvim_win_call(win, function()
    vim.v.foldstart, vim.v.foldend = first, last
    return render.foldtext()
  end)
  local info = vim.fn.getwininfo(win)[1]
  local room = info.width - info.textoff
  vim.api.nvim_win_close(win, true)
  return chunks, room
end

--- @param chunks [string, string][]
--- @return string
local function text_of(chunks)
  local out = {}
  for _, c in ipairs(chunks) do
    out[#out + 1] = c[1]
  end
  return table.concat(out)
end

test('a closed run reads as its first line and how many lines it holds', function()
  local buf, view = build(1)
  helpers.color_all(buf)
  -- rows 11-13 are `end`, a blank line and `return M`
  eq('end', view.lines[11].text)
  local chunks = foldtext_of(buf, 60, 11, 13)
  eq('end  3 lines ', text_of(chunks))
  -- the code keeps its syntax
  assert(chunks[1][2]:find('^@keyword'), vim.inspect(chunks[1]))
  eq({ '  3 lines ', 'GitviewSeparator' }, chunks[#chunks])
end)

test('a closed run skips its blank lines and keeps the indent', function()
  local old = { 'x', '', '', '  local y = 1', 'z', 'a', 'b', 'c' }
  local new = vim.deepcopy(old)
  new[1] = 'X'
  local buf, view = build(1, old, new)
  eq(true, view.lines[4].folded)
  eq('  local y = 1  6 lines ', text_of((foldtext_of(buf, 60, 4, 9))))
  -- a run of nothing but blank lines has no line to show
  eq('', view.lines[4].text)
  eq('  1 line ', text_of((foldtext_of(buf, 60, 4, 4))))
end)

test('a closed run expands tabs and is cut to the window', function()
  local long = '\tlocal value = ' .. ('x'):rep(80)
  local old = { 'a', 'b', long, 'c', 'd' }
  local new = vim.deepcopy(old)
  new[1] = 'A'
  local buf, view = build(1, old, new)
  eq(long, view.lines[4].text)
  local chunks, room = foldtext_of(buf, 50, 4, 6)
  local text = text_of(chunks)
  eq(vim.bo[buf].tabstop, #text:match('^ *'), 'the tab is spaces up to the next stop')
  eq(room, vim.api.nvim_strwidth(text), 'the code is cut so the label fits')
  assert(text:find('  3 lines $'), text)
end)

--- Build the default view with 'synmaxcol' set to `col`. The diff buffer is
--- created inside `build`, so it takes the global value.
--- @param col integer
--- @return integer bufnr, gitview.View
local function build_with_synmaxcol(col)
  local saved = vim.o.synmaxcol
  vim.o.synmaxcol = col
  local ok, buf, view = pcall(build)
  vim.o.synmaxcol = saved
  assert(ok, buf)
  return buf, view
end

test("a line longer than 'synmaxcol' gets no syntax, and a shorter one does", function()
  local buf, view = build_with_synmaxcol(#'  return a + b')
  helpers.color_all(buf)
  local long, short
  for i, l in ipairs(view.lines) do
    if l.text == 'function M.add(a, b, c)' then
      long = i - 1
    elseif l.text == '  return a + b' then
      short = i - 1
    end
  end
  assert(long and short, 'expected both lines in the fixture')
  eq({}, marks(buf, 'gitview.syntax', long))
  assert(#marks(buf, 'gitview.syntax', short) > 0, 'the shorter line lost its syntax')
end)

test("a pair of lines longer than 'synmaxcol' gets no word marks", function()
  local function word_marks(buf, view)
    local n = 0
    for i in ipairs(view.lines) do
      for _, m in ipairs(marks(buf, 'gitview.diff', i - 1)) do
        if m[4].hl_group == 'GitviewAddText' or m[4].hl_group == 'GitviewDeleteText' then
          n = n + 1
        end
      end
    end
    return n
  end
  assert(word_marks(build_with_synmaxcol(0)) > 0, 'expected the fixture to mark words')
  eq(0, word_marks(build_with_synmaxcol(#'function M.add(a, b)' - 1)))
end)

test("a 'synmaxcol' of 0 leaves every line its syntax", function()
  local buf, view = build_with_synmaxcol(0)
  helpers.color_all(buf)
  for i, l in ipairs(view.lines) do
    if l.text == 'function M.add(a, b, c)' then
      assert(#marks(buf, 'gitview.syntax', i - 1) > 0, 'the line lost its syntax')
    end
  end
end)

--- @param buf integer
--- @param fn fun(win: integer)
local function in_diff_window(buf, fn)
  local win = vim.api.nvim_open_win(buf, true, {
    relative = 'editor',
    width = 60,
    height = 10,
    row = 0,
    col = 0,
  })
  render.set_window_defaults(win)
  render.fix_window(win)
  local ok, err = pcall(fn, win)
  vim.api.nvim_win_close(win, true)
  assert(ok, err)
end

--- @param buf integer
--- @param row integer 1-based
--- @return boolean
local function is_colored(buf, row)
  return #marks(buf, 'gitview.syntax', row - 1) > 0
end

test('a row gets its syntax once it is scrolled to', function()
  local lines = {}
  for i = 1, 50 do
    lines[i] = 'local v = ' .. i
  end
  local buf = build(3, {}, lines)
  in_diff_window(buf, function()
    helpers.redraw_colored()
    eq({ true, false }, { is_colored(buf, 1), is_colored(buf, 50) })
    vim.cmd('normal! G')
    helpers.redraw_colored()
    eq({ true, false }, { is_colored(buf, 50), is_colored(buf, 25) })
  end)
end)

test('a folded row gets its syntax once its fold is opened', function()
  local buf, view = build(1)
  eq({ 'return M', true }, { view.lines[13].text, view.lines[13].folded })
  in_diff_window(buf, function()
    vim.cmd('normal! G')
    helpers.redraw_colored()
    eq(false, is_colored(buf, 13))
    vim.cmd('normal! zo')
    helpers.redraw_colored()
    eq(true, is_colored(buf, 13))
  end)
end)

test('a closed run starting with a blank line shows its code colored', function()
  local old = { 'x', 'y', '', 'local y = 1', 'z' }
  local new = vim.deepcopy(old)
  new[1] = 'X'
  local buf, view = build(1, old, new)
  eq({ '', true }, { view.lines[4].text, view.lines[4].folded })
  in_diff_window(buf, function(win)
    vim.cmd.redraw()
    local pos = vim.fn.screenpos(win, 4, 1)
    local plain = vim.fn.screenattr(pos.row, pos.col)
    helpers.redraw_colored()
    eq('l', vim.fn.screenstring(pos.row, pos.col))
    assert(
      vim.fn.screenattr(pos.row, pos.col) ~= plain,
      'the fold was not redrawn with its colors'
    )
  end)
end)

-- The groups whose colors we compute; the rest are plain `default link`s, which
-- survive a colorscheme change on their own.
local COLOR_GROUPS =
  { 'GitviewAdd', 'GitviewDelete', 'GitviewAddText', 'GitviewDeleteText' }

test('colors are defined by rendering, not by setup()', function()
  -- Reproduce a session where setup() was never called: drop the ColorScheme
  -- hook, then load a colorscheme, which clears every highlight group. Only
  -- opening a diff should be needed to get the colors back.
  vim.api.nvim_create_augroup('gitview.highlights', { clear = true })
  render.ensure_highlights_reset()
  vim.cmd.colorscheme('default')
  for _, name in ipairs(COLOR_GROUPS) do
    eq({}, vim.api.nvim_get_hl(0, { name = name }), name .. ' should start undefined')
  end

  build()

  for _, name in ipairs(COLOR_GROUPS) do
    local h = vim.api.nvim_get_hl(0, { id = vim.api.nvim_get_hl_id_by_name(name), link = false })
    assert(h.bg, name .. ' should carry a background color')
  end
  for _, name in ipairs({ 'GitviewSeparator', 'GitviewFileHeader' }) do
    assert(next(vim.api.nvim_get_hl(0, { name = name })), name .. ' should be defined')
  end
end)

-- A notice paints with `GitviewSeparator`, so it is a first use of the groups
-- just as much as a diff is: a session whose first selection has no view to show
-- would otherwise draw it against a group nothing had defined yet. The computed
-- groups are the evidence, since a plain `default link` survives on its own and
-- so cannot tell whether the definition pass ran.
test('a notice defines the colors as much as a diff does', function()
  vim.api.nvim_create_augroup('gitview.highlights', { clear = true })
  render.ensure_highlights_reset()
  vim.cmd.colorscheme('default')
  for _, name in ipairs(COLOR_GROUPS) do
    eq({}, vim.api.nvim_get_hl(0, { name = name }), name .. ' should start undefined')
  end

  local buf = render.create_buffer()
  render.notice(buf, 'nothing to show')

  for _, name in ipairs(COLOR_GROUPS) do
    assert(next(vim.api.nvim_get_hl(0, { name = name })), name .. ' should be defined')
  end
  vim.api.nvim_buf_delete(buf, { force = true })
end)

test('add and delete backgrounds differ, and each differs from its word color', function()
  render.setup_highlights()
  local function bg(name)
    return vim.api.nvim_get_hl(0, { id = vim.api.nvim_get_hl_id_by_name(name), link = false }).bg
  end
  assert(bg('GitviewAdd') ~= bg('GitviewDelete'), 'add and delete must be distinguishable')
  assert(bg('GitviewAdd') ~= bg('GitviewAddText'), 'word highlight must stand out')
  assert(bg('GitviewDelete') ~= bg('GitviewDeleteText'), 'word highlight must stand out')
end)

-- A colorscheme that leaves the terminal background showing through defines no
-- `Normal` bg at all. The word colors used to be derived from it and fell back
-- to the line color when it was missing, so they rendered invisibly.
test('word colors stand out even when Normal has no background', function()
  local normal = vim.api.nvim_get_hl(0, { name = 'Normal', link = false })
  vim.api.nvim_set_hl(0, 'Normal', { fg = normal.fg })
  local ok, err = pcall(function()
    -- The groups are defined with `default`, so an earlier test's values would
    -- survive `setup_highlights()` and hide what this one is measuring.
    vim.cmd('hi clear GitviewAddText')
    vim.cmd('hi clear GitviewDeleteText')
    render.setup_highlights()
    local function bg(name)
      return vim.api.nvim_get_hl(0, { id = vim.api.nvim_get_hl_id_by_name(name), link = false }).bg
    end
    assert(bg('GitviewAdd') ~= bg('GitviewAddText'), 'word highlight must stand out')
    assert(bg('GitviewDelete') ~= bg('GitviewDeleteText'), 'word highlight must stand out')
  end)
  vim.api.nvim_set_hl(0, 'Normal', normal)
  vim.cmd('hi clear GitviewAddText')
  vim.cmd('hi clear GitviewDeleteText')
  render.setup_highlights()
  assert(ok, err)
end)

-- Some colorschemes keep their diff colors close to the background, and the
-- plain push left the words hardly distinguishable from their lines.
test('word colors stand out from a faint diff color', function()
  local color = require('gitview.diff.color')
  local saved = {}
  for _, name in ipairs({ 'Normal', 'DiffAdd', 'DiffDelete' }) do
    saved[name] = vim.api.nvim_get_hl(0, { name = name, link = false })
  end
  vim.api.nvim_set_hl(0, 'Normal', { bg = 0x1a1b26 })
  vim.api.nvim_set_hl(0, 'DiffAdd', { bg = 0x20303b })
  vim.api.nvim_set_hl(0, 'DiffDelete', { bg = 0x37222c })
  local groups = {
    GitviewAdd = 'GitviewAddText',
    GitviewDelete = 'GitviewDeleteText',
    GitviewStagedAdd = 'GitviewStagedAddText',
    GitviewStagedDelete = 'GitviewStagedDeleteText',
  }
  local function clear()
    for line, word in pairs(groups) do
      vim.cmd('hi clear ' .. line)
      vim.cmd('hi clear ' .. word)
    end
  end
  local ok, err = pcall(function()
    clear()
    render.setup_highlights()
    local function bg(name)
      return vim.api.nvim_get_hl(0, { id = vim.api.nvim_get_hl_id_by_name(name), link = false }).bg
    end
    for line, word in pairs(groups) do
      assert(
        color.distance(bg(line), bg(word)) >= color.MIN_DISTANCE,
        word .. ' must stand out from ' .. line
      )
    end
  end)
  for name, h in pairs(saved) do
    vim.api.nvim_set_hl(0, name, h)
  end
  clear()
  render.setup_highlights()
  assert(ok, err)
end)

-- Colorschemes that mark changes with a background give `Added` the normal text
-- color as its foreground. Taken as the count's color, it showed no green at
-- all on a file header's band, which replaces the background.
test('counts take their color from a group that colors its text', function()
  local names = { 'Added', 'Removed', 'diffAdded', 'diffRemoved', 'GitSignsAdd', 'GitSignsDelete' }
  local saved = {}
  for _, name in ipairs(names) do
    saved[name] = vim.api.nvim_get_hl(0, { name = name, link = false })
  end
  local counts = {
    'GitviewStatAdd',
    'GitviewStatDelete',
    'GitviewFileHeaderStatAdd',
    'GitviewFileHeaderStatDelete',
  }
  local function clear()
    for _, name in ipairs(counts) do
      vim.cmd('hi clear ' .. name)
    end
  end
  local function get(name)
    return vim.api.nvim_get_hl(0, { id = vim.api.nvim_get_hl_id_by_name(name), link = false })
  end
  local ok, err = pcall(function()
    vim.api.nvim_set_hl(0, 'Added', { fg = 0xffffff, bg = 0x20301e })
    vim.api.nvim_set_hl(0, 'Removed', { fg = 0xffffff, bg = 0x3a1f1c })
    vim.api.nvim_set_hl(0, 'diffAdded', { fg = 0x00ff00, reverse = true })
    vim.api.nvim_set_hl(0, 'diffRemoved', { fg = 0xff0000, ctermfg = 1 })
    vim.api.nvim_set_hl(0, 'GitSignsAdd', { fg = 0x00aa00 })
    clear()
    render.setup_highlights()
    eq(0x00aa00, get('GitviewStatAdd').fg, 'passes over a background and a reversed group')
    eq(nil, get('GitviewStatAdd').bg)
    eq(0xff0000, get('GitviewStatDelete').fg, 'takes the first group that colors its text')
    eq(1, get('GitviewStatDelete').ctermfg)
    eq(0x00aa00, get('GitviewFileHeaderStatAdd').fg, 'keeps the color on the band')
    eq(0xff0000, get('GitviewFileHeaderStatDelete').fg, 'keeps the color on the band')

    for _, name in ipairs({ 'diffAdded', 'diffRemoved', 'GitSignsAdd' }) do
      vim.api.nvim_set_hl(0, name, {})
    end
    clear()
    render.setup_highlights()
    for _, name in ipairs({ 'GitviewStatAdd', 'GitviewStatDelete' }) do
      local h = get(name)
      assert(h.fg and h.fg ~= 0xffffff, name .. ' should fall back to a color of its own')
    end
    assert(get('GitviewStatAdd').fg ~= get('GitviewStatDelete').fg, 'add and delete must differ')
  end)
  for name, h in pairs(saved) do
    vim.api.nvim_set_hl(0, name, h)
  end
  clear()
  render.setup_highlights()
  assert(ok, err)
end)

test('a colorscheme change puts the groups back', function()
  render.setup_highlights()
  vim.cmd.colorscheme('default')
  local after = vim.api.nvim_get_hl(0, {
    id = vim.api.nvim_get_hl_id_by_name('GitviewAdd'),
    link = false,
  })
  assert(after.bg, 'GitviewAdd should be redefined after :colorscheme')
  eq(
    vim.api.nvim_get_hl(0, { id = vim.api.nvim_get_hl_id_by_name('DiffAdd'), link = false }).bg,
    after.bg,
    'and should follow the new DiffAdd'
  )
end)

--- A view of a single-line file, small enough that redrawing into a buffer that
--- held a bigger one leaves visibly fewer rows.
--- @param text string
--- @return gitview.View
local function tiny_view(text)
  return {
    lines = { { text = text, kind = 'add', new_lnum = 1, side = 'new', row = 0, file = 1 } },
    hunk_rows = { 1 },
    rev = 'HEAD',
    files = {
      {
        path = '/tmp/y.lua',
        label = 'y.lua',
        old_buf = hl.ghost_buffer({}, 'lua'),
        new_buf = hl.ghost_buffer({ text }, 'lua'),
        lang = 'lua',
        row = 1,
      },
    },
  }
end

-- The file-list UI keeps one diff buffer and draws each selected file into it,
-- so a redraw has to leave nothing of the view before it.
test('draw replaces the previous view entirely', function()
  local buf = build()
  local before = vim.api.nvim_buf_line_count(buf)
  assert(before > 1, 'fixture should be several rows')

  local view = tiny_view('local z = 1')
  render.draw(buf, view)

  eq({ 'local z = 1' }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
  eq(view, render.view_of(buf))
  -- Marks of the discarded view would sit on rows that no longer exist.
  for _, ns in ipairs({ 'gitview.syntax', 'gitview.diff' }) do
    local id = vim.api.nvim_get_namespaces()[ns]
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, id, 0, -1, {})) do
      assert(m[2] == 0, ns .. ' kept a mark on row ' .. m[2])
    end
  end
  eq(false, vim.bo[buf].modifiable)
  vim.api.nvim_buf_delete(buf, { force = true })
end)

test('a view is freed once its buffer shows something else', function()
  local function ghosts_of(view)
    return { view.files[1].old_buf, view.files[1].new_buf }
  end
  local function valid(ghosts)
    return vim.tbl_map(vim.api.nvim_buf_is_valid, ghosts)
  end
  local buf, view = build()
  local ghosts = ghosts_of(view)
  helpers.color_all(buf)
  eq({ true, true }, valid(ghosts))

  view = tiny_view('local z = 1')
  render.draw(buf, view)
  eq({ false, false }, valid(ghosts), 'after another view')

  ghosts = ghosts_of(view)
  render.notice(buf, 'nothing')
  eq({ false, false }, valid(ghosts), 'after a notice')

  view = tiny_view('local z = 1')
  ghosts = ghosts_of(view)
  render.draw(buf, view)
  vim.api.nvim_buf_delete(buf, { force = true })
  eq({ false, false }, valid(ghosts), 'after the buffer is gone')
end)

test('a ghost buffer wiped from outside costs its colors alone', function()
  local buf, view = build()
  local new_buf = view.files[1].new_buf
  vim.api.nvim_buf_delete(view.files[1].old_buf, { force = true })
  helpers.color_all(buf)
  for row, l in ipairs(view.lines) do
    if l.kind == 'add' then
      eq(true, is_colored(buf, row), 'the other version keeps its colors')
    end
  end
  render.notice(buf, 'nothing')
  eq({ 'nothing' }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
  eq(false, vim.api.nvim_buf_is_valid(new_buf))
end)

test('a view replaced before it is colored leaves nothing behind', function()
  local buf = build()
  in_diff_window(buf, function()
    vim.cmd.redraw()
    render.draw(buf, tiny_view('local z = 1'))
    helpers.redraw_colored()
  end)
  local syntax = vim.api.nvim_get_namespaces()['gitview.syntax']
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, syntax, 0, -1, {})) do
    eq(0, m[2])
  end
  eq(true, is_colored(buf, 1))
end)

-- A marker is no code in any language, and a parser makes an error of it. The
-- lines between them are code, broken up as it is.
test('a conflict colors its code but not its markers', function()
  local view = assert(require('gitview.diff.view').build({
    {
      path = '/tmp/c.lua',
      label = 'c.lua',
      ft = 'lua',
      old_lines = {},
      new_lines = {
        '<<<<<<< HEAD',
        'local a = "ours"',
        '=======',
        'local a = "theirs"',
        '>>>>>>> other',
      },
      conflicted = true,
    },
  }, 'HEAD', 3, { algorithm = 'histogram' }))
  local buf = render.render(view)
  helpers.color_all(buf)
  for row = 1, #view.lines - 1 do
    local l = view.lines[row + 1]
    local n = #marks(buf, 'gitview.syntax', row)
    if l.part == 'marker' then
      eq(0, n, 'marker row ' .. row)
    else
      assert(n > 0, 'no syntax on row ' .. row)
    end
  end
  local groups = {}
  for row = 1, #view.lines - 1 do
    for _, m in ipairs(marks(buf, 'gitview.diff', row)) do
      groups[#groups + 1] = m[4].hl_group
    end
  end
  eq({
    'GitviewConflictOursMarker',
    'GitviewConflictOurs',
    'GitviewConflictSeparator',
    'GitviewConflictTheirs',
    'GitviewConflictTheirsMarker',
  }, groups)
  vim.api.nvim_buf_delete(buf, { force = true })
end)
