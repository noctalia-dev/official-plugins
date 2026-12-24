--!nonstrict
-- Bar widget that toggles the Notes panel: the note list with the editor
-- beside it, attached to the bar the widget lives on.

local panels = require("./panels.luau")

local function render()
  barWidget.setGlyph(noctalia.getConfig("glyph") or "notes")
  barWidget.setTooltip(noctalia.tr("title"))
end

function update()
  render()
end

function onClick()
  panels.toggle()
end

render()
