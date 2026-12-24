-- Choose one offered model for a managed conversation. Each account or keyless
-- connection is a folder. Return one exact selection; no stored credentials,
-- default route, or editor-owned model authority.
local tree = require("phenix_nvim.ui.tree")

local M = {}

-- Presentation only. An unknown connection shows its identifiers.
local names = {
  ["openai/chatgpt"] = "ChatGPT",
  ["openai/api"] = "OpenAI API",
  ["openrouter/api"] = "OpenRouter",
  ["claude-code/local"] = "Claude Code",
  ["ovhcloud-anonymous/api"] = "OVHcloud",
}

-- Catalogs stay valid for a runtime process, so a second picker opens at once.
local catalogs = setmetatable({}, { __mode = "k" })

function M.forget(client)
  catalogs[client] = nil
end

local function problem(kind, message)
  return { kind = kind, message = message }
end

local function connection_label(item)
  return names[item.provider_id .. "/" .. item.connection_id]
    or item.provider_id .. " / " .. item.connection_id
end

---The name to show for a selection, such as "ChatGPT / GPT 6.1 Sol".
function M.describe(selection, label)
  return connection_label(selection) .. " / " .. (label or selection.model_id)
end

local function same_model(a, b)
  return a and b and a.provider_id == b.provider_id and a.connection_id == b.connection_id
    and a.profile_id == b.profile_id and a.protocol_id == b.protocol_id
    and a.model_id == b.model_id
end

local function explain(label, err)
  if err.kind == "cancelled" then return "Sign-in cancelled." end
  if err.provider_code == "AuthenticationRequired" then return "You are not signed in." end
  if err.reason == "CredentialStore" then
    return "The saved sign-in cannot be read. Unlock your keyring, then press r."
  elseif err.reason == "TokenRefresh" then
    return "The saved sign-in could not be renewed. Press r to retry, or sign in again."
  elseif err.reason == "Network" then
    return label .. " could not be reached. Check the connection, then press r."
  elseif err.reason == "Response" then
    return label .. " sent a model list that Phenix cannot read."
  elseif err.reason == "HttpStatus" then
    local detail = " (HTTP " .. tostring(err.status) .. ")."
    if err.status == 401 or err.status == 403 then
      return label .. " refused this account" .. detail
        .. "\nIts plan, workspace or region may not allow this use."
    elseif err.status == 429 then
      return label .. " reports a usage limit" .. detail .. " Try again later."
    end
    return label .. " is not available" .. detail .. " Press r to retry."
  end
  return err.message or vim.inspect(err)
end

-- Read every page before offering a catalog. A revision change means that the
-- offered models no longer belong together.
local function fetch(client, account, callback)
  local models, revision, cursors = {}, nil, {}
  local function page(cursor)
    client:get_provider_models(account.provider_id, account.connection_id, {
      profile_id = account.profile_id, cursor = cursor, limit = 256,
    }, function(value, failure)
      if failure then callback(nil, failure); return end
      if type(value) ~= "table" or value.profile_id ~= account.profile_id
        or type(value.revision) ~= "number"
        or (revision ~= nil and revision ~= value.revision)
      then
        callback(nil, problem("conflict", "The model list changed. Press r to reload.")); return
      end
      revision = value.revision
      for _, model in ipairs(value.models or {}) do
        if model.selectable == true and model.connection_id == account.connection_id
          and type(model.protocol_id) == "string" and model.protocol_id ~= ""
          and type(model.id) == "string" and model.id ~= ""
        then
          models[#models + 1] = model
        end
      end
      local next_cursor = value.next_cursor
      if type(next_cursor) ~= "string" or next_cursor == "" then
        callback({ models = models, revision = revision }, nil)
      elseif cursors[next_cursor] then
        callback(nil, problem("protocol", "Repeated model catalog cursor"))
      else
        cursors[next_cursor] = true
        page(next_cursor)
      end
    end)
  end
  page(nil)
end

local function count(entries)
  return #entries == 1 and "1 model" or #entries .. " models"
end

---@class PhenixManagedChoice
---@field anonymous? table[] keyless offers from the runtime
---@field advanced? table advertised Advanced preset
---@field continues? boolean whether an existing conversation gets the model
---@field current? table its present selection, if known
---@field authenticate fun(method: table, callback: fun(value: any, problem: any))

---@param callback fun(selection: table?, problem: table?, label: string?)
function M.choose(client, choice, callback)
  local cached = catalogs[client] or {}
  catalogs[client] = cached
  local folders, accounts, by_folder = {}, {}, {}
  local view

  for _, offer in ipairs(choice.anonymous or {}) do
    local id = offer.provider_id .. "/" .. offer.connection_id
    local folder = by_folder[id]
    if not folder then
      folder = { id = id, label = connection_label(offer), entries = {} }
      by_folder[id] = folder
      folders[#folders + 1] = folder
    end
    folder.entries[#folder.entries + 1] = {
      label = offer.model_id, value = { selection = vim.deepcopy(offer), label = offer.model_id },
      current = same_model(offer, choice.current),
    }
    folder.detail = count(folder.entries)
  end

  local function refresh() if view then view.refresh() end end

  local load
  local function sign_in_entries(account)
    local entries = {}
    for _, method in ipairs(account.methods) do
      entries[#entries + 1] = {
        label = method.kind == "ApiKey" and "Enter an API key…" or method.label .. "…",
        run = function()
          choice.authenticate(method, function(_, failure)
            if not view or not view.valid() then return end
            if failure then
              account.folder.message = explain(account.folder.label, failure)
              refresh()
            else
              load(account)
            end
          end)
        end,
      }
    end
    return entries
  end

  local function show(account, catalog)
    local folder = account.folder
    folder.loading, folder.message, folder.entries, folder.section = false, nil, {}, 1
    for _, model in ipairs(catalog.models) do
      local selection = {
        provider_id = account.provider_id, connection_id = account.connection_id,
        profile_id = account.profile_id, protocol_id = model.protocol_id,
        model_id = model.id, revision = catalog.revision,
      }
      local label = model.label or model.id
      folder.entries[#folder.entries + 1] = {
        label = label, detail = label ~= model.id and model.id or nil,
        value = { selection = selection, label = label },
        current = same_model(selection, choice.current),
      }
    end
    folder.detail = count(folder.entries)
    if #folder.entries == 0 then
      folder.message = folder.label .. " offers no models for this account."
    end
  end

  load = function(account)
    local folder = account.folder
    folder.loading, folder.message, folder.entries = true, nil, {}
    refresh()
    fetch(client, account, function(catalog, failure)
      if catalog then
        cached[folder.id] = catalog
        show(account, catalog)
      else
        cached[folder.id] = nil
        folder.loading, folder.message = false, explain(folder.label, failure)
        folder.section = 2
        folder.detail = failure.provider_code == "AuthenticationRequired" and "not signed in"
          or "not available"
        folder.entries = sign_in_entries(account)
      end
      refresh()
    end)
  end

  client:credential_capabilities(function(grants, failure)
    if failure then callback(nil, failure); return end
    client:list_providers(function(page, list_failure)
      if list_failure then callback(nil, list_failure); return end
      local methods = {}
      for _, provider in ipairs(page.providers or {}) do
        for _, connection in ipairs(provider.connections or {}) do
          methods[provider.id .. "/" .. connection.id] = connection.auth_methods or {}
        end
      end
      for _, grant in ipairs(type(grants.profiles) == "table" and grants.profiles or {}) do
        local connection = grant.provider_id .. "/" .. grant.connection_id
        local account = {
          provider_id = grant.provider_id, connection_id = grant.connection_id,
          profile_id = grant.profile_id, methods = {},
          folder = { id = connection .. "/" .. grant.profile_id,
            label = connection_label(grant), entries = {} },
        }
        for _, method in ipairs(methods[connection] or {}) do
          account.methods[#account.methods + 1] = {
            provider_id = grant.provider_id, connection_id = grant.connection_id,
            method_id = method.id, kind = method.kind, label = method.label or method.id,
            -- The prompt reads "OpenAI API key".
            provider_name = account.folder.label:gsub(" API$", ""),
            profile_id = method.kind == "ApiKey" and grant.profile_id or nil,
            can_import = grant.import == true,
            can_bind_environment = grant.bind_environment == true,
          }
        end
        accounts[#accounts + 1] = account
        folders[#folders + 1] = account.folder
      end
      table.sort(folders, function(a, b)
        if a.label ~= b.label then return a.label:lower() < b.label:lower() end
        return a.id < b.id
      end)

      local note = choice.advanced and "Project reads ask first" or nil
      if choice.continues then
        note = "This chat continues. A new provider gets its history."
      end
      local open
      for _, folder in ipairs(folders) do
        for _, entry in ipairs(folder.entries) do
          if entry.current then open = folder.id end
        end
      end
      local pending = {}
      for _, account in ipairs(accounts) do
        local catalog = cached[account.folder.id]
        if catalog then
          show(account, catalog)
        else
          account.folder.loading = true
          pending[#pending + 1] = account
        end
        if choice.current and choice.current.profile_id == account.profile_id then
          open = account.folder.id
        end
      end
      view = tree.open({
        sections = { "Ready to use", "Sign in to use" },
        title = choice.continues and "Change model" or "Choose a model",
        note = note, folders = folders, open = open,
        on_choose = function(value)
          callback(value.selection, nil, M.describe(value.selection, value.label))
        end,
        on_cancel = function() callback(nil, problem("cancelled", "Model selection cancelled")) end,
        on_reload = function(folder)
          for _, account in ipairs(accounts) do
            if not folder or account.folder == folder then load(account) end
          end
        end,
      })
      for _, account in ipairs(pending) do load(account) end
    end)
  end)
end

return M
