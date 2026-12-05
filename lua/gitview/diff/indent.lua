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

--- How many columns a level of space indentation takes in `texts`, judged by
--- how far lines are most often indented past the one before.
--- @param texts string[]
--- @return integer? nil when no line is indented further by spaces
function M.estimate(texts)
  local counts, prev = {}, 0
  for _, text in ipairs(texts) do
    local lead = M.lead(text)
    if #lead < #text and not lead:find('\t') then
      local step = #lead - prev
      -- a single column is more often alignment, such as ` *` in a block comment
      if step >= 2 and step <= 8 then
        counts[step] = (counts[step] or 0) + 1
      end
      prev = #lead
    end
  end
  local best
  for step = 2, 8 do
    if counts[step] and counts[step] > (best and counts[best] or 0) then
      best = step
    end
  end
  return best
end

return M
