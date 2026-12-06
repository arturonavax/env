local function initial_colorscheme()
  local mode_file = (vim.env.HOME or vim.uv.os_homedir()) .. "/.theme_mode"
  local f = io.open(mode_file, "r")
  if f then
    local mode = (f:read("*l") or ""):gsub("%s+", "")
    f:close()
    if mode == "light" then
      return "tokyonight-day"
    end
  end
  return "tokyonight-night"
end

return {
  {
    "folke/tokyonight.nvim",
    lazy = false,
    priority = 1000,
    opts = {
      style = "night",
      light_style = "day",
      transparent = false,
      terminal_colors = true,
    },
  },
  {
    "LazyVim/LazyVim",
    opts = {
      colorscheme = initial_colorscheme,
    },
  },
}
