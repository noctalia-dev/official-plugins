-- SPDX-License-Identifier: MIT
-- The published community catalogue: fetch, cache, index, search, resolve.
local Slots = require("./slots.luau")

local M = {}

M.url =
  "https://raw.githubusercontent.com/noctalia-dev/community-umbriel-shaders/catalogue/catalogue.json"
M.maxAgeSeconds = 24 * 60 * 60

local function safe(path)
  return type(path) == "string"
    and path ~= ""
    and path:sub(1, 1) ~= "/"
    and not path:find("..", 1, true)
end

local function allSafe(paths)
  if paths == nil then
    return true
  end
  if type(paths) ~= "table" then
    return false
  end
  for _, path in ipairs(paths) do
    if not safe(path) then
      return false
    end
  end
  return true
end

local function byName(a, b)
  return a.name:lower() < b.name:lower()
end

-- Settings become TOML: keys must be dotted bare keys with no empty segment, values scalars.
local function validKey(key)
  if type(key) ~= "string" then
    return false
  end
  for _, part in ipairs(key:split(".")) do
    if not part:match("^[%w_%-]+$") then
      return false
    end
  end
  return true
end

local function validSettings(settings)
  if type(settings) ~= "table" then
    return false
  end
  for key, value in pairs(settings) do
    local t = type(value)
    if not validKey(key) or (t ~= "string" and t ~= "number" and t ~= "boolean") then
      return false
    end
  end
  return true
end

local function hasEntryFields(effect)
  return type(effect) == "table"
    and type(effect.id) == "string"
    and type(effect.name) == "string"
    and type(effect.preset) == "string"
end

local function presetPath(effect)
  return (effect.path or effect.id) .. "/effect.toml"
end

local function isListable(effect)
  if
    effect.role ~= "effect"
    or type(effect.uses) ~= "table"
    or #effect.uses == 0
    or (effect.dependencies ~= nil and type(effect.dependencies) ~= "table")
  then
    return false
  end
  if effect.kind == "backdrop" then
    return #effect.uses == 1
      and effect.uses[1] == Slots.backdrop
      and safe(effect.path or effect.id)
      and type(effect.install_files) == "table"
      and table.find(effect.install_files, presetPath(effect)) ~= nil
  end
  for _, slot in ipairs(effect.uses) do
    if not table.find(Slots.global, slot) then
      return false
    end
  end
  local activation = effect.activation
  return type(activation) == "table"
    and type(activation.include) == "table"
    and validSettings(activation.settings)
end

local function indexFamily(family, backdrops)
  if type(family) ~= "table" or type(family.name) ~= "string" then
    return nil
  end
  local activation = family.activation
  if activation ~= nil then
    return type(activation) == "table" and validSettings(activation.settings) and family or nil
  end
  -- Glass groups alternatives. Only offer members that passed the Browse checks.
  if type(family.id) ~= "string" or type(family.members) ~= "table" then
    return nil
  end
  local alternatives = {}
  for _, id in ipairs(family.members) do
    if backdrops[id] then
      table.insert(alternatives, backdrops[id])
    end
  end
  if #alternatives == 0 then
    return nil
  end
  local group = table.clone(family)
  group.alternatives = alternatives
  return group
end

function M.index(data)
  if type(data) ~= "table" or data.schema_version ~= 1 or type(data.effects) ~= "table" then
    return nil, noctalia.tr("error.catalogue")
  end
  local revision = type(data.source) == "table" and data.source.revision
  if type(revision) ~= "string" or not revision:match("^%x+$") then
    return nil, noctalia.tr("error.catalogue_revision")
  end
  local cat = { revision = revision, effects = {}, byId = {}, byPreset = {}, families = {} }
  for _, effect in ipairs(data.effects) do
    local usable = hasEntryFields(effect)
    if usable then
      local image = type(effect.preview) == "table" and effect.preview.image or nil
      local include = type(effect.activation) == "table" and effect.activation.include or nil
      usable = allSafe(effect.install_files) and allSafe(include) and (image == nil or safe(image))
    end
    if usable then
      cat.byId[effect.id] = effect
      if isListable(effect) then
        table.insert(cat.effects, effect)
      end
    end
  end
  -- An effect is only offered when every dependency it names is indexed.
  local listed, backdrops = {}, {}
  for _, effect in ipairs(cat.effects) do
    local complete = true
    for _, depId in ipairs(effect.dependencies or {}) do
      if cat.byId[depId] == nil then
        complete = false
      end
    end
    if complete then
      table.insert(listed, effect)
      if effect.kind == "backdrop" then
        backdrops[effect.id] = effect
      end
    end
  end
  cat.effects = listed
  -- Families select members by preset; only offer effects that can be applied.
  for _, effect in ipairs(listed) do
    cat.byPreset[effect.preset] = effect
  end
  table.sort(cat.effects, byName)
  for _, family in ipairs(type(data.families) == "table" and data.families or {}) do
    local indexed = indexFamily(family, backdrops)
    if indexed then
      table.insert(cat.families, indexed)
    end
  end
  table.sort(cat.families, byName)
  return cat
end

function M.search(effects, query, slot)
  local needle = (query or ""):lower()
  local out = {}
  for _, effect in ipairs(effects) do
    if slot == nil or table.find(effect.uses or {}, slot) then
      local haystack = table
        .concat({
          effect.name,
          effect.description or "",
          effect.author or "",
          table.concat(effect.tags or {}, " "),
        }, " ")
        :lower()
      if needle == "" or haystack:find(needle, 1, true) then
        table.insert(out, effect)
      end
    end
  end
  return out
end

-- A self-contained selection entry: everything needed to render, download and
-- undo without the catalogue.
function M.resolve(cat, effect, slot, shadersDir)
  if effect.imported then
    return {
      id = effect.id,
      name = effect.name,
      preset = effect.preset,
      include = table.clone(effect.include),
      deps = {},
      files = {},
      settings = Slots.selector(slot, effect.preset),
    }
  end
  local files, seen, deps = {}, {}, {}
  local function addFiles(e)
    for _, path in ipairs(e.install_files or {}) do
      if not seen[path] then
        seen[path] = true
        table.insert(files, path)
      end
    end
  end
  addFiles(effect)
  for _, depId in ipairs(effect.dependencies or {}) do
    local dep = cat.byId[depId]
    if dep then
      addFiles(dep)
      table.insert(deps, depId)
    end
  end
  local base = shadersDir .. "/" .. cat.revision .. "/"
  local activation = effect.activation
  if slot == Slots.backdrop then
    -- Include the original preset with its glass inputs and ordered passes.
    -- The user-selected app supplies the rule, never the catalogue example.
    activation = { include = { presetPath(effect) }, settings = {} }
  end
  local include = {}
  for _, path in ipairs(activation.include) do
    table.insert(include, base .. path)
  end
  local settings = Slots.filter(activation.settings, slot)
  for key, value in pairs(Slots.selector(slot, effect.preset)) do
    if settings[key] == nil then
      settings[key] = value
    end
  end
  return {
    id = effect.id,
    name = effect.name,
    preset = effect.preset,
    revision = cat.revision,
    files = files,
    include = include,
    deps = deps,
    settings = settings,
  }
end

-- The member effect a family selects for each slot, read from its activation.
function M.familySlots(cat, family)
  local out = {}
  if not family.activation then
    return out
  end
  for key, value in pairs(family.activation.settings) do
    local slot = key:match("^(effects%.[%w_]+)$") or key:match("^(animation%.[%w_]+)%.effect$")
    local effect = slot and type(value) == "string" and cat.byPreset[value]
    if effect and effect.kind ~= "backdrop" and table.find(Slots.global, slot) then
      out[slot] = effect
    end
  end
  return out
end

local function cachePath(dataDir)
  return dataDir .. "/catalogue.json"
end

function M.readCache(dataDir)
  local raw = noctalia.readFile(cachePath(dataDir))
  if not raw then
    return nil
  end
  return (M.index(noctalia.json.decode(raw)))
end

function M.isStale(dataDir)
  local info = noctalia.fileInfo(cachePath(dataDir))
  return not info or os.time() - info.mtime > M.maxAgeSeconds
end

function M.fetch(dataDir, cb)
  local started = noctalia.http({ url = M.url }, function(response)
    if not response.ok or response.status ~= 200 then
      cb(nil, "HTTP " .. tostring(response.status))
      return
    end
    local cat, err = M.index(noctalia.json.decode(response.body))
    if not cat then
      cb(nil, err)
      return
    end
    noctalia.writeFile(cachePath(dataDir), response.body)
    cb(cat)
  end)
  if not started then
    cb(nil, noctalia.tr("error.request"))
  end
end

return M
