-- Present only runtime-verified account observations and offered catalog
-- entries. Return one exact selection; no stored credentials, default route,
-- or editor-owned model authority.
local M = {}

local function problem(kind, message)
  return { kind = kind, message = message }
end

local function choose_account(client, list_methods, select, callback)
  list_methods(function(result, err)
    if err then callback(nil, err); return end
    local accounts, seen = {}, {}
    for _, method in ipairs(result.methods or {}) do
      for _, profile in ipairs(method.profiles or {}) do
        if method.authenticated == true and profile.status == "Authenticated"
          and type(profile.id) == "string" and profile.id ~= ""
          and (method.profile_id == nil or method.profile_id == profile.id)
        then
          local id = method.provider_id .. "/" .. method.connection_id .. "/" .. profile.id
          if not seen[id] then
            seen[id] = true
            accounts[#accounts + 1] = {
              provider_id = method.provider_id, connection_id = method.connection_id,
              profile_id = profile.id, label = (method.provider_name or method.provider_id)
                .. " / " .. (method.connection_name or method.connection_id)
                .. " / " .. (profile.label or profile.id),
            }
          end
        end
      end
    end
    if #accounts == 0 then
      callback(nil, problem("authentication_required", "Use :Phenix auth to authenticate an account first"))
      return
    end
    select(accounts, {
      prompt = "Phenix account for new session",
      format_item = function(account) return account.label end,
    }, function(account)
      if not account then callback(nil, problem("cancelled", "Account selection cancelled")); return end
      local offered = false
      for _, candidate in ipairs(accounts) do
        if candidate == account then offered = true; break end
      end
      if not offered then callback(nil, problem("denied", "Account was not offered")); return end

      local revision, cursors = nil, {}
      local function page(cursor)
        if cursor and cursors[cursor] then
          callback(nil, problem("protocol", "Repeated model catalog cursor")); return
        end
        if cursor then cursors[cursor] = true end
        client:get_provider_models(account.provider_id, account.connection_id, {
          profile_id = account.profile_id, cursor = cursor, limit = 64,
        }, function(value, failure)
          if failure then callback(nil, failure); return end
          if type(value) ~= "table" or value.profile_id ~= account.profile_id
            or type(value.revision) ~= "number"
            or (revision ~= nil and revision ~= value.revision)
          then
            callback(nil, problem("conflict", "Model catalog changed; select again")); return
          end
          revision = value.revision
          local choices = {}
          for _, model in ipairs(value.models or {}) do
            if model.selectable == true and model.connection_id == account.connection_id
              and type(model.protocol_id) == "string" and model.protocol_id ~= ""
              and type(model.id) == "string" and model.id ~= ""
            then
              choices[#choices + 1] = model
            end
          end
          local more = {}
          if type(value.next_cursor) == "string" and value.next_cursor ~= "" then
            choices[#choices + 1] = more
          end
          if #choices == 0 then
            callback(nil, problem("unavailable", "No selectable models for this account")); return
          end
          select(choices, {
            prompt = "Phenix model for new session",
            format_item = function(model)
              if model == more then return "More models..." end
              return (model.label or model.id) .. " [" .. model.protocol_id .. "]"
            end,
          }, function(model)
            if not model then callback(nil, problem("cancelled", "Model selection cancelled")); return end
            if model == more then page(value.next_cursor); return end
            local known = false
            for _, candidate in ipairs(choices) do
              if candidate == model then known = true; break end
            end
            if not known then callback(nil, problem("denied", "Model was not offered")); return end
            callback({
              provider_id = account.provider_id, connection_id = account.connection_id,
              profile_id = account.profile_id, protocol_id = model.protocol_id,
              model_id = model.id, revision = revision,
            }, nil)
          end)
        end)
      end
      page(nil)
    end)
  end)
end

-- Selecting an anonymous offer never reads a key or probes a keyed
-- provider. Cancelling either route must leave the submitted draft intact.
function M.choose(client, list_methods, select, callback, anonymous, advanced)
  if not anonymous or #anonymous == 0 then
    choose_account(client, list_methods, select, callback)
    return
  end
  client:credential_capabilities(function(grants, err)
    if err then callback(nil, err); return end
    local accounts, choices = {}, vim.deepcopy(anonymous)
    if type(grants.profiles) == "table" and #grants.profiles > 0 then
      choices[#choices + 1] = accounts
    end
    select(choices, {
      title = advanced and "Phenix Advanced · project reads ask first" or "Phenix chat",
      prompt = "Choose where to send this conversation",
      format_item = function(item)
        if item == accounts then return "Choose a verified account  (:Phenix auth to sign in)" end
        return item.provider_id .. " / " .. item.model_id .. "  (remote, no Phenix sign-in)"
      end,
    }, function(choice)
      if not choice then callback(nil, problem("cancelled", "Provider selection cancelled")); return end
      for index, offered in ipairs(choices) do
        if choice == offered then
          if choice == accounts then
            choose_account(client, list_methods, select, callback)
          else
            callback(vim.deepcopy(anonymous[index]), nil)
          end
          return
        end
      end
      callback(nil, problem("denied", "Provider was not offered"))
    end)
  end)
end

return M
