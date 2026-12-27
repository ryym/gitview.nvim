--- Configuration lives in its own module so that anything building a view can
--- read it without depending on `init`.
local M = {}

--- @class gitview.Config
--- @field diff_context integer unchanged lines left open around each hunk
--- @field diff_algorithm string vim.diff() algorithm
--- @field diff_linematch integer 0 keeps hunks identical to `git diff`; see diff.lines.hunks
--- @field ignore_whitespace boolean where a diff starts out; `:Gitview`
---        can turn it on and off while it is open
--- @field shown_changes gitview.Layer which uncommitted changes `:Gitview` starts out
---        showing: `both`, or `staged` or `unstaged` alone
--- @field sidebar_width_ratio number share of the width the sidebar of `:Gitview` takes
--- @field commit_count integer how many recent commits `:Gitview` lists
--- @field commits_height_ratio number share of the sidebar height the commit list takes
--- @field no_highlight_filetypes string[] filetypes shown without syntax highlighting
--- @field file_list_style 'flat'|'tree' whether the sidebar lists files by their
---        paths alone or as a tree of directories
--- @field indent_guides boolean whether the diff draws indent guides
--- @field indent_widths table<string, integer> columns a level of space
---        indentation takes, by filetype
--- @field indent_guide_char string what a guide is drawn with
--- @field no_indent_guide_filetypes string[] filetypes drawn without indent guides
--- @field default_keymaps boolean whether a session's panes are given the
---        default keys; without them every key is the user's to map

--- @type gitview.Config
M.values = {
  diff_context = 3,
  diff_algorithm = 'histogram',
  diff_linematch = 0,
  ignore_whitespace = false,
  shown_changes = 'both',
  sidebar_width_ratio = 0.25,
  commit_count = 100,
  commits_height_ratio = 0.4,
  no_highlight_filetypes = {},
  file_list_style = 'tree',
  indent_guides = true,
  indent_widths = {},
  indent_guide_char = '▏',
  no_indent_guide_filetypes = { 'markdown', 'text', 'rst', 'asciidoc', 'org' },
  default_keymaps = true,
}

--- @type table<string, string[]>
local CHOICES = {
  diff_algorithm = { 'myers', 'minimal', 'patience', 'histogram' },
  shown_changes = { 'both', 'staged', 'unstaged' },
  file_list_style = { 'flat', 'tree' },
}

--- @param opts table
--- @return string? why nil when every option can be taken
local function mistake_in(opts)
  if type(opts) ~= 'table' then
    return ('the configuration is a table, not %s'):format(vim.inspect(opts))
  end
  for key, value in pairs(opts) do
    local want = type(M.values[key])
    if want == 'nil' then
      return ('no such option: %s'):format(vim.inspect(key))
    end
    if type(value) ~= want then
      return ('%s takes a %s, not %s'):format(key, want, vim.inspect(value))
    end
    local choices = CHOICES[key]
    if choices and not vim.tbl_contains(choices, value) then
      return ('%s is one of %s, not %s'):format(key, table.concat(choices, ', '), vim.inspect(value))
    end
  end
  return nil
end

--- Raises an error, and takes none of `opts`, when one of them is mistaken.
--- @param opts? gitview.Config
function M.set(opts)
  local mistake = mistake_in(opts or {})
  if mistake then
    error('gitview: ' .. mistake, 3)
  end
  M.values = vim.tbl_extend('force', M.values, opts or {})
end

--- The subset `vim.diff` takes, under its own key names. A fresh table each
--- call, so a caller with state of its own can layer it on top.
--- @param opts gitview.Config
--- @return {algorithm:string, linematch:integer, ignore_whitespace:boolean}
function M.diff_opts(opts)
  return {
    algorithm = opts.diff_algorithm,
    linematch = opts.diff_linematch,
    ignore_whitespace = opts.ignore_whitespace,
  }
end

return M
