-- Words for how much of its limits an account has left. The provider reports
-- the numbers; an unknown one is never estimated.
local M = {}

-- Share left below which a limit gets attention.
local LOW = 0.2

---@class phenix.UsageWindow
---@field label string
---@field model? string applies only to models whose name contains this
---@field unit string
---@field limit? integer
---@field remaining? integer
---@field resets_at? integer Unix seconds

---@class phenix.Usage
---@field reported? boolean whether the provider reports usage; nil if not asked yet
---@field observed_at? integer
---@field windows phenix.UsageWindow[]
---@field refused? boolean the last prompt failed because of a usage limit

local function reset_text(time, now)
  if os.date("%F", time) == os.date("%F", now) then return os.date("%H:%M", time) end
  return os.date(time - now < 6 * 86400 and "%a %H:%M" or "%d %b", time)
end

local function share(window)
  if window.remaining == 0 then return 0 end
  if window.limit and window.limit > 0 then return window.remaining / window.limit end
  return math.huge
end

local function amount(window, value)
  if window.unit == "usd-cents" then return string.format("$%.2f", value / 100) end
  if window.unit == "percent" then return value .. "%" end
  return value .. " " .. window.unit
end

local function left(window)
  local part = share(window)
  if part == math.huge then return amount(window, window.remaining) .. " left" end
  return math.max(1, math.floor(part * 100)) .. "% left"
end

-- After a reset the reported amount is out of date, and the new one unknown.
local function known(window, now)
  return window.remaining ~= nil and (window.resets_at == nil or window.resets_at > now)
end

local function applies(window, model)
  return window.model == nil
    or (model or ""):lower():find(window.model:lower(), 1, true) ~= nil
end

-- The limit that stops this model first. If several are reached, the one that
-- lasts longest.
local function tightest(usage, model, now)
  local found
  for _, window in ipairs(usage.windows) do
    if known(window, now) and applies(window, model) then
      if not found or share(window) < share(found)
        or (share(window) == share(found)
          and (window.resets_at or math.huge) > (found.resets_at or math.huge))
      then
        found = window
      end
    end
  end
  return found
end

---@param usage? phenix.Usage
---@return string? group highlight group, or nil if nothing is known
---@return string[] texts the same fact from long to short
---@return boolean? urgent whether it must be shown even without room
function M.summary(usage, model, now)
  if not usage then return nil, {} end
  local window = tightest(usage, model, now)
  local reached = window and share(window) == 0
  if usage.refused and not reached then
    return "DiagnosticError", { "usage limit reached", "limit reached" }, true
  end
  if not window then return nil, {} end
  local reset = window.resets_at and reset_text(window.resets_at, now)
  if reached then
    local texts = { window.label .. " limit reached", "limit reached" }
    if reset then
      texts = { texts[1] .. " · resets " .. reset, "limit until " .. reset }
    end
    return "DiagnosticError", texts, true
  end
  local short = window.label .. " " .. left(window)
  local texts = { short, left(window) }
  if reset then table.insert(texts, 1, short .. " · resets " .. reset) end
  local low = share(window) <= LOW
  return low and "DiagnosticWarn" or "Comment", texts, low
end

---@return string[] lines every limit of the account
function M.lines(usage, model, now)
  local name = (model or ""):match("^(.-) / ") or "This provider"
  local lines = {}
  if usage and usage.refused then
    lines[1] = "The last prompt was refused because of a usage limit"
  end
  if not usage or usage.reported == nil then
    lines[#lines + 1] = "Usage limits are not known"
  elseif not usage.reported then
    lines[#lines + 1] = name .. " does not report usage limits to Phenix"
  elseif #usage.windows == 0 then
    lines[#lines + 1] = name .. " reports no usage limits for this account"
  end
  for _, window in ipairs(usage and usage.windows or {}) do
    local text = window.label .. ": "
    if not known(window, now) then
      text = text .. "not known"
    else
      text = text .. (window.remaining == 0 and "limit reached" or left(window))
      if window.unit ~= "percent" and window.limit then
        text = text .. " (" .. amount(window, window.remaining) .. " of "
          .. amount(window, window.limit) .. ")"
      end
      if window.resets_at then text = text .. ", resets " .. reset_text(window.resets_at, now) end
    end
    lines[#lines + 1] = text
  end
  if #lines > 0 and usage and usage.observed_at and #usage.windows > 0 then
    lines[#lines + 1] = "As of " .. reset_text(usage.observed_at, now)
  end
  return lines
end

return M
