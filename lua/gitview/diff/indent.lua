--- Where the indent guides of a diff's lines go.
local M = {}

--- @param text string
--- @return string
function M.lead(text)
  return text:match('^[ \t]*')
end

--- Screen columns of the guides for a line indented by `lead`. A level of
--- spaces takes `width` columns and a tab is a level of its own.
--- @param lead string leading whitespace
--- @param width integer
--- @param tabstop integer
--- @return integer[]
function M.columns(lead, width, tabstop)
  local cols, col = {}, 0
  for i = 1, #lead do
    local tab = lead:byte(i) == 9
    if tab or col % width == 0 then
      cols[#cols + 1] = col
    end
    col = tab and col + tabstop - col % tabstop or col + 1
  end
  return cols
end

return M
