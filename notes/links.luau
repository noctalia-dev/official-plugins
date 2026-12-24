--!nonstrict
-- Wiki-style links between notes: [[Note]], [[Note|Label]] and [[Note#Heading]].
-- Pure parser shared by the editor (outgoing links) and the list index
-- (backlinks).

local M = {}

-- Targets mentioned in `text`, in reading order, deduplicated case-insensitively.
function M.targets(text)
  local out = {}
  local seen = {}
  if type(text) ~= "string" or text == "" then
    return out
  end
  for raw in text:gmatch("%[%[([^\r\n]-)%]%]") do
    local target = raw:gsub("|.*$", ""):gsub("#.*$", "")
    target = noctalia.string.trim(target)
    if target ~= "" and not target:find("%c") then
      local key = string.lower(target)
      if not seen[key] then
        seen[key] = true
        table.insert(out, target)
      end
    end
  end
  return out
end

return M
