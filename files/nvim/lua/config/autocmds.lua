-- Autocmds are automatically loaded on the VeryLazy event
-- Default autocmds that are always set: https://github.com/LazyVim/LazyVim/blob/main/lua/lazyvim/config/autocmds.lua
--
-- Add any additional autocmds here
-- with `vim.api.nvim_create_autocmd`
--
-- Or remove existing autocmds by their group name (which is prefixed with `lazyvim_` for the defaults)
-- e.g. vim.api.nvim_del_augroup_by_name("lazyvim_wrap_spell")

vim.api.nvim_create_autocmd({ "FocusGained", "BufEnter", "CursorHold" }, {
  pattern = "*",
  command = "if mode() != 'c' | checktime | endif",
})

-- Desactiva diagnósticos y formateo automático al inspeccionar archivos de vendors o carpetas excluidas
local exclusions = require("config.exclusions")
vim.api.nvim_create_autocmd({ "BufReadPost", "BufNewFile", "LspAttach" }, {
  group = vim.api.nvim_create_augroup("user_exclusions_buffer_settings", { clear = true }),
  callback = function(args)
    local name = vim.api.nvim_buf_get_name(args.buf)
    if exclusions.is_path_excluded(name) then
      vim.b[args.buf].autoformat = false
      pcall(vim.diagnostic.enable, false, { bufnr = args.buf })
    end
  end,
})

-- High-contrast blinking block cursor across dark/light colorschemes and terminal restore on exit
local cursor_group = vim.api.nvim_create_augroup("user_high_visibility_cursor", { clear = true })
local function set_cursor_hl()
  local is_light = vim.o.background == "light"
  local hl = is_light
      and { fg = "#ffffff", bg = "#d11a54", bold = true }
    or { fg = "#1a1b26", bg = "#f7768e", bold = true }
  vim.api.nvim_set_hl(0, "Cursor", hl)
  vim.api.nvim_set_hl(0, "lCursor", hl)
  vim.api.nvim_set_hl(0, "TermCursor", hl)
end
vim.api.nvim_create_autocmd({ "ColorScheme", "VimEnter" }, {
  group = cursor_group,
  callback = set_cursor_hl,
})
set_cursor_hl()
vim.api.nvim_create_autocmd("VimLeave", {
  group = cursor_group,
  callback = function()
    io.write("\027[1 q")
  end,
})

-- Real-time Tokyo Night Dark/Light sync (~/.theme_mode fs_event + FocusGained + terminal OSC 11 OptionSet)
local theme_sync_group = vim.api.nvim_create_augroup("user_realtime_theme_sync", { clear = true })
local home_dir = vim.env.HOME or vim.uv.os_homedir()
local theme_mode_path = home_dir .. "/.theme_mode"
local syncing_theme = false

local function apply_theme_mode(mode)
  if syncing_theme then
    return
  end
  local target_bg = (mode == "light") and "light" or "dark"
  local target_cs = (mode == "light") and "tokyonight-day" or "tokyonight-night"
  if vim.o.background == target_bg and vim.g.colors_name == target_cs then
    return
  end
  syncing_theme = true
  vim.o.background = target_bg
  pcall(vim.cmd.colorscheme, target_cs)
  set_cursor_hl()
  syncing_theme = false
end

local function read_theme_mode()
  local f = io.open(theme_mode_path, "r")
  if not f then
    return nil
  end
  local mode = (f:read("*l") or ""):gsub("%s+", "")
  f:close()
  if mode == "light" or mode == "dark" then
    return mode
  end
  return nil
end

vim.api.nvim_create_autocmd("FocusGained", {
  group = theme_sync_group,
  callback = function()
    local mode = read_theme_mode()
    if mode then
      apply_theme_mode(mode)
    end
  end,
})

vim.api.nvim_create_autocmd("OptionSet", {
  group = theme_sync_group,
  pattern = "background",
  callback = function()
    if not syncing_theme then
      apply_theme_mode(vim.o.background)
    end
  end,
})

do
  local fs_event = vim.uv.new_fs_event()
  if fs_event then
    fs_event:start(home_dir, {}, function(err, filename)
      if err or filename ~= ".theme_mode" then
        return
      end
      vim.schedule(function()
        local mode = read_theme_mode()
        if mode then
          apply_theme_mode(mode)
        end
      end)
    end)
  end
end
