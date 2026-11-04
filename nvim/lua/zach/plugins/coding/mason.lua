    callback(true)
    return
  end

  installs[name] = { callback }
  local function complete(success)
    local callbacks = installs[name]
    installs[name] = nil
    if not success then
      vim.notify("Mason installation failed: " .. name, vim.log.levels.ERROR)
    end
    for _, done in ipairs(callbacks) do
      done(success)
    end
  end

  local ok, handle = pcall(function()
    return package:install()
  end)
  if not ok or not handle then
    complete(false)
    return
  end
  handle:once("closed", vim.schedule_wrap(function()
    complete(package:is_installed())
  end))
end

local function install_packages(registry, packages, callback)
  if #packages == 0 then
    callback(true)
    return
  end

  local remaining, success = #packages, true
  for _, name in ipairs(packages) do
    install_package(registry, name, function(installed)
      success = success and installed
      remaining = remaining - 1
      if remaining == 0 then
        callback(success)
      end
    end)
  end
end

local function configure_server(server)
  local config = type(server.config) == "function" and server.config() or vim.deepcopy(server.config or {})

  if server.package and not config.cmd then
    -- Bypass inactive mise shims while preserving each server's default arguments.
    local default_cmd = vim.lsp.config[server.name].cmd
    if type(default_cmd) == "table" then
      local cmd = vim.deepcopy(default_cmd)
      local binary = mason_path("bin", vim.fs.basename(cmd[1]))
      if vim.fn.executable(binary) == 1 then
        cmd[1] = binary
        config.cmd = cmd
      end
    end
  elseif not server.package and type(config.cmd) == "table" and vim.fn.executable(config.cmd[1]) == 0 then
    vim.notify("LSP executable not found: " .. config.cmd[1], vim.log.levels.ERROR)
    return false
  end

  vim.lsp.config(server.name, config)
  return true
end

local state = {}

local function setup_language(filetype)
  local language = LANGUAGES[filetype]
  if not language or state[language] then
    return
  end
  state[language] = "pending"

  local packages = {}
  for _, server in ipairs(language.servers) do
    if server.package then
      table.insert(packages, server.package)
    end
  end

  local registry = require("mason-registry")
  registry.refresh(function()
    -- Editors can start while auxiliary formatters, linters, or debuggers install.
    install_packages(registry, language.tools or {}, function() end)
    install_packages(registry, packages, function(success)
      if success then
        local names = {}
        for _, server in ipairs(language.servers) do
          if not configure_server(server) then
            success = false
            break
          end
          table.insert(names, server.name)
        end
        if success then
          vim.lsp.enable(names)
        end
      end
      state[language] = success and "ready" or nil
    end)
  end)
end

return {
  -- Mason recommends initializing at startup; only installations remain lazy.
  { "mason-org/mason.nvim", opts = {} },
  { "Decodetalkers/csharpls-extended-lsp.nvim", lazy = true },
  {
    "neovim/nvim-lspconfig",
    ft = vim.tbl_keys(LANGUAGES),
    dependencies = { "mason-org/mason.nvim" },
    config = function()
      vim.api.nvim_create_autocmd("LspAttach", {
        group = vim.api.nvim_create_augroup("coding_lsp_keymaps", { clear = true }),
        callback = function(args)
          vim.keymap.set("n", "gd", vim.lsp.buf.definition, { buffer = args.buf, desc = "Go to definition" })
        end,
      })

      vim.api.nvim_create_autocmd("FileType", {
        group = vim.api.nvim_create_augroup("coding_lazy_lsp", { clear = true }),
        pattern = vim.tbl_keys(LANGUAGES),
        callback = function(args)
