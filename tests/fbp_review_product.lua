-- Real editor command, compose buffer, ACP executable, streamed output,
-- tool projection, and a durable replay from a fresh ACP process.
local frontend = require("phenix_nvim")
local runtime = require("phenix_nvim.runtime")
local sidebar = require("phenix_nvim.sidebar")
local compose = require("phenix_nvim.compose.buffer")
local transcript = require("phenix_nvim.transcript.model")
local function wait(label, predicate)
  assert(vim.wait(15000, predicate, 15), label .. ": " .. vim.inspect(runtime.status()))
end
local config = require("phenix_nvim.config")
local expected_argv, state_root
if vim.env.PHENIX_FBP_TEST_BIN then
  state_root = assert(vim.env.PHENIX_FBP_REVIEW_STATE)
  expected_argv = { vim.env.PHENIX_FBP_TEST_BIN, "run", "--frontend", "acp",
    "--profile", "local", "--provider", "fake", "--session-root", state_root }
  frontend.setup({ command = expected_argv[1], args = vim.list_slice(expected_argv, 2) })
else
  -- Do not call setup here: installed :Phenix must honor its packaged
  -- executable directly, including on fresh-process replay.
  local launcher = config.get().command
  assert(launcher:match("/bin/phenix%-fbp%-review%-acp$"))
  expected_argv = { launcher }
  state_root = vim.env.PHENIX_FBP_REVIEW_STATE
    or vim.fs.joinpath(assert(vim.env.XDG_STATE_HOME), "phenix", "fbp-review")
end
assert(vim.fn.executable(expected_argv[1]) == 1, "preview launcher must be executable")
assert(runtime.p1_active(), "the packaged command must select the ACP runtime without setup")
local starts, start_job = {}, vim.fn.jobstart
vim.fn.jobstart = function(argv, opts)
  table.insert(starts, { argv = vim.deepcopy(argv), cwd = opts.cwd })
  return start_job(argv, opts)
end
assert(vim.fn.exists(":Phenix") == 2, "missing installed editor command")
vim.cmd("Phenix new")
local surface
wait("compose window not ready", function()
  surface = sidebar.current_surface()
  return surface and surface.compose
end)
local buffer = compose.ensure(surface.compose)
local first, second = "Hello from Neovim.", "A second turn."
local function projection()
  local id = surface.session_id
  local session = id and runtime.session_state().sessions[id]
  return session and transcript.rebuild(session)
end
local function seen(prompt)
  local rendered = projection()
  if not rendered then return false end
  local users, response, tools = 0, false, 0
  for _, key in ipairs(rendered.order) do
    local node = rendered.nodes[key]
    if node.role == "user" and node.text == prompt then users = users + 1 end
    if node.role == "assistant" and node.text == "fake: " .. prompt .. prompt then response = true end
    if node.kind == "tool" then tools = tools + 1 end
  end
  return users == 1 and response and tools >= (prompt == second and 2 or 1)
end
for _, prompt in ipairs({ first, second }) do
  sidebar.focus_compose(surface)
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { prompt })
  vim.cmd("Phenix send")
  wait("missing frontend transcript or tool output", function() return seen(prompt) end)
  wait("compose did not clear", function()
    return vim.deep_equal(vim.api.nvim_buf_get_lines(buffer, 0, -1, false), { "" })
  end)
end
local id = assert(surface.session_id)
frontend.disconnect()
local original_select = vim.ui.select
local picked = false
vim.ui.select = function(items, opts, cb)
  assert(opts.prompt == "Phenix sessions" and #items == 1 and items[1] == "session 1")
  picked = true
  cb(items[1])
end
vim.cmd("Phenix session load")
wait("could not restore both turns without duplicating a user prompt", function()
  surface = sidebar.current_surface() or surface
  return picked and surface.session_id == id and seen(first) and seen(second)
end)
vim.ui.select = original_select
vim.fn.jobstart = start_job
local expected_start = { argv = expected_argv, cwd = vim.fn.getcwd() }
assert(vim.deep_equal(starts, { expected_start, expected_start }),
  "new and resume must launch only the exact preview argv in the project: " .. vim.inspect(starts))
local journal = vim.fs.joinpath(state_root, id, "conversation.sqlite")
assert((vim.uv.fs_stat(journal) or {}).type == "file", "missing isolated preview journal: " .. journal)
if vim.env.PHENIX_BASIC_SQLITE_PATH then
  assert(not vim.uv.fs_stat(vim.env.PHENIX_BASIC_SQLITE_PATH), "preview wrote into Basic state")
end
if vim.env.PHENIX_FBP_TEST_SCREEN then
  local lines = {}
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local visible = vim.api.nvim_win_get_buf(win)
    vim.list_extend(lines, vim.api.nvim_buf_get_lines(visible, 0, -1, false))
  end
  assert(vim.fn.writefile(lines, vim.env.PHENIX_FBP_TEST_SCREEN) == 0)
end
frontend.disconnect()
print("Phenix FBP preview: editor commands, tool output, two turns and durable reload passed")
