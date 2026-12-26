local hl = require('gitview.diff.highlight')

local test, eq = _G.test, _G.eq

-- The legacy path only exists when :syntax is on.
vim.cmd('syntax enable')

--- Perl has no bundled Tree-sitter parser but does ship a :syntax file, which
--- makes it the fixture for the fallback path.
local PERL = {
  'my $x = "hello";',
  'sub greet {',
  '    my ($name) = @_;',
  '    return "hi $name";',
  '}',
}

--- @param segs table<integer, gitview.Seg[]>
--- @return string[]
local function groups(segs, row)
  local out = {}
  for _, s in ipairs(segs[row] or {}) do
    out[#out + 1] = s.hl_group
  end
  return out
end

test('falls back to legacy syntax when no parser exists', function()
  local buf = hl.ghost_buffer(PERL, 'perl')
  eq(nil, (vim.treesitter.get_parser(buf, 'perl')), 'fixture must have no parser')

  local segs = hl.collect(buf, 'perl')
  assert(next(segs) ~= nil, 'expected legacy syntax segments')
  local g = groups(segs, 0)
  assert(#g > 0, 'first row should be highlighted')
  for _, name in ipairs(g) do
    assert(name:match('^perl'), 'expected a perl syntax group, got ' .. name)
  end
end)

test('legacy segments cover the right text', function()
  local buf = hl.ghost_buffer(PERL, 'perl')
  local segs = hl.collect(buf, 'perl')
  local found = {}
  for _, s in ipairs(segs[0]) do
    found[PERL[1]:sub(s.start_col + 1, s.end_col)] = s.hl_group
  end
  assert(found['my'], 'expected a segment covering exactly "my", got ' .. vim.inspect(found))
  assert(found['$x'], 'expected a segment covering exactly "$x", got ' .. vim.inspect(found))
end)

test('legacy path honours the requested rows', function()
  local buf = hl.ghost_buffer(PERL, 'perl')
  local segs = hl.collect(buf, 'perl', { [2] = true })
  eq({ 2 }, vim.tbl_keys(segs))
end)

test('legacy path keeps context from lines it never probed', function()
  -- The middle of a POD block is only a POD group because of `=pod` far above,
  -- and that line is deliberately left out of the requested rows.
  local lines = { 'my $a = 1;', '', '=pod' }
  for i = 1, 40 do
    lines[#lines + 1] = 'documentation line ' .. i
  end
  lines[#lines + 1] = '=cut'
  local buf = hl.ghost_buffer(lines, 'perl')

  local row = 32 -- 0-based, well inside the block
  eq('documentation line 30', lines[row + 1])
  local segs = hl.collect(buf, 'perl', { [row] = true })
  eq({ 'perlPOD' }, groups(segs, row))
end)

test('legacy segments never split a multibyte character', function()
  local line = 'my $msg = "こんにちは world";'
  local buf = hl.ghost_buffer({ line }, 'perl')
  for _, s in ipairs(hl.collect(buf, 'perl')[0]) do
    local before = line:sub(1, s.start_col)
    local frag = line:sub(s.start_col + 1, s.end_col)
    eq(
      frag,
      vim.fn.strcharpart(line, vim.fn.strchars(before), vim.fn.strchars(frag)),
      'segment ' .. vim.inspect(frag) .. ' is not on character boundaries'
    )
  end
end)

test('treesitter wins when a parser is available', function()
  local buf = hl.ghost_buffer({ 'local x = 1' }, 'lua')
  for _, s in ipairs(hl.collect(buf, 'lua')[0]) do
    assert(s.hl_group:sub(1, 1) == '@', 'expected a treesitter group, got ' .. s.hl_group)
  end
end)

test('both paths report the same priority layer', function()
  local ts = hl.collect(hl.ghost_buffer({ 'local x = 1' }, 'lua'), 'lua')[0][1]
  local syn = hl.collect(hl.ghost_buffer(PERL, 'perl'), 'perl')[0][1]
  eq(ts.priority, syn.priority)
end)

--- A file with a long string, so multi-row captures are in play.
local LUA_DOC = { 'local a = 1', 'local doc = [[' }
for i = 1, 30 do
  LUA_DOC[#LUA_DOC + 1] = 'prose line ' .. i
end
LUA_DOC[#LUA_DOC + 1] = ']]'
LUA_DOC[#LUA_DOC + 1] = 'return a'

test('treesitter path honours the requested rows', function()
  local buf = hl.ghost_buffer(LUA_DOC, 'lua')
  local segs = hl.collect(buf, 'lua', { [0] = true, [33] = true })
  eq({ 0, 33 }, vim.fn.sort(vim.tbl_keys(segs), function(a, b)
    return a - b
  end))
end)

test('restricting rows does not change what those rows get', function()
  -- The parse still covers the whole buffer, so a row deep inside the string
  -- must come out identical whether or not its neighbours were requested.
  local buf = hl.ghost_buffer(LUA_DOC, 'lua')
  local full = hl.collect(buf, 'lua')
  for _, row in ipairs({ 0, 1, 20, 32, 33 }) do
    eq(full[row], hl.collect(buf, 'lua', { [row] = true })[row], 'row ' .. row)
  end
end)

test('a row inside a multi-line string keeps its string capture', function()
  local buf = hl.ghost_buffer(LUA_DOC, 'lua')
  local segs = hl.collect(buf, 'lua', { [20] = true })
  eq('prose line 19', LUA_DOC[21])
  local found = false
  for _, s in ipairs(segs[20] or {}) do
    found = found or s.hl_group == '@string.lua'
  end
  assert(found, 'expected @string.lua, got ' .. vim.inspect(segs[20]))
end)

test('a capture spanning two requested ranges is not duplicated', function()
  local buf = hl.ghost_buffer(LUA_DOC, 'lua')
  -- two disjoint ranges, both inside the same multi-row string capture
  local segs = hl.collect(buf, 'lua', { [10] = true, [20] = true })
  for _, row in ipairs({ 10, 20 }) do
    local strings = 0
    for _, s in ipairs(segs[row] or {}) do
      if s.hl_group == '@string.lua' then
        strings = strings + 1
      end
    end
    eq(1, strings, 'row ' .. row .. ' should carry one string segment')
  end
end)

test('no syntax file is loaded when treesitter can highlight', function()
  local buf = hl.ghost_buffer({ 'local x = 1' }, 'lua')
  assert(hl.collect(buf, 'lua')[0], 'highlights should still be collected')
  eq('', vim.bo[buf].filetype)
  eq('', vim.bo[buf].syntax)
end)

--- Count how often the syntax file of `ft` is loaded, and whether 'filetype'
--- is ever set, while `fn` runs.
--- @param ft string
--- @param fn fun()
--- @return integer loads
--- @return integer filetypes
local function count_loads(ft, fn)
  local loads, filetypes = 0, 0
  local ids = {
    vim.api.nvim_create_autocmd('Syntax', {
      pattern = ft,
      callback = function()
        loads = loads + 1
      end,
    }),
    vim.api.nvim_create_autocmd('FileType', {
      callback = function()
        filetypes = filetypes + 1
      end,
    }),
  }
  local ok, err = pcall(fn)
  vim.iter(ids):each(vim.api.nvim_del_autocmd)
  assert(ok, err)
  return loads, filetypes
end

test('a syntax file is loaded once for many versions, without the filetype', function()
  local loads, filetypes = count_loads('ruby', function()
    for i = 1, 3 do
      assert(next(hl.collect(hl.ghost_buffer({ 'def f' .. i, 'end' }, 'ruby'), 'ruby')))
    end
  end)
  eq({ 1, 0 }, { loads, filetypes })
end)

test('what a version gets does not depend on the versions before it', function()
  local code, doc = {}, { '"""' }
  for i = 1, 100 do
    code[i] = i % 5 == 0 and '' or ('x%d = 1  # comment'):format(i)
    doc[i + 1] = code[i]
  end
  local first = hl.collect(hl.ghost_buffer(code, 'python'), 'python')
  local inside = hl.collect(hl.ghost_buffer(doc, 'python'), 'python')
  assert(not vim.deep_equal(first[50], inside[51]), 'the fixture should color them apart')
  eq(first, hl.collect(hl.ghost_buffer(code, 'python'), 'python'))
end)

test('a syntax file reading the buffer is loaded for each version', function()
  -- `sh` takes the dialect from the shebang, and only bash has `declare`.
  local function declare_group(shebang)
    local buf = hl.ghost_buffer({ shebang, 'declare -a x' }, 'sh')
    return groups(hl.collect(buf, 'sh'), 1)[1]
  end
  local bash, sh = declare_group('#!/bin/bash'), declare_group('#!/bin/dash')
  assert(bash ~= sh, 'the shebang should matter: ' .. vim.inspect({ bash, sh }))
  eq(bash, declare_group('#!/bin/bash'))
end)

test('legacy highlights come back after :syntax off and on', function()
  local before = hl.collect(hl.ghost_buffer(PERL, 'perl'), 'perl')
  vim.cmd('syntax off')
  local off = hl.collect(hl.ghost_buffer(PERL, 'perl'), 'perl')
  vim.cmd('syntax on')
  eq({}, off)
  eq(before, hl.collect(hl.ghost_buffer(PERL, 'perl'), 'perl'))
end)

test('a filetype listed in no_highlight_filetypes is not highlighted', function()
  local config = require('gitview.config')
  local vlib = require('gitview.diff.view')
  --- @param ft string
  local function file_of(ft)
    local view = assert(vlib.build({
      {
        path = '/tmp/a',
        label = 'a',
        ft = ft,
        old_lines = { 'a {}' },
        new_lines = { 'b {}' },
      },
    }, 'HEAD', 3, { algorithm = 'histogram' }))
    local f = view.files[1]
    vlib.dispose(view)
    return f
  end
  local kept = config.values.no_highlight_filetypes
  config.values.no_highlight_filetypes = { 'scss' }
  local scss, css = file_of('scss'), file_of('css')
  config.values.no_highlight_filetypes = kept
  eq({ 'scss', '' }, { scss.ft, scss.lang })
  eq({ 'css', 'css' }, { css.ft, css.lang })
end)

test('a ghost buffer with no filetype is left unhighlighted', function()
  local buf = hl.ghost_buffer(PERL, '')
  eq('', vim.bo[buf].filetype)
  eq('', vim.bo[buf].syntax)
  eq({}, hl.collect(buf, ''))
end)

test('a long comment keeps its color when read a few rows at a time', function()
  vim.cmd('syntax enable')
  -- far longer than the lines Vim looks back for scss
  local lines = { '/*' }
  for i = 2, 60 do
    lines[i] = 'color: red;'
  end
  lines[61] = '*/'
  local buf = hl.ghost_buffer(lines, 'scss')
  local last
  for row = 0, 59 do
    last = hl.collect(buf, 'scss', { [row] = true })
  end
  assert(last[59][1].hl_group:find('Comment'), vim.inspect(last[59]))
end)

test('a long comment keeps its color when the rows alternate between versions', function()
  vim.cmd('syntax enable')
  local lines = { '/*' }
  for i = 2, 60 do
    lines[i] = 'color: red;'
  end
  lines[61] = '*/'
  local old = hl.ghost_buffer(lines, 'scss', 'old')
  local new = hl.ghost_buffer(lines, 'scss', 'new')
  for row = 0, 59 do
    for _, buf in ipairs({ old, new }) do
      local seg = hl.collect(buf, 'scss', { [row] = true })[row][1]
      assert(seg.hl_group:find('Comment'), ('row %d: %s'):format(row, seg.hl_group))
    end
  end
end)
