local function read_initial_mode()
  local mode_file = (vim.env.HOME or vim.uv.os_homedir()) .. "/.theme_mode"
  local f = io.open(mode_file, "r")
  if f then
    local mode = (f:read("*l") or ""):gsub("%s+", "")
    f:close()
    if mode == "light" then
      return "light"
    end
  end
  return "dark"
end

return {
  {
    "folke/tokyonight.nvim",
    lazy = false,
    priority = 1000,
    opts = {
      style = "night",
      light_style = "day",
      day_brightness = 0.25,
      transparent = false,
      terminal_colors = true,
      on_colors = function(colors)
        if vim.o.background == "light" then
          colors.bg = "#e6e7ed"
          colors.bg_dark = "#d9dbe4"
          colors.fg = "#233366"
          colors.fg_dark = "#3e4d7d"
          colors.comment = "#525f8c"
          colors.fg_gutter = "#525f8c"
        end
      end,
    },
  },
  {
    "LazyVim/LazyVim",
    opts = {
      colorscheme = function()
        local mode = read_initial_mode()
        vim.o.background = mode
        vim.cmd.colorscheme(mode == "light" and "tokyonight-day" or "tokyonight-night")
      end,
    },
  },
}
