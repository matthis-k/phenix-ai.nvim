local actions = require("phenix_nvim.actions")
local util = require("phenix_nvim.util")

local M = {}

local roots = {
  "auth",
  "cancel",
  "capabilities",
  "image",
  "logs",
  "model",
  "new",
  "providers",
  "reference",
  "select",
  "send",
  "session",
  "toggle",
  "usage",
}

local function join(args, first)
  return table.concat(args, " ", first or 1)
end

local function usage(message)
  util.notify(message, vim.log.levels.ERROR)
end

function M.execute(options)
  local args = vim.deepcopy(options.fargs or {})
  local command = table.remove(args, 1)
  if command == nil then
    actions.toggle()
    return
  end

  if command == "toggle" then
    if #args == 0 then
      actions.toggle()
    else
      usage("Usage: Phenix toggle")
    end
    return
  end
  if command == "send" then
    if #args == 0 then
      actions.send()
    else
      usage("Usage: Phenix send")
    end
    return
  end
  if command == "cancel" then
    if #args == 0 then
      actions.cancel()
    else
      usage("Usage: Phenix cancel")
    end
    return
  end
  if command == "usage" then
    if #args ~= 0 then usage("Usage: Phenix usage"); return end
    require("phenix_nvim.runtime").capabilities(function(report, err)
      if err then util.notify(err.message, vim.log.levels.ERROR); return end
      local turn = report.last_turn
      if not turn then util.notify("No live turn report for this session", vim.log.levels.INFO); return end
      util.notify(string.format(
        "Last turn · %d %s (%d failed) · last usage · %s input / %s output tokens",
        turn.tool_calls, turn.tool_calls == 1 and "tool call" or "tool calls", turn.failed_tools,
        turn.last_input_tokens or "?", turn.last_output_tokens or "?"
      ), vim.log.levels.INFO)
    end)
    return
  end
  if command == "capabilities" then
    if #args ~= 0 then
      usage("Usage: Phenix capabilities")
      return
    end
    require("phenix_nvim.runtime").capabilities(function(report, err)
      if err then
        util.notify(err.message or vim.inspect(err), vim.log.levels.ERROR)
        return
      end
      util.notify(vim.inspect(report), vim.log.levels.INFO)
    end)
    return
  end
  if command == "auth" then
    if #args == 0 then
      actions.authenticate()
    elseif args[1] == "revoke" and #args == 4 then
      actions.revoke_credential(args[2], args[3], args[4])
    else
      usage("Usage: Phenix auth [revoke <provider> <connection> <profile>]")
    end
    return
  end
  if command == "providers" then
    if #args == 0 then
      actions.providers()
    else
      usage("Usage: Phenix providers")
    end
    return
  end
  if command == "model" or command == "select" then
    if #args == 0 then
      actions.choose_selection()
    else
      usage("Usage: Phenix model")
    end
    return
  end

  if command == "logs" then
    if #args > 1 then
      usage("Usage: Phenix logs [session|execution|all]")
      return
    end
    actions.logs(args[1] or "session")
    return
  end

  if command == "reference" then
    local subcommand = table.remove(args, 1)
    if subcommand == nil then
      if options.range ~= nil and options.range > 0 then
        actions.reference_range(options.line1, options.line2)
      else
        actions.reference()
      end
      return
    end
    if subcommand == "pick" and #args == 0 then
      actions.reference_picker()
      return
    end
    if subcommand == "at" and #args > 0 then
      actions.reference_at(join(args))
      return
    end
    usage("Usage: Phenix reference [pick|at <path>]")
    return
  end

  if command == "image" then
    local source = table.remove(args, 1)
    if source == nil or source == "clipboard" then
      if #args ~= 0 then
        usage("Usage: Phenix image [clipboard|<path>]")
        return
      end
      actions.attach_image("clipboard")
      return
    end
    table.insert(args, 1, source)
    actions.attach_image(join(args))
    return
  end

  if command == "new" then
    if #args > 1 then
      usage("Usage: Phenix new [sidebar|tab|curr_window|fullscreen]")
      return
    end
    local mode = args[1] or "sidebar"
    if mode ~= "sidebar" and mode ~= "tab" and mode ~= "curr_window" and mode ~= "fullscreen" then
      usage("Usage: Phenix new [sidebar|tab|curr_window|fullscreen]")
      return
    end
    actions.new(mode)
    return
  end
  if command == "session" then
    local subcommand = table.remove(args, 1)
    if subcommand == "load" and #args == 1 then
      actions.load_session(args[1])
      return
    end
    if #args ~= 0 then
      usage("Usage: Phenix session <new|close|select|load <id>>")
      return
    end
    if subcommand == "new" then
      actions.new_session()
      return
    end
    if subcommand == "close" then
      actions.close_session()
      return
    end
    if subcommand == "select" then
      actions.choose_session()
      return
    end
    usage("Usage: Phenix session <new|close|select|load <id>>")
    return
  end

  usage("Unknown Phenix subcommand: " .. tostring(command))
end

local function matches(values, lead)
  local result = {}
  for _, value in ipairs(values) do
    if lead == "" or value:sub(1, #lead) == lead then
      table.insert(result, value)
    end
  end
  return result
end

local function completed_args(cmdline, cursorpos)
  local prefix = cmdline:sub(1, cursorpos)
  local body = prefix:gsub("^%s*Phenix%s*", "", 1)
  local trailing_space = body:match("%s$") ~= nil
  local parts = vim.split(body, "%s+", { trimempty = true })
  if not trailing_space and #parts > 0 then
    table.remove(parts)
  end
  return parts
end

function M.complete(arglead, cmdline, cursorpos)
  local args = completed_args(cmdline, cursorpos)
  if #args == 0 then
    return matches(roots, arglead)
  end
  if args[1] == "auth" and #args == 1 then
    return matches({ "revoke" }, arglead)
  end
  if args[1] == "reference" then
    if #args == 1 then
      return matches({ "at", "pick" }, arglead)
    end
    if args[2] == "at" then
      return vim.fn.getcompletion(arglead, "file")
    end
    return {}
  end
  if args[1] == "image" and #args == 1 then
    local values = { "clipboard" }
    vim.list_extend(values, vim.fn.getcompletion(arglead, "file"))
    return matches(values, arglead)
  end
  if args[1] == "logs" and #args == 1 then
    return matches({ "all", "execution", "session" }, arglead)
  end
  if args[1] == "session" and #args == 1 then
    return matches({ "close", "load", "new", "select" }, arglead)
  end
  if args[1] == "new" and #args == 1 then
    return matches({ "curr_window", "fullscreen", "sidebar", "tab" }, arglead)
  end

  return {}
end

return M
