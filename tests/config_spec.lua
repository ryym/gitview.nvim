local config = require('gitview.config')

local test, eq = _G.test, _G.eq

test('config: a mistaken option is an error, and none of the options is taken', function()
  local kept = config.values
  for message, opts in pairs({
    ['no such option: "difff_context"'] = { difff_context = 3, commit_count = 5 },
    ['commit_count takes a number, not "many"'] = { commit_count = 'many' },
    ['shown_changes is one of both, staged, unstaged, not "stage"'] = { shown_changes = 'stage' },
    ['the configuration is a table, not "tree"'] = 'tree',
  }) do
    local ok, err = pcall(config.set, opts)
    eq(false, ok, message)
    assert(tostring(err):find('gitview: ' .. message, 1, true), err)
    eq(kept, config.values)
  end
end)

test('config: options are merged over the ones set before', function()
  local kept = config.values
  config.set({ commit_count = 5 })
  config.set({ shown_changes = 'staged', no_highlight_filetypes = { 'scss' } })
  config.set()
  local values = config.values
  config.values = kept
  eq(vim.tbl_extend('force', kept, {
    commit_count = 5,
    shown_changes = 'staged',
    no_highlight_filetypes = { 'scss' },
  }), values)
end)

test('config: every algorithm offered is one `vim.diff` takes', function()
  local kept = config.values
  for _, name in ipairs({ 'myers', 'minimal', 'patience', 'histogram' }) do
    config.set({ diff_algorithm = name })
    vim.diff('a\n', 'b\n', { algorithm = name })
  end
  config.values = kept
end)
