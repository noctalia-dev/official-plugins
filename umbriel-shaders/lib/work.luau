-- SPDX-License-Identifier: MIT
-- A job advances for about 4 ms per frame and yields at bounded checkpoints.
local M = {}

function M.new(run)
  local thread = coroutine.create(function()
    return run(coroutine.yield)
  end)
  return {
    step = function()
      local deadline = os.clock() + 0.004
      repeat
        local ok, result, err = coroutine.resume(thread)
        if not ok then
          return true, nil, tostring(result)
        end
        if coroutine.status(thread) == "dead" then
          return true, result, err
        end
      until os.clock() >= deadline
      return false
    end,
  }
end

-- Bottom-up merge sort so a large catalogue never needs one unbroken sort call.
function M.sort(items, less, pause)
  local width, count = 1, #items
  local scratch = {}
  while width < count do
    for start = 1, count, width * 2 do
      local middle, finish =
        math.min(start + width, count + 1), math.min(start + width * 2, count + 1)
      local left, right = start, middle
      for dest = start, finish - 1 do
        if left < middle and (right >= finish or not less(items[right], items[left])) then
          scratch[dest], left = items[left], left + 1
        else
          scratch[dest], right = items[right], right + 1
        end
        if dest % 32 == 0 then
          pause()
        end
      end
    end
    for i = 1, count do
      items[i] = scratch[i]
      if i % 32 == 0 then
        pause()
      end
    end
    width *= 2
  end
end

return M
