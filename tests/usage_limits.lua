-- Usage limits from the ACP answer to the window bar.
vim.env.TZ = "UTC"
local META = "io.github.matthis-k.phenix-ai/"
local handlers, process, asked = {}, nil, 0
local offer = { anonymous = true, provider_id = "claude-code", connection_id = "local",
  protocol_id = "claude-code", model_id = "sonnet" }
vim.fn.jobstart = function(_, options) process = options; return 21 end
vim.fn.jobstop = function() return 1 end
vim.fn.chansend = function(_, raw)
  local message = vim.json.decode(raw)
  local answer = message.id and handlers[message.method]
  if answer then
    local result, failure = answer(message.params)
    vim.schedule(function()
      process.on_stdout(21, { vim.json.encode({ jsonrpc = "2.0", id = message.id,
        result = result, error = failure }), "" })
    end)
  end
  return #raw
end
local reported, report = true, {}
handlers.initialize = function()
  local meta = {}
  meta[META .. "modelSelection"], meta[META .. "modelSwitch"] = true, true
  meta[META .. "usageReports"], meta[META .. "anonymousModels"] = reported, { offer }
  return { protocolVersion = 1, agentCapabilities = { loadSession = true, _meta = meta } }
end
handlers["_phenix/credentials/capabilities"] = function() return { profiles = {} } end
handlers["_phenix/providers/list"] = function() return { revision = 1, providers = {} } end
handlers["session/new"] = function() return { sessionId = "s-1" } end
handlers["_phenix/session/usage"] = function(params)
  assert(params.session_id == "s-1")
  asked = asked + 1
  return report
end

local source = debug.getinfo(1, "S").source:sub(2)
local tree = dofile(vim.fs.joinpath(vim.fs.dirname(source), "tree_driver.lua"))
local runtime = require("phenix_nvim.runtime")
local usage = require("phenix_nvim.usage")
local notice
vim.notify = function(message) notice = message end
vim.o.columns = 200
vim.cmd("runtime plugin/phenix.lua")
require("phenix_nvim").setup({ command = "fake" })

local now = os.time()
local function percent(label, remaining, seconds, model)
  return { id = label, label = label, scope = "subscription", unit = "percent", limit = 100,
    remaining = remaining, resets_at = seconds and now + seconds or vim.NIL, model = model or vim.NIL }
end
local function transcript() return require("phenix_nvim.sidebar").current_surface().transcript_win end
local function bar()
  local win = transcript()
  return vim.api.nvim_eval_statusline(vim.wo[win].winbar, { winid = win, use_winbar = true }).str
end
local function shows(text)
  assert(vim.wait(1000, function() return bar():find(text, 1, true) end, 5), text .. " in " .. bar())
end
local function start(value)
  runtime.disconnect()
  report, asked = value, 0
  vim.cmd("Phenix session new")
  assert(vim.wait(1000, function() return runtime.status().connection == "ready" end, 5))
  vim.cmd("Phenix model")
  assert(vim.wait(1000, tree.open, 5))
  tree.pick("Claude Code", "sonnet")
  shows("sonnet")
end
local function resize(width)
  vim.api.nvim_win_set_width(transcript(), width)
  require("phenix_nvim.winbar").refresh()
  return bar()
end

-- The limit that this model reaches first, before any prompt.
start({ reported = true, observed_at = now, windows = {
  percent("5h", 66, 3600), percent("week", 40, 86400 * 2), percent("Opus week", 0, 86400, "Opus"),
  { label = "broken" },
} })
shows("40% left")
resize(100)
shows("week 40% left · resets " .. os.date("%a %H:%M", now + 86400 * 2))
assert(asked == 1)
-- Less room: first without "settled", then shorter, then not at all.
assert(resize(120):find("settled", 1, true) and bar():find("resets", 1, true), bar())
assert(not resize(78):find("settled", 1, true) and bar():find("resets", 1, true), bar())
assert(not resize(60):find("resets", 1, true) and bar():find("40% left", 1, true), bar())
assert(not resize(35):find("left", 1, true) and bar():find("sonnet", 1, true), bar())
vim.cmd("Phenix usage")
assert(vim.wait(1000, function() return notice and notice:find("Opus week: limit reached", 1, true) end))
assert(notice:find("5h: 66% left", 1, true) and notice:find("As of", 1, true), notice)
assert(not notice:find("broken", 1, true))

-- After a turn the numbers are read again, but not more than once a minute.
handlers["session/prompt"] = function() return { stopReason = "end_turn" } end
local function prompt()
  local done
  runtime.prompt("s-1", { { kind = "text", text = "hi" } }, function() done = true end)
  assert(vim.wait(1000, function() return done end, 5))
end
local before = asked
prompt()
vim.wait(50)
assert(asked == before)

-- A refused prompt without numbers is not given a reset time. An answer clears it.
start({ reported = false, observed_at = vim.NIL, windows = {} })
vim.wait(50)
assert(not bar():find("left", 1, true) and not bar():find("limit", 1, true), bar())
handlers["session/prompt"] = function()
  return nil, { code = -32603, message = "Internal error", data = { usage_limit = true,
    format = "phenix.basic.error.v1", code = "ModelFailed", message = "A limit" } }
end
prompt()
shows("usage limit reached")
assert(not bar():find("reset", 1, true))
vim.cmd("Phenix usage")
assert(vim.wait(1000, function() return notice:find("does not report usage limits", 1, true) end), notice)
handlers["session/prompt"] = function() return { stopReason = "end_turn" } end
prompt()
assert(not bar():find("limit", 1, true), bar())

-- An older host is never asked.
reported = nil
start({})
prompt()
assert(asked == 0)

-- Wording from long to short.
local function summary(windows, model)
  for _, window in ipairs(windows) do
    if window.model == vim.NIL then window.model = nil end
  end
  local group, texts, urgent = usage.summary({ windows = windows }, model, now)
  return group, texts, urgent == true
end
local soon = os.date("%H:%M", now + 60)
if os.date("%F", now) ~= os.date("%F", now + 60) then soon = os.date("%a %H:%M", now + 60) end
local group, texts, urgent = summary({ percent("5h", 0, 60), percent("week", 50, 600) })
assert(group == "DiagnosticError" and urgent)
assert(vim.deep_equal(texts, { "5h limit reached · resets " .. soon, "limit until " .. soon }))
-- Two reached limits: the later reset decides.
_, texts = summary({ percent("week", 0, 86400 * 9), percent("5h", 0, 60) })
assert(texts[2] == "limit until " .. os.date("%d %b", now + 86400 * 9), texts[2])
group, texts, urgent = summary({ percent("5h", 20, 60) })
assert(group == "DiagnosticWarn" and urgent and texts[3] == "20% left")
group, _, urgent = summary({ percent("5h", 21, 60) })
assert(group == "Comment" and not urgent)
-- A limit that was reset since the report is unknown, not still reached.
assert(summary({ percent("5h", 0, -60) }) == nil)
-- Limits of other models do not matter to this one.
assert(summary({ percent("Opus week", 0, 60, "Opus") }, "Claude Code / sonnet") == nil)
assert(summary({ percent("Opus week", 0, 60, "Opus") }, "Claude Code / opus") == "DiagnosticError")
_, texts = summary({ { label = "month", unit = "usd-cents", remaining = 1750 } })
assert(texts[1] == "month $17.50 left", texts[1])

-- A reached limit stays even in a narrow window.
reported = true
start({ reported = true, observed_at = now, windows = { percent("week", 0, 86400 * 2) } })
assert(resize(35):find("limit until", 1, true), bar())
runtime.disconnect()
print("Usage limits show next to the model")
vim.cmd("qa!")
