-- P1 implementation of the existing Neovim runtime interface.
-- State is a projection of ACP journal updates, never an agent state store.
local Client = require("phenix_client")
local ACP = require("phenix_client.acp")
local Config = require("phenix_nvim.config")
local Transcript = require("phenix_client.transcript")
local auth_ui = require("phenix_nvim.ui.auth")

local M = {}
local state = {
  connection = "disconnected",
  client = nil,
  error = nil,
  active = nil,
  known = {},
  turns = {},
  permissions = {},
  -- Monotone local intent sequence: late session/new or session/load results
  -- may be observed but cannot replace a newer user-selected active session.
  active_revision = 0,
  replay_revision = {},
  -- What this editor chose or was told per session: { label, selection? }.
  models = {},
  running = {},
  -- Per session: phenix.Usage of its account, plus when to ask again.
  usage = {},
  listeners = {},
  projection = Transcript.new(),
  pending = {},
  waiting = {},
}

local function dismiss_permission(id)
  local entry = state.permissions[id]
  state.permissions[id] = nil
  if entry and entry.dialog and entry.dialog.close then entry.dialog.close() end
end

local function dismiss_session(session)
  for id, entry in pairs(state.permissions) do
    if not session or entry.session == session then dismiss_permission(id) end
  end
end

local function emit(kind, value)
  local callbacks = {}
  for _, fn in ipairs(state.listeners) do callbacks[#callbacks + 1] = fn end
  for _, fn in ipairs(callbacks) do
    local ok, err = pcall(fn, kind, value)
    if not ok then vim.schedule(function() vim.notify(tostring(err), vim.log.levels.ERROR) end) end
  end
end

local function unavailable(feature, callback)
  local err = { kind = "unsupported", message = "P1 does not expose " .. feature }
  if callback then callback(nil, err) end
end

local function flush_waiters(value, err)
  local waiting = state.waiting
  state.waiting = {}
  for _, fn in ipairs(waiting) do fn(value, err) end
end

-- Each asynchronous operation belongs to the client generation that
-- admitted it. A late reply from a retired connection must not mutate the
-- projection, active session or the new connection's visible state.
local function current_client(client)
  return state.client == client and state.connection == "ready"
end

local function retired_reply(client, callback)
  if current_client(client) then return false end
  if callback then
    callback(nil, { kind = "disconnected", message = "Phenix connection changed before the operation completed" })
  end
  return true
end

local function connected(callback)
  if state.connection == "ready" and state.client then
    callback(state.client)
  else
    M.connect(function(_, err)
      if err then
        callback(nil, err)
      else
        callback(state.client)
      end
    end)
  end
end

local function resolved_config()
  -- Packaged commands are usable before explicit frontend setup. Use the
  -- same installed defaults as setup rather than an independent PATH fallback.
  return state.config or Config.get()
end

function M.active()
  return resolved_config().backend == "p1"
end

function M.configure(config)
  state.config = config
end

function M.on_event(callback)
  state.listeners[#state.listeners + 1] = callback
  return function()
    for i, fn in ipairs(state.listeners) do
      if fn == callback then table.remove(state.listeners, i); return end
    end
  end
end

function M.connect(callback)
  if state.connection == "ready" then
    if callback then callback(state.client, nil) end
    return
  end
  if state.connection == "failed" then
    -- Retire only callbacks from the failed generation. A retry callback
    -- belongs to the replacement connection, never to the old waiters.
    M.disconnect()
  end
  if callback then state.waiting[#state.waiting + 1] = callback end
  if state.connection == "connecting" then return end
  state.connection = "connecting"
  state.error = nil
  emit("status", M.status())
  local config = resolved_config()
  local client = Client.new(ACP.new({
    command = config.command,
    args = config.args or {},
    cwd = vim.fn.getcwd(),
  }))
  state.client = client
  client:on("connection.failed", function(event)
    if state.client ~= client then return end
    state.connection = "failed"
    dismiss_session()
    state.error = event.error or { kind = "transport", message = "Phenix disconnected" }
    emit("status", M.status())
  end)
  client:on("permission.cancelled", function(event)
    if state.client == client then dismiss_permission(event.request_id) end
  end)
  client:on("permission.requested", function(event)
    if state.client ~= client then return end
    -- Neovim owns the dialog; the ACP response is restricted to the
    -- request and choices supplied by Phenix.
    local entry = { session = event.session_id }
    state.permissions[event.request_id] = entry
    vim.schedule(function()
      if state.client ~= client or state.permissions[event.request_id] ~= entry then return end
      local function respond(option_id)
        if state.client ~= client or state.permissions[event.request_id] ~= entry then return end
        state.permissions[event.request_id] = nil
        client:respond_permission(event.request_id, option_id, function(_, err)
          if err and err.kind ~= "not_found" then
            vim.notify(err.message or tostring(err), vim.log.levels.ERROR)
          end
        end)
      end
      local ok, dialog = pcall(require("phenix_nvim.interaction").acp_permission, event, respond)
      if not ok then respond(nil)
      elseif type(dialog) == "table" then entry.dialog = dialog end
    end)
  end)
  client:on("models.changed", function(event)
    if state.client ~= client then return end
    -- A catalog update is runtime state, not a locally accepted selection.
    -- Pass revocations through even when the affected session is not active.
    emit("models", {
      session_id = event.session_id,
      catalog = event.catalog and vim.deepcopy(event.catalog) or nil,
    })
    if event.session_id == state.active then emit("status", M.status()) end
  end)
  client:on("session.updated", function(event)
    if state.client ~= client then return end
    if state.projection:apply(event) then
      emit("sessions", state.projection:session_state())
      emit("status", M.status())
    end
  end)
  client:start(function(_, err)
    if state.client ~= client then return end
    if err then
      state.error = err
      state.connection = "failed"
      state.client = nil
      client:close()
      flush_waiters(nil, err)
    else
      state.connection = "ready"
      flush_waiters(client, nil)
    end
    emit("status", M.status())
  end)
end

function M.disconnect()
  local client = state.client
  state.client = nil
  state.connection = "disconnected"
  state.error = nil
  state.active = nil
  state.active_revision = state.active_revision + 1
  state.known = {}
  state.turns = {}
  state.models = {}
  state.running = {}
  state.usage = {}
  dismiss_session()
  state.replay_revision = {}
  state.projection = Transcript.new()
  if client then client:close() end
  flush_waiters(nil, { kind = "disconnected", message = "Phenix connection closed" })
  emit("sessions", state.projection:session_state())
  emit("status", M.status())
end

local USAGE_INTERVAL = 60

-- Ask after `delay` seconds how much the session's account has left. A later
-- call replaces a waiting one. Usage is information only: a failure keeps the
-- last report and never interrupts the user.
local function refresh_usage(client, session_id, delay)
  local management = (client:capabilities() or {}).management or {}
  if management.usage_reports ~= true then return end
  local entry = state.usage[session_id] or { windows = {} }
  state.usage[session_id] = entry
  entry.request = (entry.request or 0) + 1
  local request = entry.request
  local function current()
    return state.client == client and state.usage[session_id] == entry
      and entry.request == request
  end
  local function ask()
    if not current() then return end
    entry.asked_at = os.time()
    client:session_usage(session_id, function(report)
      if not current() then return end
      if report then
        entry.reported, entry.observed_at = report.reported, report.observed_at
        entry.windows = report.windows
      end
      emit("status", M.status())
      -- The numbers change by themselves only at a reset.
      local now, reset = os.time(), nil
      for _, window in ipairs(entry.windows) do
        if window.resets_at and window.resets_at > now then
          reset = math.min(reset or window.resets_at, window.resets_at)
        end
      end
      if reset and session_id == state.active then
        refresh_usage(client, session_id, reset - now + 5)
      end
    end)
  end
  if delay > 0 then vim.defer_fn(ask, delay * 1000) else ask() end
end

-- Reading usage can start a process, so do it at most once a minute.
local function refresh_usage_soon(client, session_id)
  local asked_at = (state.usage[session_id] or {}).asked_at
  refresh_usage(client, session_id,
    asked_at and math.max(0, asked_at + USAGE_INTERVAL - os.time()) or 0)
end

local function choose_managed(client, session_id, callback)
  local management = client:capabilities().management
  local model = session_id and state.models[session_id] or nil
  require("phenix_nvim.managed_selection").choose(client, {
    anonymous = management.anonymous_models, advanced = management.advanced,
    continues = session_id ~= nil, current = model and model.selection,
    authenticate = function(method, done)
      require("phenix_nvim.actions").authenticate_method(method, done)
    end,
  }, callback)
end

function M.new_session(callback)
  state.active_revision = state.active_revision + 1
  local revision = state.active_revision
  connected(function(client, err)
    if err then if callback then callback(nil, err) end; return end
    local function settled(result, problem)
      if retired_reply(client, callback) then return end
      if not problem and result then
        if revision == state.active_revision then state.active = result.session_id end
        state.known[result.session_id] = true
        emit("status", M.status())
        refresh_usage(client, result.session_id, 0)
      end
      if callback then callback(result, problem) end
    end
    local capabilities = client:capabilities() or {}
    if (capabilities.management or {}).managed_session_selection == true then
      choose_managed(client, nil, function(selection, problem, label)
        if retired_reply(client, callback) then return end
        if revision ~= state.active_revision then
          settled(nil, { kind = "superseded", message = "A newer session selection replaced this one" })
        elseif problem then
          settled(nil, problem)
        else
          client:new_selected_session(selection, function(result, failure)
            if failure then
              require("phenix_nvim.managed_selection").forget(client)
            elseif result then
              state.models[result.session_id] = { label = label, selection = selection }
            end
            settled(result, failure)
          end)
        end
      end)
    else
      client:new_session(settled)
    end
  end)
end

-- Stop presenting a session, for a chat that does not exist yet. Returns false
-- if this host creates sessions without a choice.
function M.leave_session(callback)
  connected(function(client, err)
    if err then callback(nil, err); return end
    if ((client:capabilities() or {}).management or {}).managed_session_selection ~= true then
      callback(false, nil)
      return
    end
    state.active_revision = state.active_revision + 1
    state.active = nil
    emit("status", M.status())
    callback(true, nil)
  end)
end

-- Phenix replays the journal of a loaded session, so the previous
-- presentation is discarded first and restored if the load fails.
local function reload(client, session_id, revision, load, callback)
  local previous = state.projection:session(session_id)
  state.replay_revision[session_id] = (state.replay_revision[session_id] or 0) + 1
  local replay_revision = state.replay_revision[session_id]
  state.projection:clear(session_id)
  load(function(result, problem)
    if retired_reply(client, callback) then return end
    if state.replay_revision[session_id] ~= replay_revision then
      if callback then callback(nil, {
        kind = "superseded", message = "A newer replay replaced this session load",
      }) end
      return
    end
    if problem then
      -- Only the latest load may restore a failed replay's projection.
      state.projection:restore(session_id, previous)
    else
      if revision == state.active_revision then state.active = session_id end
      state.known[session_id] = true
      state.turns[session_id] = nil
      -- Another model can belong to another account.
      state.usage[session_id] = nil
      refresh_usage(client, session_id, 0)
    end
    emit("sessions", state.projection:session_state())
    emit("status", M.status())
    if callback then callback(result, problem) end
  end)
end

function M.resume_session(session_id, callback)
  state.active_revision = state.active_revision + 1
  local revision = state.active_revision
  connected(function(client, err)
    if err then if callback then callback(nil, err) end; return end
    reload(client, session_id, revision, function(done)
      client:load_session(session_id, done)
    end, callback)
  end)
end

-- Keep the conversation and answer its next prompts with another model.
local function switch_model(client, session_id, callback)
  local function finish(value, problem)
    if callback then callback(value, problem) end
  end
  local function busy()
    if not state.running[session_id] then return false end
    finish(nil, { kind = "busy",
      message = "Wait for the answer, or stop it with :Phenix cancel, before changing the model" })
    return true
  end
  if busy() then return end
  choose_managed(client, session_id, function(selection, problem, label)
    if retired_reply(client, callback) then return end
    if problem then finish(nil, problem); return end
    if busy() then return end
    reload(client, session_id, state.active_revision, function(done)
      client:switch_session(session_id, selection, function(result, failure)
        if failure then
          require("phenix_nvim.managed_selection").forget(client)
        else
          state.models[session_id] = { label = label, selection = selection }
        end
        done(result, failure)
      end)
    end, function(value, failure)
      finish(value and { selected = label }, failure)
    end)
  end)
end

function M.activate_session(session_id, callback)
  if session_id == nil then
    state.active_revision = state.active_revision + 1
    state.active = nil
    emit("status", M.status())
    if callback then callback(nil, nil) end
  elseif state.known[session_id] then
    state.active_revision = state.active_revision + 1
    state.active = session_id
    emit("status", M.status())
    if state.client then refresh_usage_soon(state.client, session_id) end
    if callback then callback(state.projection:session(session_id), nil) end
  else
    M.resume_session(session_id, callback)
  end
end

function M.list_sessions(callback)
  connected(function(client, err)
    if err then callback(nil, err); return end
    local capabilities = client:capabilities() or {}
    local sessions = {}
    if (capabilities.session_operations or {}).list ~= true then
      -- Older hosts only expose IDs seen on this connection.
      for id in pairs(state.known) do
        sessions[#sessions + 1] = { session_id = id, title = id }
      end
      table.sort(sessions, function(a, b) return a.session_id < b.session_id end)
      callback({ sessions = sessions, partial = true }, nil)
      return
    end
    local cursors, ids = {}, {}
    local function page(cursor)
      client:list_sessions(cursor, function(value, failure)
        if retired_reply(client, callback) then return end
        if failure then callback(nil, failure); return end
        for _, item in ipairs(value.sessions) do
          if ids[item.session_id] then
            callback(nil, { kind = "protocol", message = "Repeated session ID" }); return
          end
          ids[item.session_id] = true
          if not state.models[item.session_id] and type(item.title) == "string" then
            local label = item.title:match("^(.+)  %(")
            if label then state.models[item.session_id] = { label = label } end
          end
          sessions[#sessions + 1] = item
        end
        if not value.next_cursor then
          callback({ sessions = sessions, partial = false }, nil)
        elseif cursors[value.next_cursor] then
          callback(nil, { kind = "protocol", message = "Repeated session cursor" })
        else
          cursors[value.next_cursor] = true
          page(value.next_cursor)
        end
      end)
    end
    page(nil)
  end)
end

function M.close_session(_, callback)
  unavailable("session close", callback)
end

function M.active_session()
  return state.active
end

function M.active_session_object()
  return nil
end

local function blocks(segments)
  local result = {}
  for _, item in ipairs(segments or {}) do
    if item.kind == "text" and type(item.text) == "string" then
      result[#result + 1] = { type = "text", text = item.text }
    elseif item.kind == "resource" and type(item.source) == "table"
      and type(item.source.uri) == "string"
    then
      result[#result + 1] = {
        type = "resource_link",
        name = item.source.label or item.source.name or item.source.uri,
        uri = item.source.uri,
      }
      if type(item.snapshot) == "string" and item.snapshot ~= "" then
        result[#result + 1] = { type = "text", text = item.snapshot }
      end
    else
      return nil, { kind = "unsupported",
        message = "P1 supports only text and resource-link inputs" }
    end
  end
  return result
end

function M.prompt(session_id, segments, callback)
  if type(session_id) ~= "string" or not state.known[session_id] then
    if callback then callback(nil, { kind = "not_found", message = "Unknown P1 session" }) end
    return
  end
  local content, err = blocks(segments)
  if err then if callback then callback(nil, err) end; return end
  if #content == 0 then
    if callback then callback(nil, { kind = "invalid_input", message = "Empty prompt" }) end
    return
  end
  connected(function(client, problem)
    if problem then if callback then callback(nil, problem) end; return end
    local before = state.projection:sequence(session_id)
    local revision = state.replay_revision[session_id]
    state.running[session_id] = true
    emit("status", M.status())
    client:send_content(session_id, content, function(result, send_error)
      if retired_reply(client, callback) then return end
      state.running[session_id] = nil
      local refused = send_error ~= nil and send_error.usage_limit == true
      if refused or (result and result.stop_reason == "end_turn") then
        state.usage[session_id] = state.usage[session_id] or { windows = {} }
        state.usage[session_id].refused = refused
      end
      emit("status", M.status())
      if send_error then
        refresh_usage(client, session_id, 0)
      else
        refresh_usage_soon(client, session_id)
      end
      dismiss_session(session_id)
      if state.replay_revision[session_id] == revision and result and result.stop_reason == "end_turn" then
        state.turns[session_id] = vim.deepcopy(result.turn)
      end
      local notice
      if send_error then
        notice = send_error.provider_code == "Unavailable" and "Provider unavailable. Turn interrupted."
          or "Turn failed."
      elseif result and result.stop_reason == "cancelled" then
        notice = "Turn cancelled."
      end
      if notice and state.replay_revision[session_id] == revision
        and state.projection:interrupt(session_id, before, notice) then
        emit("sessions", state.projection:session_state())
      end
      if callback then callback(result, send_error) end
    end)
  end)
end

function M.cancel_active()
  if not state.active or not state.client then return end
  dismiss_session(state.active)
  state.client:cancel(state.active, function(_, err)
    if err then vim.notify(err.message or tostring(err), vim.log.levels.ERROR) end
  end)
end

-- A managed host binds one account and model to a conversation when it is
-- created. There, choosing a model means creating a conversation, which the
-- editor owns because it must bind the result to a window.
function M.choose_model(callback)
  connected(function(client, err)
    if err then if callback then callback(nil, err) end; return end
    local management = (client:capabilities() or {}).management or {}
    local fixed = management.managed_session_selection == true and not management.models
    if not state.active then
      if callback then callback(nil, fixed and {
        kind = "session_required",
        message = "Choosing a model starts a new Phenix session",
      } or {
        kind = "not_found",
        message = "Create a Phenix session with :Phenix session new before choosing a model",
      }) end
      return
    end
    if fixed and management.session_model_switch == true then
      switch_model(client, state.active, callback)
      return
    end
    if fixed then
      if callback then callback(nil, {
        kind = "unsupported",
        message = "This conversation keeps its model. Use :Phenix session new to start one with another model",
      }) end
      return
    end
    require("phenix_client.nvim").choose_model(client, state.active, function(value, problem)
      if retired_reply(client, callback) then return end
      if callback then callback(value, problem) end
    end, auth_ui.select)
  end)
end

-- Introspect only capabilities advertised by the connected runtime.
-- This is display data; authorization is still checked on each operation.
function M.capabilities(callback)
  connected(function(client, err)
    if err then if callback then callback(nil, err) end; return end
    local offered = client:capabilities() or {}
    local view = {
      backend = "p1",
      transport = "acp-v1",
      harness = (offered.management or {}).advanced and "advanced" or nil,
      last_turn = vim.deepcopy(state.turns[state.active]),
      session_id = state.active,
      session_operations = vim.deepcopy(offered.session_operations or {}),
      management = vim.deepcopy(offered.management or {}),
    }
    if state.active == nil or not view.management.models then
      if callback then callback(view, nil) end
      return
    end
    client:list_models(state.active, function(catalog, failure)
      if retired_reply(client, callback) then return end
      if not failure and catalog then
        view.selected_model = catalog.selected
        view.models = vim.deepcopy(catalog.models)
      else
        view.model_catalog_error = failure
      end
      if callback then callback(view, nil) end
    end)
  end)
end

-- Report the limits of the active session's account, asking again first.
function M.usage(callback)
  connected(function(client, err)
    if err then callback(nil, err); return end
    local id = state.active
    local function report()
      local status = M.status(id)
      callback({ usage = status.usage, model_name = status.model_name,
        last_turn = vim.deepcopy(state.turns[id]) }, nil)
    end
    local management = (client:capabilities() or {}).management or {}
    if not id or management.usage_reports ~= true then report(); return end
    client:session_usage(id, function(value)
      if retired_reply(client, callback) then return end
      local entry = state.usage[id]
      if value and entry then
        entry.reported, entry.observed_at = value.reported, value.observed_at
        entry.windows = value.windows
        emit("status", M.status())
      end
      report()
    end)
  end)
end

function M.list_selections(callback)
  -- ACP model menus belong to one existing session. In particular the
  -- provider-first auth picker must not submit a nil session ID while the
  -- user is still onboarding an authorized credential profile.
  if not state.active then
    if callback then callback(nil, {
      kind = "not_found",
      message = "Create a Phenix session with :Phenix session new before choosing a model",
    }) end
    return
  end
  connected(function(client, err)
    if err then if callback then callback(nil, err) end; return end
    client:list_models(state.active, function(catalog, problem)
      if retired_reply(client, callback) then return end
      if problem then if callback then callback(nil, problem) end; return end
      local available = {}
      for _, item in ipairs(catalog.models) do
        available[#available + 1] = {
          id = item.id, presentation = { kind = "model" },
          model = item.name, provider = item.provider, authorized = item.authorized,
        }
      end
      if callback then callback({ available = available, selected = catalog.selected }, nil) end
    end)
  end)
end

function M.select(_, callback)
  unavailable("model selection", callback)
end

-- Read-only provider registrations are runtime-authorized per request. They
-- cannot be used as proof of a credential, selectable model, or account grant.
function M.list_providers(callback)
  connected(function(client, err)
    if err then if callback then callback(nil, err) end; return end
    client:list_providers(function(page, problem)
      if retired_reply(client, callback) then return end
      if callback then callback(page, problem) end
    end)
  end)
end

-- A launcher may authorize multiple independent credential roots. These are
-- already-selected exact-resource grants, not capabilities created by ACP
-- account selectors. Keep the legacy one-account shape for older runtimes.
local function granted_accounts(capabilities)
  if type(capabilities) ~= "table" then return {} end
  if type(capabilities.profiles) == "table" then return capabilities.profiles end
  return { capabilities }
end

-- Provider registration is not authentication; combine the installed
-- catalog with the exact admitted credential identities. No provider is
-- inferred to be usable simply because its name is in the catalog.
function M.list_authentication_methods(callback)
  connected(function(client, err)
    if err then if callback then callback(nil, err) end; return end
    -- Declared methods are a read-only catalog. A provider must remain
    -- discoverable when credential capabilities are unavailable, malformed
    -- or denied; such responses never grant an API-key import identity.
    client:list_providers(function(page, problem)
      if retired_reply(client, callback) then return end
      if problem then if callback then callback(nil, problem) end; return end
      client:credential_capabilities(function(granted, denial)
        if retired_reply(client, callback) then return end
        -- A failed capability query is *no* API-key authority, not a failed
        -- provider catalog. OAuth still requires the separate begin grant.
        local accounts = denial and {} or granted_accounts(granted)
        local methods, seen = {}, {}
        for _, account in ipairs(accounts) do
          for _, provider in ipairs(page.providers or {}) do
            if (account.import == true or account.bind_environment == true)
              and provider.id == account.provider_id then
              for _, connection in ipairs(provider.connections or {}) do
                if connection.id == account.connection_id then
                  for _, method in ipairs(connection.auth_methods or {}) do
                    if string.lower(tostring(method.kind)) == "apikey" then
                      local key = provider.id .. "/" .. connection.id .. "/"
                        .. tostring(account.profile_id) .. "/" .. tostring(method.id)
                      if not seen[key] then
                        seen[key] = true
                        methods[#methods + 1] = {
                          provider_id = provider.id, provider_name = provider.label,
                          connection_id = connection.id, connection_name = connection.label,
                          method_id = method.id, label = method.label, kind = method.kind,
                          environment_variable = method.environment_variable,
                          profile_id = account.profile_id,
                          can_import = account.import == true,
                          -- Old ACP runtimes advertised only "import"; keep
                          -- their environment chooser until the new exact
                          -- operation flag is available.
                          can_bind_environment = account.bind_environment == true
                            or (account.bind_environment == nil and account.import == true),
                          authenticated = false, profiles = {},
                        }
                      end
                    end
                  end
                end
              end
            end
          end
        end
        -- OAuth methods are admitted by ProviderAuth::begin, never by
        -- API-key import grants. Registration only offers a method;
        -- clicking it must still pass the runtime's exact authority check.
        for _, provider in ipairs(page.providers or {}) do
          for _, connection in ipairs(provider.connections or {}) do
            for _, method in ipairs(connection.auth_methods or {}) do
              local kind = string.lower(tostring(method.kind))
              if kind == "oauthauthorizationcode" or kind == "oauthdevicecode" then
                local key = provider.id .. "/" .. connection.id .. "/" .. method.id
                if not seen[key] then
                  seen[key] = true
                  methods[#methods + 1] = {
                    provider_id = provider.id, provider_name = provider.label,
                    connection_id = connection.id, connection_name = connection.label,
                    method_id = method.id, label = method.label, kind = method.kind,
                    authenticated = false, profiles = {},
                  }
                end
              end
            end
          end
        end
        if #methods == 0 then
          if callback then callback(nil, { kind = "unsupported",
            message = "No installed actionable provider authentication methods" }) end
          return
        end

        -- Check current provider-owned status independently for every
        -- connection. A stored credential is not authentication, and an
        -- authenticated sibling account must never validate this profile.
        local groups, ordered = {}, {}
        for _, method in ipairs(methods) do
          local key = method.provider_id .. "/" .. method.connection_id
          if not groups[key] then
            groups[key] = {}
            ordered[#ordered + 1] = { key = key,
              provider_id = method.provider_id, connection_id = method.connection_id }
          end
          groups[key][#groups[key] + 1] = method
        end
        local function read_status(index)
          if retired_reply(client, callback) then return end
          local group = ordered[index]
          if not group then
            if callback then callback({ methods = methods }, nil) end
            return
          end
          client:get_provider_auth_status(group.provider_id, group.connection_id,
            function(status, status_error)
              if retired_reply(client, callback) then return end
              if not status_error and status
                and status.provider_id == group.provider_id
                and status.connection_id == group.connection_id
              then
                for _, method in ipairs(groups[group.key]) do
                  local matches, authenticated, duplicate = 0, 0, false
                  local seen_profiles = {}
                  for _, profile in ipairs(status.profiles or {}) do
                    if type(profile.id) == "string" and profile.id ~= ""
                      and profile.method_id == method.method_id
                      -- API-key grant is one exact profile; OAuth methods
                      -- have no preexisting profile and may legitimately
                      -- return several separately verified accounts.
                      and (method.profile_id == nil
                        or profile.id == method.profile_id)
                    then
                      matches = matches + 1
                      if seen_profiles[profile.id] then
                        duplicate = true
                      else
                        seen_profiles[profile.id] = true
                        method.profiles[#method.profiles + 1] = vim.deepcopy(profile)
                      end
                      if profile.status == "Authenticated" then
                        authenticated = authenticated + 1
                      end
                    end
                  end
                  if method.profile_id == nil then
                    -- Summary only: at least one verified OAuth account on
                    -- this connection, never proof for an arbitrary profile
                    -- or a grant to submit a model with that account.
                    method.authenticated = not duplicate and authenticated > 0
                  else
                    method.authenticated = not duplicate
                      and matches == 1 and authenticated == 1
                  end
                end
              end
              read_status(index + 1)
            end)
        end
        read_status(1)
      end)
    end)
  end)
end

-- The management host can store a key only for a launcher-authorized
-- credential identity. Storage success is not validated provider login.
function M.authenticate(identity, secret, callback)
  if type(identity) ~= "table" then
    if callback then callback(nil, { kind = "invalid_input",
      message = "Authentication identity is required" }) end
    return
  end
  local kind = string.lower(tostring(identity.kind or ""))
  local oauth = kind == "oauthauthorizationcode" or kind == "oauthdevicecode"
    or kind == "oauth" or kind == "oauth_authorization_code"
    or kind == "oauth_device_code"
  local api_key = kind == "apikey" or kind == "api_key" or kind == "api_token"
  if not oauth and not api_key then
    unavailable("this authentication method", callback)
    return
  end
  if oauth then
    if type(identity.provider_id) ~= "string" or identity.provider_id == ""
      or type(identity.connection_id) ~= "string" or identity.connection_id == ""
      or type(identity.method_id) ~= "string" or identity.method_id == ""
    then
      if callback then callback(nil, { kind = "invalid_input",
        message = "A provider, connection and OAuth method are required" }) end
      return
    end
    connected(function(client, err)
      if err then if callback then callback(nil, err) end; return end
      client:begin_provider_auth(identity.provider_id, identity.connection_id,
        identity.method_id, function(challenge, problem)
          if retired_reply(client, callback) then return end
          if problem then if callback then callback(nil, problem) end; return end
          local variant = type(challenge) == "table"
            and (challenge.OpenBrowser or challenge.DeviceAuthorization) or nil
          if not variant or type(variant.attempt_id) ~= "string"
            or variant.attempt_id == "" then
            if callback then callback(nil, { kind = "protocol",
              message = "OAuth adapter did not return a browser or device challenge" }) end
            return
          end
          local device = challenge.DeviceAuthorization ~= nil
          if callback then callback({
            kind = device and "deviceauthorization" or "openbrowser",
            url = device and variant.verification_url or variant.url,
            user_code = device and variant.user_code or nil,
            attempt_id = variant.attempt_id,
            provider_id = identity.provider_id,
            connection_id = identity.connection_id,
            method_id = identity.method_id,
          }, nil) end
        end)
    end)
    return
  end
  if type(identity.provider_id) ~= "string" or identity.provider_id == ""
    or type(identity.connection_id) ~= "string" or identity.connection_id == ""
    or type(identity.profile_id) ~= "string" or identity.profile_id == ""
  then
    if callback then callback(nil, { kind = "invalid_input",
      message = "An explicit provider, connection and credential profile are required" }) end
    return
  end
  if type(secret) ~= "string" or secret == "" then
    if callback then callback(nil, { kind = "invalid_input",
      message = "An API key is required" }) end
    return
  end
  connected(function(client, err)
    if err then if callback then callback(nil, err) end; return end
    client:credential_capabilities(function(granted, problem)
      if retired_reply(client, callback) then return end
      if problem then if callback then callback(nil, problem) end; return end
      local admitted = false
      for _, account in ipairs(granted_accounts(granted)) do
        if account.import == true
          and account.provider_id == identity.provider_id
          and account.connection_id == identity.connection_id
          and account.profile_id == identity.profile_id
        then
          admitted = true
          break
        end
      end
      if not admitted then
        if callback then callback(nil, { kind = "denied",
          message = "Credential profile is not authorized by the Phenix launcher" }) end
        return
      end
      client:import_credential(identity.provider_id, identity.connection_id,
        identity.profile_id, secret, function(stored, import_problem)
          if retired_reply(client, callback) then return end
          if import_problem then
            if callback then callback(nil, import_problem) end
            return
          end
          if not stored or stored.stored ~= true then
            if callback then callback(nil, { kind = "protocol",
              message = "Phenix did not confirm credential storage" }) end
            return
          end
          -- Storage alone is not authentication. Ask the current provider
          -- to verify this exact credential profile before enabling its UI.
          client:get_provider_auth_status(identity.provider_id, identity.connection_id,
            function(status, status_error)
              if retired_reply(client, callback) then return end
              local verified = false
              if not status_error and status
                and status.provider_id == identity.provider_id
                and status.connection_id == identity.connection_id
              then
                local matches = 0
                for _, profile in ipairs(status.profiles or {}) do
                  if profile.id == identity.profile_id
                    and (identity.method_id == nil
                      or profile.method_id == identity.method_id)
                    and profile.status == "Authenticated"
                  then
                    matches = matches + 1
                  end
                end
                verified = matches == 1
              end
              if callback then callback({
                kind = verified and "authenticated" or "stored",
                verified = verified, authenticated = verified,
                provider_id = identity.provider_id,
                connection_id = identity.connection_id,
                profile_id = identity.profile_id,
              }, nil) end
            end)
        end)
    end)
  end)
end

-- The user supplies only a variable NAME; neither the environment value
-- nor key bytes cross ACP. Runtime verifies the exact account after binding.
function M.bind_auth_environment(identity, name, callback)
  if type(identity) ~= "table"
    or type(identity.provider_id) ~= "string" or identity.provider_id == ""
    or type(identity.connection_id) ~= "string" or identity.connection_id == ""
    or type(identity.profile_id) ~= "string" or identity.profile_id == ""
    or type(name) ~= "string" or #name > 128
    or not name:match("^[A-Z_][A-Z0-9_]*$")
  then
    if callback then callback(nil, { kind = "invalid_input",
      message = "Invalid exact account or variable name" }) end
    return
  end
  connected(function(client, err)
    if err then if callback then callback(nil, err) end; return end
    client:credential_capabilities(function(granted, problem)
      if retired_reply(client, callback) then return end
      if problem then if callback then callback(nil, problem) end; return end
      local admitted = false
      for _, account in ipairs(granted_accounts(granted)) do
        if (account.bind_environment == true
            or (account.bind_environment == nil and account.import == true))
          and account.provider_id == identity.provider_id
          and account.connection_id == identity.connection_id
          and account.profile_id == identity.profile_id then
          admitted = true
          break
        end
      end
      if not admitted then
        if callback then callback(nil, { kind = "denied",
          message = "Credential profile is not launcher-authorized" }) end
        return
      end
      client:bind_credential_environment(identity.provider_id, identity.connection_id,
        identity.profile_id, name, function(stored, issue)
          if retired_reply(client, callback) then return end
          if issue then if callback then callback(nil, issue) end; return end
          if not stored or stored.stored ~= true then
            if callback then callback(nil, { kind = "protocol",
              message = "Environment variable name was not saved" }) end
            return
          end
          client:get_provider_auth_status(identity.provider_id, identity.connection_id,
            function(status, status_error)
              if retired_reply(client, callback) then return end
              local matches = 0
              if not status_error and status
                and status.provider_id == identity.provider_id
                and status.connection_id == identity.connection_id
              then
                for _, profile in ipairs(status.profiles or {}) do
                  if profile.id == identity.profile_id
                    and (identity.method_id == nil
                      or profile.method_id == identity.method_id)
                    and profile.status == "Authenticated" then
                    matches = matches + 1
                  end
                end
              end
              local verified = matches == 1
              if callback then callback({
                kind = verified and "authenticated" or "stored",
                verified = verified, authenticated = verified,
                provider_id = identity.provider_id,
                connection_id = identity.connection_id,
                profile_id = identity.profile_id,
              }, nil) end
            end)
        end)
    end)
  end)
end

-- Poll exactly the challenge returned by the authorized provider.
-- Never restart begin(), infer completion from a browser opening, or retain
-- OAuth bearer tokens in the Neovim frontend.
function M.poll_authentication(identity, attempt_id, callback)
  if type(identity) ~= "table" or type(attempt_id) ~= "string"
    or attempt_id == "" then
    if callback then callback(nil, { kind = "invalid_input",
      message = "An authorized authentication attempt is required" }) end
    return
  end
  connected(function(client, err)
    if err then if callback then callback(nil, err) end; return end
    client:poll_provider_auth(identity.provider_id, identity.connection_id,
      attempt_id, function(state, problem)
        if retired_reply(client, callback) then return end
        if problem then if callback then callback(nil, problem) end; return end
        local completed = type(state) == "table" and state.Completed or nil
        local awaiting = type(state) == "table" and state.AwaitingInput or nil
        if completed then
          local profile = completed.profile
          if type(profile) ~= "table" or type(profile.id) ~= "string"
            or profile.id == "" or type(profile.method_id) ~= "string"
            or profile.method_id == ""
            or (identity.method_id ~= nil and identity.method_id ~= profile.method_id)
          then
            if callback then callback(nil, { kind = "protocol",
              message = "Provider returned a mismatched OAuth account or method" }) end
            return
          end
          if callback then callback({
            kind = "authenticated", verified = true,
            profile_id = profile.id,
            provider_id = identity.provider_id,
            connection_id = identity.connection_id,
          }, nil) end
        elseif awaiting then
          -- The M1 auth state can reissue a browser/device challenge while
          -- the attempt remains active. The runtime owns its identity.
          local challenge = awaiting.challenge
          local variant = type(challenge) == "table"
            and (challenge.OpenBrowser or challenge.DeviceAuthorization) or nil
          if type(variant) ~= "table" or variant.attempt_id ~= attempt_id then
            if callback then callback(nil, { kind = "protocol",
              message = "Provider returned an invalid OAuth input challenge" }) end
            return
          end
          local device = challenge.DeviceAuthorization ~= nil
          if callback then callback({
            kind = "awaiting_input", attempt_id = attempt_id,
            url = device and variant.verification_url or variant.url,
            user_code = device and variant.user_code or nil,
            provider_id = identity.provider_id,
            connection_id = identity.connection_id,
            method_id = identity.method_id,
          }, nil) end
        elseif state == "Pending" then
          if callback then callback({ kind = "pending" }, nil) end
        elseif state == "Expired" or state == "Cancelled" then
          if callback then callback({ kind = string.lower(state) }, nil) end
        elseif type(state) == "table" and state.Failed then
          if callback then callback(nil, { kind = "authentication_failed",
            message = state.Failed.reason and state.Failed.reason.message
              or "Provider rejected authentication" }) end
        else
          if callback then callback(nil, { kind = "protocol",
            message = "Unknown provider OAuth attempt state" }) end
        end
      end)
  end)
end

-- Cancel the exact provider-owned OAuth attempt, never the active Model
-- prompt. Returning to Normal mode or closing an auth float must not leave
-- an interactive authorization attempt running in the runtime.
function M.cancel_authentication(identity, attempt_id, callback)
  if type(identity) ~= "table"
    or type(identity.provider_id) ~= "string" or identity.provider_id == ""
    or type(identity.connection_id) ~= "string" or identity.connection_id == ""
    or type(attempt_id) ~= "string" or attempt_id == ""
  then
    if callback then callback(nil, {
      kind = "invalid_input", message = "An exact provider OAuth attempt is required",
    }) end
    return
  end
  connected(function(client, err)
    if err then if callback then callback(nil, err) end; return end
    client:cancel_provider_auth(identity.provider_id, identity.connection_id,
      attempt_id, function(state, problem)
        if retired_reply(client, callback) then return end
        if problem then
          if callback then callback(nil, problem) end
          return
        end
        if state ~= "Cancelled" and state ~= "Expired" then
          if callback then callback(nil, {
            kind = "protocol", message = "Provider did not confirm auth cancellation",
          }) end
          return
        end
        if callback then callback({ kind = string.lower(state) }, nil) end
      end)
  end)
end

-- Revocation is a separately authorized host operation. Identifiers are
-- selectors, never authority tokens; the installed credential plugin decides.
function M.revoke_credential(provider_id, connection_id, profile_id, callback)
  connected(function(client, err)
    if err then if callback then callback(nil, err) end; return end
    client:revoke_credential(provider_id, connection_id, profile_id,
      function(value, problem)
        if retired_reply(client, callback) then return end
        if callback then callback(value, problem) end
      end)
  end)
end

function M.decide_review(_, _, callback)
  unavailable("permission decisions", callback)
end

function M.logs(_, callback)
  unavailable("logs", callback)
end

function M.log_reference(_, callback)
  unavailable("log references", callback)
end

function M.refresh_client_tools(callback)
  -- The Basic ACP host may already have its own authorized tools, but it has
  -- not admitted any templates registered in this Neovim process. Reporting a
  -- successful refresh would falsely claim model-visible client capabilities.
  -- A future negotiated native binding must replace this explicit boundary.
  unavailable("client-tool registration", callback)
end

function M.refresh_session_state(callback)
  local projection = state.active and state.projection:session(state.active)
  if callback then callback(projection, nil) end
  emit("sessions", state.projection:session_state())
end

function M.tick() end

function M.status(session_id)
  local id = session_id or state.active
  local model = id and state.models[id]
  return {
    connection = state.connection,
    error = state.error,
    session_id = id,
    model_name = model and model.label or nil,
    usage = id and vim.deepcopy(state.usage[id]) or nil,
    execution_state = id and state.running[id] and "running" or nil,
  }
end

function M.session_state()
  return state.projection:session_state()
end

return M
