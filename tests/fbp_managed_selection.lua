-- The folder picker for managed conversations, driven with its own keys.
local source = debug.getinfo(1, "S").source:sub(2)
local tree = dofile(vim.fs.joinpath(vim.fs.dirname(source), "tree_driver.lua"))
local picker = require("phenix_nvim.managed_selection")

local function offer(provider, connection, model)
  return { anonymous = true, provider_id = provider, connection_id = connection,
    protocol_id = "responses", model_id = model }
end
local anonymous = {
  offer("claude-code", "local", "sonnet"), offer("claude-code", "local", "opus"),
  offer("unknown", "somewhere", "one"),
}
local calls, problems, held = {}, {}, nil
local client = {}
function client:credential_capabilities(cb)
  cb({ profiles = {
    { provider_id = "openai", connection_id = "chatgpt", profile_id = "p1", import = false },
    { provider_id = "openrouter", connection_id = "api", profile_id = "p2", import = true },
  } })
end
function client:list_providers(cb)
  cb({ providers = {
    { id = "openai", connections = { { id = "chatgpt", auth_methods = {
      { id = "browser", label = "Sign in with ChatGPT", kind = "OAuthAuthorizationCode" } } } } },
    { id = "openrouter", connections = { { id = "api", auth_methods = {
      { id = "api-key", label = "API key", kind = "ApiKey" } } } } },
  } })
end
function client:get_provider_models(provider, connection, options, cb)
  calls[#calls + 1] = provider .. ":" .. (options.cursor or "first")
  if problems[provider] then cb(nil, problems[provider]) return end
  if held then held[#held + 1] = cb return end
  local function model(id, label, selectable)
    return { id = id, label = label, connection_id = connection, protocol_id = "responses",
      selectable = selectable ~= false }
  end
  if not options.cursor then
    cb({ profile_id = options.profile_id, revision = 7, next_cursor = "7:1",
      models = { model("m-1", "Model One"), model("m-hidden", "Hidden", false) } })
  else
    cb({ profile_id = options.profile_id, revision = 7, models = { model("m-2", "Model Two") } })
  end
end

local result, failure, label, settled
local signed_in = {}
local function open(extra)
  result, failure, label, settled = nil, nil, nil, 0
  picker.choose(client, vim.tbl_extend("force", {
    anonymous = anonymous,
    authenticate = function(method, cb)
      signed_in[#signed_in + 1] = method
      problems[method.provider_id] = nil
      cb({ kind = "authenticated" }, nil)
    end,
  }, extra or {}), function(value, problem, name)
    result, failure, label, settled = value, problem, name, settled + 1
  end)
  assert(tree.open(), "picker must take focus")
end
local function text() return table.concat(tree.lines(), "\n") end
local function shows(needle) assert(text():find(needle, 1, true), needle .. " missing in\n" .. text()) end
local function hides(needle) assert(not text():find(needle, 1, true), needle .. " shown in\n" .. text()) end
local function origin() assert(not tree.open(), "focus must return to the editor") end

-- Folders in a stable order, unknown connections by identifier.
problems.openai = { provider_code = "AuthenticationRequired", message = "x" }
open()
assert(text():match("Ready to use.*Claude Code/.*OpenRouter/.*unknown / somewhere/.*Sign in to use.*ChatGPT/"),
  text())
-- The selection starts at a usable provider, and skips headings.
assert(vim.api.nvim_get_current_line():find("Claude Code", 1, true), vim.api.nvim_get_current_line())
for _ = 1, 9 do tree.press("j") end
assert(vim.api.nvim_get_current_line():find("ChatGPT", 1, true))
tree.press("k")
assert(vim.api.nvim_get_current_line():find("unknown", 1, true))
shows("not signed in")
shows("2 models")

-- Enter a folder, go back to the same row, cancel.
tree.enter("Claude Code/")
shows("sonnet")
hides("OpenRouter")
tree.press("h")
assert(vim.api.nvim_get_current_line():find("Claude Code", 1, true), "back must keep the row")
tree.press("q")
origin()
assert(settled == 1 and failure.kind == "cancelled")

-- A keyless offer is returned exactly.
open()
tree.pick("Claude Code", "opus")
origin()
assert(vim.deep_equal(result, anonymous[2]) and label == "Claude Code / opus" and settled == 1)

-- All pages of a catalog, without models that cannot be used. The second
-- picker reuses the first catalog; "r" reads it again.
open()
local before = #calls
tree.enter("OpenRouter/")
shows("Model Two")
hides("Hidden")
tree.press("r")
assert(#calls == before + 2, vim.inspect(calls))
tree.enter("Model Two")
assert(result.profile_id == "p2" and result.model_id == "m-2" and result.revision == 7
  and result.connection_id == "api" and not result.anonymous)

-- Signing in happens inside the folder and continues with its models.
open()
tree.enter("ChatGPT/")
shows("You are not signed in.")
tree.enter("Sign in with ChatGPT")
assert(signed_in[1].method_id == "browser" and signed_in[1].profile_id == nil)
shows("Model One")
tree.enter("Model One")
assert(result.provider_id == "openai" and label == "ChatGPT / Model One")

-- Problems are explained in the folder they belong to.
picker.forget(client)
for _, case in ipairs({
  { { reason = "HttpStatus", status = 403 }, "refused this account (HTTP 403)" },
  { { reason = "HttpStatus", status = 429 }, "usage limit" },
  { { reason = "Network" }, "could not be reached" },
  { { reason = "CredentialStore" }, "Unlock your keyring" },
  { { reason = "TokenRefresh" }, "could not be renewed" },
  { { message = "plain text" }, "plain text" },
}) do
  problems.openai = case[1]
  open()
  shows("not available")
  tree.enter("ChatGPT/")
  shows(case[2])
  shows("Sign in with ChatGPT")
  tree.press("q")
end
problems = {}

-- Late contents do not move the selection, and never revive a closed picker.
picker.forget(client)
held = {}
open()
shows("loading")
tree.press("j")
local line = vim.api.nvim_get_current_line()
for _, cb in ipairs(held) do cb({ profile_id = "p1", revision = 1, models = {} }) end
assert(vim.api.nvim_get_current_line():sub(1, 12) == line:sub(1, 12))
tree.press("q")
picker.forget(client)
held = {}
open()
tree.press("q")
for _, cb in ipairs(held) do cb(nil, { message = "late" }) end
assert(settled == 1)
held = nil

-- Changing a model starts in the folder of the present one and marks it.
open({ continues = true, current = anonymous[2] })
shows("✓ opus")
assert(vim.api.nvim_get_current_line():find("opus", 1, true))
hides("ChatGPT")
tree.enter("sonnet")
assert(result.model_id == "sonnet")

-- Filtering at the top searches inside folders. Escape clears it.
picker.forget(client)
open()
tree.press("/")
assert(vim.bo.filetype == "phenix-tree-filter")
vim.api.nvim_buf_set_lines(0, 0, -1, false, { "router two" })
vim.api.nvim_exec_autocmds("TextChanged", { buffer = 0 })
local list = vim.fn.bufnr("%") - 1
for _, win in ipairs(vim.api.nvim_list_wins()) do
  local buffer = vim.api.nvim_win_get_buf(win)
  if vim.bo[buffer].filetype == "phenix-tree" then list = buffer end
end
assert(vim.deep_equal(vim.tbl_map(vim.trim, vim.api.nvim_buf_get_lines(list, 0, -1, false)),
  { "OpenRouter/Model Two   m-2" }), vim.inspect(vim.api.nvim_buf_get_lines(list, 0, -1, false)))
tree.press("<Esc>")
assert(tree.open())
shows("Claude Code/")
tree.press("/")
vim.api.nvim_buf_set_lines(0, 0, -1, false, { "sonnet" })
vim.api.nvim_exec_autocmds("TextChanged", { buffer = 0 })
tree.press("<CR>")
origin()
assert(result.model_id == "sonnet" and settled == 1)

-- Closing the window in any other way is a cancellation.
open()
vim.api.nvim_win_close(0, true)
assert(settled == 1 and failure.kind == "cancelled")
print("Managed folder picker passes")
