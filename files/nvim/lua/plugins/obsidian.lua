-- ============================================================================
-- Obsidian.nvim generic configuration (0% PII)
-- ----------------------------------------------------------------------------
-- Private local registry path:
--   Default : ~/.local/share/nvim/obsidian-vaults.json
--             (resolved via vim.fn.stdpath("data") .. "/obsidian-vaults.json")
--   Override: NVIM_OBSIDIAN_VAULTS_FILE=/custom/path/obsidian-vaults.json
--             or NVIM_OBSIDIAN_VAULTS="name=/path/to/vault;..."
--   Command : :ObsidianVaultsEdit (<leader>oE)
-- Guardrail : chmod 600, never committed to git or captured by `anx`.
-- ============================================================================

local registry_path = vim.env.NVIM_OBSIDIAN_VAULTS_FILE
  and vim.fn.expand(vim.env.NVIM_OBSIDIAN_VAULTS_FILE)
  or (vim.fn.stdpath("data") .. "/obsidian-vaults.json")

-- Minimal neutral defaults (everything can be overridden from JSON)
local BASE_OBSIDIAN_OPTS = {
  legacy_commands = false,
  picker = { name = "snacks.picker" },
  ui = { enable = false },
  cache = { enabled = true },
  sync = { enabled = false },
}

local BASE_META = {
  note_id_format = "slug", -- "timestamp_slug" | "date_slug" | "slug"
  readonly_dirs = {},
  shortcuts = {},
  cli = nil,
}

local REGISTRY_BOILERPLATE = {
  "{",
  '  "defaults": {',
  '    "obsidian": {',
  '      "notes_subdir": "00_Inbox",',
  '      "new_notes_location": "notes_subdir",',
  '      "frontmatter": { "enabled": false },',
  '      "link": { "style": "wiki", "format": "absolute" },',
  '      "picker": { "name": "snacks.picker" },',
  '      "ui": { "enable": false },',
  '      "cache": { "enabled": true },',
  '      "sync": { "enabled": false },',
  '      "daily_notes": {',
  '        "folder": "20_Areas/20_Cadence/Daily",',
  '        "date_format": "%Y-%m-%d"',
  "      },",
  '      "templates": {',
  '        "folder": "_system/templates/templater",',
  '        "date_format": "%Y-%m-%d",',
  '        "time_format": "%H:%M"',
  "      },",
  '      "attachments": {',
  '        "folder": "./assets"',
  "      },",
  '      "file": {',
  '        "ignore_filters": [',
  '          "^_system/exports/",',
  '          "^_system/logs/",',
  '          "^_system/agent%-runs/",',
  '          "^_system/externals/",',
  '          "^%.obsidian%-mobile/",',
  '          "^%.trash/"',
  "        ]",
  "      }",
  "    },",
  '    "meta": {',
  '      "note_id_format": "timestamp_slug",',
  '      "readonly_dirs": ["40_Sources"],',
  '      "shortcuts": {',
  '        "index": "index.md",',
  '        "inbox": "00_Inbox/INBOX-TRIAGE.base",',
  '        "attention": "_system/ATTENTION-QUEUE.base",',
  '        "tasks": "_system/TASKS-MASTER.base"',
  "      },",
  '      "cli": {',
  '        "python": "python3 -B",',
  '        "script": "_system/scripts/knowledgeos/vault_cli.py",',
  '        "commands": {',
  '          "validate": "--vault-root . validate --strict --portable-links",',
  '          "reconcile": "--vault-root . reconcile --check"',
  "        }",
  "      }",
  "    }",
  "  },",
  '  "vaults": [',
  "    {",
  '      "name": "default",',
  '      "path": "~/path/to/vault",',
  '      "default": true',
  "    }",
  "  ]",
  "}",
}

local function ensure_registry_boilerplate()
  if vim.fn.filereadable(registry_path) == 1 then
    return
  end
  vim.fn.mkdir(vim.fn.fnamemodify(registry_path, ":h"), "p")
  vim.fn.writefile(REGISTRY_BOILERPLATE, registry_path)
  pcall(vim.uv.fs_chmod, registry_path, tonumber("600", 8))
end

local function is_present(v)
  return v ~= nil and v ~= vim.NIL and v ~= ""
end

local function is_table(v)
  return type(v) == "table" and v ~= vim.NIL
end

local function sanitize_json_nil(tbl)
  if not is_table(tbl) then
    return nil
  end
  local out = {}
  for k, v in pairs(tbl) do
    if v == vim.NIL then
      out[k] = nil
    elseif is_table(v) then
      out[k] = sanitize_json_nil(v)
    else
      out[k] = v
    end
  end
  return out
end

local function slugify(title)
  return title
    :lower()
    :gsub("[%s_]+", "-")
    :gsub("[^a-z0-9%-]", "")
    :gsub("%-+", "-")
    :gsub("^%-", "")
    :gsub("%-$", "")
end

--- Load defaults and vaults from private JSON (or NVIM_OBSIDIAN_VAULTS="a=/p1;b=/p2").
local function load_registry()
  local doc = { defaults = {}, vaults = {} }

  local env_spec = vim.env.NVIM_OBSIDIAN_VAULTS
  if is_present(env_spec) then
    for pair in string.gmatch(env_spec, "[^;]+") do
      local name, path = pair:match("^%s*([^=]+)%s*=%s*(.+)%s*$")
      if name and path then
        table.insert(doc.vaults, { name = name, path = path })
      end
    end
  else
    ensure_registry_boilerplate()
    if vim.fn.filereadable(registry_path) == 1 then
      local ok, decoded = pcall(vim.json.decode, table.concat(vim.fn.readfile(registry_path), "\n"))
      if ok and is_table(decoded) then
        if vim.islist(decoded) then
          doc.vaults = decoded
        else
          doc.defaults = is_table(decoded.defaults) and decoded.defaults or {}
          doc.vaults = is_table(decoded.vaults) and decoded.vaults or {}
        end
      else
        vim.schedule(function()
          vim.notify("Obsidian: invalid JSON in " .. registry_path, vim.log.levels.WARN)
        end)
      end
    end
  end

  local default_obs = vim.tbl_deep_extend(
    "force",
    {},
    BASE_OBSIDIAN_OPTS,
    sanitize_json_nil(doc.defaults.obsidian) or {}
  )

  local default_meta = vim.tbl_deep_extend(
    "force",
    {},
    BASE_META,
    is_table(doc.defaults.meta) and doc.defaults.meta or {}
  )

  local workspaces = {}
  local meta_by_name = {}

  for _, entry in ipairs(doc.vaults) do
    if is_table(entry) and is_present(entry.name) and is_present(entry.path) then
      local expanded = vim.fn.expand(entry.path)
      if vim.fn.isdirectory(expanded) == 1 then
        local ws = {
          name = entry.name,
          path = expanded,
          overrides = sanitize_json_nil(entry.obsidian),
        }

        local ws_meta = vim.tbl_deep_extend(
          "force",
          {},
          default_meta,
          is_table(entry.meta) and entry.meta or {}
        )
        -- Allow disabling `cli` or `shortcuts` completely via `null` in JSON
        if is_table(entry.meta) and entry.meta.cli == vim.NIL then
          ws_meta.cli = nil
        end
        if is_table(entry.meta) and entry.meta.shortcuts == vim.NIL then
          ws_meta.shortcuts = {}
        end

        meta_by_name[entry.name] = ws_meta
        if entry.default then
          table.insert(workspaces, 1, ws)
        else
          table.insert(workspaces, ws)
        end
      end
    end
  end

  return default_obs, workspaces, meta_by_name
end

local default_obs_opts, workspaces, meta_by_name = load_registry()

-- Always available, even before registering the first vault
vim.api.nvim_create_user_command("ObsidianVaultsEdit", function()
  ensure_registry_boilerplate()
  vim.cmd.edit(vim.fn.fnameescape(registry_path))
end, { desc = "Edit private local Obsidian vaults registry (" .. registry_path .. ")" })

if #workspaces == 0 then
  return {}
end

local function active_workspace()
  local obs = _G.Obsidian
  if obs and obs.workspace then
    local name = obs.workspace.name
    local root = obs.dir or obs.workspace.root or obs.workspace.path
    if name and root then
      return name, tostring(root)
    end
  end
  return workspaces[1].name, workspaces[1].path
end

local function active_meta()
  local name = active_workspace()
  return meta_by_name[name] or BASE_META
end

local function open_shortcut(key)
  return function()
    local name, root = active_workspace()
    local shortcuts = active_meta().shortcuts
    local rel = is_table(shortcuts) and shortcuts[key] or nil
    if not is_present(rel) then
      return vim.notify("Shortcut '" .. key .. "' not configured in " .. name, vim.log.levels.INFO)
    end
    local target = root .. "/" .. rel
    if vim.fn.filereadable(target) == 0 then
      return vim.notify("Missing in " .. name .. ": " .. rel, vim.log.levels.WARN)
    end
    vim.cmd.edit(vim.fn.fnameescape(target))
  end
end

local function pick_active_shortcut()
  local name, root = active_workspace()
  local shortcuts = active_meta().shortcuts
  local items = {}
  if is_table(shortcuts) then
    for k, v in pairs(shortcuts) do
      if is_present(v) then
        table.insert(items, { key = k, rel = v })
      end
    end
  end
  table.sort(items, function(a, b) return a.key < b.key end)
  if #items == 0 then
    return vim.notify("No shortcuts configured in " .. name, vim.log.levels.INFO)
  end
  vim.ui.select(items, {
    prompt = "Shortcuts (" .. name .. "):",
    format_item = function(item) return item.key .. "  ->  " .. item.rel end,
  }, function(choice)
    if choice then
      vim.cmd.edit(vim.fn.fnameescape(root .. "/" .. choice.rel))
    end
  end)
end

local function run_cli_command(cmd_key)
  return function()
    local name, root = active_workspace()
    local cli = active_meta().cli
    if not is_table(cli) or not is_present(cli.script) then
      return vim.notify("No CLI configured in " .. name, vim.log.levels.INFO)
    end
    local args = is_table(cli.commands) and cli.commands[cmd_key] or nil
    if not is_present(args) then
      return vim.notify("Command '" .. cmd_key .. "' not configured in " .. name, vim.log.levels.INFO)
    end
    local script = root .. "/" .. cli.script
    if vim.fn.filereadable(script) == 0 then
      return vim.notify("Script not found: " .. cli.script, vim.log.levels.WARN)
    end
    local runner = is_present(cli.python) and cli.python or "python3 -B"
    local cmd = string.format("%s %s %s", runner, vim.fn.shellescape(script), args)
    Snacks.terminal(cmd, {
      cwd = root,
      win = { position = "bottom", height = 0.35 },
      auto_close = false,
    })
  end
end

local function pick_cli_command()
  local name = active_workspace()
  local cli = active_meta().cli
  local keys = {}
  if is_table(cli) and is_table(cli.commands) then
    for k, v in pairs(cli.commands) do
      if is_present(v) then
        table.insert(keys, k)
      end
    end
  end
  table.sort(keys)
  if #keys == 0 then
    return vim.notify("No CLI commands configured in " .. name, vim.log.levels.INFO)
  end
  vim.ui.select(keys, { prompt = "Vault CLI (" .. name .. "):" }, function(choice)
    if choice then
      run_cli_command(choice)()
    end
  end)
end

local function switch_vault_and_jump()
  local current = active_workspace()
  vim.ui.select(workspaces, {
    prompt = "Switch Vault:",
    format_item = function(ws)
      return ((ws.name == current) and "● " or "  ") .. ws.name
    end,
  }, function(choice)
    if not choice then
      return
    end
    vim.cmd("Obsidian workspace " .. vim.fn.fnameescape(choice.name))
    vim.schedule(function()
      vim.cmd("Obsidian quick_switch")
    end)
  end)
end

-- Generate lazy-load events and READ-ONLY patterns from each vault's JSON config
local lazy_events = {}
local readonly_patterns = {}
for _, ws in ipairs(workspaces) do
  table.insert(lazy_events, "BufReadPre " .. ws.path .. "/*.md")
  table.insert(lazy_events, "BufNewFile " .. ws.path .. "/*.md")
  table.insert(lazy_events, "BufReadPre " .. ws.path .. "/**/*.md")
  table.insert(lazy_events, "BufNewFile " .. ws.path .. "/**/*.md")

  local ws_meta = meta_by_name[ws.name]
  if ws_meta and is_table(ws_meta.readonly_dirs) then
    for _, dir in ipairs(ws_meta.readonly_dirs) do
      if is_present(dir) then
        local clean = dir:gsub("^/+", ""):gsub("/+$", "")
        table.insert(readonly_patterns, ws.path .. "/" .. clean .. "/*")
        table.insert(readonly_patterns, ws.path .. "/" .. clean .. "/**/*")
      end
    end
  end
end

-- Build final opts dynamically from JSON
local plugin_opts = vim.tbl_deep_extend("force", {}, default_obs_opts, {
  workspaces = workspaces,
  note_id_func = function(title)
    local fmt = active_meta().note_id_format
    local slug = (title and title ~= "") and slugify(title) or "capture"
    if fmt == "timestamp_slug" then
      return os.date("%Y-%m-%d-%H%M%S") .. "-" .. slug
    elseif fmt == "date_slug" then
      return os.date("%Y-%m-%d") .. "-" .. slug
    end
    return slug
  end,
})

return {
  {
    "obsidian-nvim/obsidian.nvim",
    version = "*",
    lazy = true,
    cmd = { "Obsidian" },
    event = lazy_events,
    ---@module 'obsidian'
    ---@type obsidian.config
    opts = plugin_opts,

    init = function()
      local group = vim.api.nvim_create_augroup("ObsidianVaultGuardrails", { clear = true })

      if #readonly_patterns > 0 then
        vim.api.nvim_create_autocmd("BufReadPost", {
          group = group,
          pattern = readonly_patterns,
          callback = function(ev)
            vim.bo[ev.buf].readonly = true
            vim.bo[ev.buf].modifiable = false
            vim.notify("Vault guardrail: buffer opened in READ-ONLY mode", vim.log.levels.INFO)
          end,
        })
      end

      vim.api.nvim_create_autocmd("User", {
        group = group,
        pattern = "ObsidianNoteEnter",
        callback = function(ev)
          vim.keymap.set("n", "gf", function()
            local ok, link = pcall(require("obsidian.api").cursor_link)
            if ok and link then
              vim.cmd("Obsidian follow_link")
            else
              vim.cmd("normal! gf")
            end
          end, { buffer = ev.buf, desc = "Follow Obsidian link or fallback gf" })
        end,
      })
    end,

    keys = {
      -- Vault management
      { "<leader>ow", "<cmd>Obsidian workspace<cr>", desc = "Switch Vault Workspace" },
      { "<leader>oW", switch_vault_and_jump, desc = "Switch Vault & Quick Switch" },
      { "<leader>oE", "<cmd>ObsidianVaultsEdit<cr>", desc = "Edit Private Vaults JSON" },

      -- Navigation and capture
      { "<leader>oo", "<cmd>Obsidian quick_switch<cr>", desc = "Quick Switch" },
      { "<leader>os", "<cmd>Obsidian search<cr>", desc = "Search Active Vault" },
      { "<leader>on", "<cmd>Obsidian new<cr>", desc = "New Note" },
      { "<leader>ot", "<cmd>Obsidian today<cr>", desc = "Daily Note (Today)" },
      { "<leader>ob", "<cmd>Obsidian backlinks<cr>", desc = "Backlinks" },
      { "<leader>ol", "<cmd>Obsidian links<cr>", desc = "Outgoing Links" },
      { "<leader>op", "<cmd>Obsidian properties<cr>", desc = "Properties Picker" },
      { "<leader>o#", "<cmd>Obsidian tags<cr>", desc = "Tags Picker" },
      { "<leader>oc", "<cmd>Obsidian toc<cr>", desc = "Table of Contents" },
      { "<leader>oT", "<cmd>Obsidian template<cr>", desc = "Insert Template" },
      { "<leader>oP", "<cmd>Obsidian paste_img<cr>", desc = "Paste Image" },
      { "<leader>oR", "<cmd>Obsidian rebuild_cache<cr>", desc = "Rebuild Cache" },
      { "<leader>oO", "<cmd>Obsidian open<cr>", desc = "Open in Obsidian App" },
      { "<leader>oe", "<cmd>Obsidian extract_note<cr>", mode = "v", desc = "Extract Selection to Note" },

      -- Dynamic shortcuts (per-vault in JSON)
      { "<leader>oS", pick_active_shortcut, desc = "Pick Active Vault Shortcut" },
      { "<leader>oi", open_shortcut("index"), desc = "Open Active Vault Index" },
      { "<leader>oI", open_shortcut("inbox"), desc = "Open Active Vault Inbox" },
      { "<leader>oa", open_shortcut("attention"), desc = "Open Active Vault Attention" },
      { "<leader>ok", open_shortcut("tasks"), desc = "Open Active Vault Tasks" },

      -- Dynamic CLI commands (per-vault in JSON)
      { "<leader>oC", pick_cli_command, desc = "Pick Active Vault CLI Command" },
      { "<leader>ov", run_cli_command("validate"), desc = "Run Active Vault Validate" },
      { "<leader>or", run_cli_command("reconcile"), desc = "Run Active Vault Reconcile" },
    },
  },

  {
    "folke/which-key.nvim",
    optional = true,
    opts = {
      spec = {
        { "<leader>o", group = "obsidian", icon = "󰠮 " },
      },
    },
  },

  {
    "saghen/blink.cmp",
    opts = {
      sources = {
        per_filetype = {
          markdown = { "lsp", "path", "snippets", "buffer" },
        },
      },
    },
  },
}
