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
          colors.bg = "#f2f3f7"
          colors.bg_dark = "#e4e6ee"
          colors.fg = "#161925"
          colors.fg_dark = "#2a3147"
          colors.comment = "#454e6b"
          colors.fg_gutter = "#454e6b"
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
