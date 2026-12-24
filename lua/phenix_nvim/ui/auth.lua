-- Buffer-local, Neovim-native authentication surfaces.
-- Never changes user mappings, uses the caller's current window as the
-- return target and owns no credentials or provider authentication state.
local M = {}
local restoring

-- Closing a native picker synchronously enters its original window.
-- A sidebar must not treat that focus restoration as a new user choice.
function M.restoring_focus(win)
  return restoring == win
end

local function native_available()
  return vim.api and vim.api.nvim_list_uis and #vim.api.nvim_list_uis() > 0
end

-- Keep Phenix's interactive surface above existing editor floats (including
-- plugin overlays with a higher-than-default zindex). Neovim's default float
-- layer is 50; a plain new floating window need not appear on top.
local function next_modal_zindex()
  local highest = 299
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    local ok, config = pcall(vim.api.nvim_win_get_config, win)
    if ok and config.relative and config.relative ~= "" then
      if type(config.zindex) == "number" then
        highest = math.max(highest, config.zindex)
      end
    end
  end
  return highest + 1
end

-- `layout` overrides float options and the filetype of an ordinary dialog.
local function create_surface(title, lines, width, layout)
  layout = layout or {}
  local origin = vim.api.nvim_get_current_win()
  local buffer = vim.api.nvim_create_buf(false, true)
  vim.bo[buffer].buftype = "nofile"
  vim.bo[buffer].bufhidden = "wipe"
  vim.bo[buffer].swapfile = false
  vim.bo[buffer].filetype = layout.filetype or "phenix-auth"
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, lines)
  vim.bo[buffer].modifiable = false
  local height = math.min(layout.height or #lines, math.max(3, vim.o.lines - 4))
  local columns = math.max(20, vim.o.columns - 4)
  width = math.min(columns, math.max(24, width))
  local win = vim.api.nvim_open_win(buffer, true, {
    relative = "editor",
    style = "minimal",
    border = "single",
    title = " " .. title .. " ",
    title_pos = "left",
    width = width,
    height = height,
    row = math.max(0, math.floor((vim.o.lines - height - 2) / 2)),
    col = math.max(0, math.floor((vim.o.columns - width) / 2)),
    noautocmd = false,
    zindex = next_modal_zindex(),
  })
  vim.wo[win].wrap = false
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  local closed = false
  local function close()
    if closed then return false end
    closed = true
    local previous = restoring
    restoring = origin
    if vim.api.nvim_win_is_valid(win) then
      pcall(vim.api.nvim_win_close, win, true)
    end
    if vim.api.nvim_win_is_valid(origin) then
      pcall(vim.api.nvim_set_current_win, origin)
    end
    restoring = previous
    return true
  end
  return buffer, win, close
end

M.surface = create_surface

local function map(buffer, lhs, action)
  vim.keymap.set("n", lhs, action, {
    buffer = buffer, silent = true, noremap = true, nowait = true,
  })
end

-- Native when a terminal/GUI is attached; headless runs delegate to vim.ui
-- so plugins and deterministic tests can inject the usual select callback.
function M.select(items, opts, callback)
  opts = opts or {}
  if not opts.force_native and not native_available() then
    return vim.ui.select(items, opts, callback)
  end
  local labels = {}
  local width = vim.fn.strdisplaywidth(opts.prompt or "Authentication")
  for i, item in ipairs(items) do
    local label = opts.format_item and opts.format_item(item) or tostring(item)
    labels[i] = tostring(label)
    width = math.max(width, vim.fn.strdisplaywidth(labels[i]) + 4)
  end
  local lines = { opts.prompt or "Authentication" }
  if opts.wrap_prompt then
    -- Every path and destination must be visible before any approval.
    local limit = math.max(1, vim.o.columns - 8)
    local line, used = "", 0
    lines = {}
    for _, char in ipairs(vim.fn.split(opts.prompt, [[\zs]])) do
      local cells = vim.fn.strdisplaywidth(char)
      if used + cells > limit then
        local before, after = line:match("^(.* )([^ ]*)$")
        if before and vim.fn.strdisplaywidth(before) >= limit / 2 then
          lines[#lines + 1], line, used = before, after, vim.fn.strdisplaywidth(after)
        else
          lines[#lines + 1], line, used = line, "", 0
        end
      end
      line, used = line .. char, used + cells
    end
    lines[#lines + 1] = line
    if #lines + #items + 3 > vim.o.lines - 4 then
      vim.notify("Permission request too long to show safely. Request declined.", vim.log.levels.WARN)
      callback(nil)
      return
    end
  end
  lines[#lines + 1] = ""
  local offset = #lines
  for i, label in ipairs(labels) do
    lines[#lines + 1] = string.format(" %d  %s", i, label)
  end
  lines[#lines + 1] = ""
  lines[#lines + 1] = " j/k move   Enter select   q/Esc cancel"
  local buffer, win, close = create_surface(opts.title or "Phenix auth", lines, width + 5)
  vim.wo[win].cursorline = true
  local settled = false
  local function finish(index)
    if settled then return end
    settled = true
    close()
    callback(index and items[index] or nil, index)
  end
  if #items > 0 then
    vim.api.nvim_win_set_cursor(win, { offset + 1, 0 })
  end
  map(buffer, "<CR>", function()
    local index = vim.api.nvim_win_get_cursor(win)[1] - offset
    if index >= 1 and index <= #items then finish(index) end
  end)
  map(buffer, "<Esc>", function() finish(nil) end)
  map(buffer, "q", function() finish(nil) end)
  for i = 1, math.min(#items, 9) do
    local index = i
    map(buffer, tostring(i), function() finish(index) end)
  end
  vim.api.nvim_create_autocmd("CursorMoved", {
    buffer = buffer,
    callback = function()
      if not vim.api.nvim_win_is_valid(win) or #items == 0 then return end
      local pos = vim.api.nvim_win_get_cursor(win)
      local constrained = math.max(offset + 1, math.min(offset + #items, pos[1]))
      if pos[1] ~= constrained then
        vim.api.nvim_win_set_cursor(win, { constrained, 0 })
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(win),
    once = true,
    callback = function()
      if not settled then
        settled = true
        callback(nil, nil)
      end
    end,
  })
  return { close = function() finish(nil) end, buffer = buffer }
end

-- A visible modal for a provider-owned, already-started OAuth attempt.
-- Dismissing the view calls on_cancel; closing it after a provider result
-- does not revoke a completed account. No tokens or callback URI are shown.
function M.pending(title, on_cancel)
  if not native_available() then return nil end
  local lines = {
    " Waiting for browser authorization",
    "",
    " Complete sign-in in your browser.",
    " Phenix will verify the account automatically.",
    "",
    " q/Esc cancel authentication",
  }
  local buffer, win, close = create_surface(title or "Phenix auth", lines, 50)
  local finished = false
  local function cancel()
    if finished then return end
    finished = true
    close()
    on_cancel()
  end
  map(buffer, "q", cancel)
  map(buffer, "<Esc>", cancel)
  vim.api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(win),
    once = true,
    callback = function()
      if not finished then
        finished = true
        on_cancel()
      end
    end,
  })
  return {
    buffer = buffer,
    close = function()
      if finished then return end
      finished = true
      close()
    end,
  }
end

return M
