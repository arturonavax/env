local function load_workspaces()
  local workspaces = {}
  local index_by_name = {}

  local function upsert(name, path)
    if type(name) ~= "string" or name == "" or type(path) ~= "string" or path == "" then
      return
    end
    local expanded = vim.fn.expand(path)
    if index_by_name[name] then
      workspaces[index_by_name[name]].path = expanded
    else
      table.insert(workspaces, { name = name, path = expanded })
      index_by_name[name] = #workspaces
    end
  end

  local config_root = vim.env.XDG_CONFIG_HOME or vim.fn.expand("~/.config")
  local local_file = config_root .. "/obsidian/workspaces.json"
  if vim.fn.filereadable(local_file) == 1 then
    local ok_read, lines = pcall(vim.fn.readfile, local_file)
    if ok_read and type(lines) == "table" then
      local ok_json, decoded = pcall(vim.json.decode, table.concat(lines, "\n"))
      if ok_json and type(decoded) == "table" then
        for _, ws in ipairs(decoded) do
          if type(ws) == "table" then
            upsert(ws.name, ws.path)
          end
        end
      end
    end
  end

  local env_ws = vim.env.OBSIDIAN_WORKSPACES
  if type(env_ws) == "string" and env_ws ~= "" then
    for entry in string.gmatch(env_ws, "([^,]+)") do
      local name, path = entry:match("^%s*([^=]+)%s*=%s*(.-)%s*$")
      if name and path then
        upsert(name, path)
      end
    end
  end

  return workspaces
end

return {
  {
    "obsidian-nvim/obsidian.nvim",
    version = "*",
    ft = "markdown",
    cond = function()
      return #load_workspaces() > 0
    end,
    opts = function()
      return {
        legacy_commands = false,
        workspaces = load_workspaces(),
        frontmatter = {
          enabled = false,
        },
      }
    end,
  },
}
