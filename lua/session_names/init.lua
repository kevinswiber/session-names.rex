-- Name new sessions, and offer existing sessions when the Rex app opens.
--
-- "New Session…" asks for a name, a path, or a directory from a list. An empty
-- answer keeps the server's generated name until the first pane's shell changes
-- directory, then the session takes that directory's name. The shell hooks
-- report the first directory change and offer the launch picker.
local M = {}

local defaults = {
  key = "cmd+n", -- key for New Session…; false to bind nothing
  dir_roots = {}, -- folders whose subfolders are offered as directories (e.g. { "~/projects" })
  share_projects = false, -- offer this host’s directories and first-cd naming to remote sessions
  zoxide = true, -- also offer zoxide's directories, most used first
  max_dirs = 1500, -- most directories to list (Rex allows 2,000 items)
  launch_picker = true, -- offer existing sessions when the app opens
  launch_window_ms = 15000, -- how soon after the app connects its session counts as the launch one
}

local function copy_defaults()
  local out = {}
  for k, v in pairs(defaults) do
    if type(v) == "table" then
      local t = {}
      for i = 1, #v do
        t[i] = v[i]
      end
      out[k] = t
    else
      out[k] = v
    end
  end
  return out
end

M.options = copy_defaults()

local windows = package.config:sub(1, 1) == "\\"
local function normalize(path)
  return windows and path:gsub("\\", "/") or path
end
local home = normalize(assert(os.getenv(windows and "USERPROFILE" or "HOME")))

-- Pass paths as data, including when the user types a path into the picker.
local function powershell(script, path)
  return rex.exec(
    { "pwsh.exe", "-NoLogo", "-NoProfile", "-NonInteractive", "-Command", script },
    { env = { REX_DIRECTORY = path }, timeout = 5 }
  )
end
local state_home = os.getenv("XDG_STATE_HOME")
if not state_home or state_home == "" then
  state_home = home .. "/.local/state"
end
-- One file per pane whose first directory change names its session.
M.pending = state_home .. "/rex/session-autoname"
-- One file per app connection that has already been offered the picker.
M.launched = state_home .. "/rex/session-launch"

local function call(method, args)
  local result, err = rex.call(method, args or {})
  if not result then
    error(err, 0)
  end
  return result
end

local function id_suffix(id, kind)
  local suffix = type(id) == "string" and id:match("^" .. kind .. ":([%da-f%-]+)$")
  if suffix and #suffix == 36 then
    return suffix
  end
end

-- Rex IDs are UUIDv7, so the first 48 bits are the creation time in ms.
local function created_ms(id)
  if type(id) ~= "string" then
    return nil
  end
  local high, low = id:match(":(%x%x%x%x%x%x%x%x)%-(%x%x%x%x)")
  if not high then
    return nil
  end
  return tonumber(high .. low, 16)
end

local function trim(text)
  return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- Directories already created by this config load, so repeat calls skip mkdir.
local made_dirs = {}

local function ensure_dir(path)
  if made_dirs[path] then
    return
  end
  local result
  if windows then
    result = powershell("[void][IO.Directory]::CreateDirectory($env:REX_DIRECTORY)", path)
  else
    result = rex.exec({ "/bin/mkdir", "-p", path }, { timeout = 5 })
  end
  if not result or not result.ok then
    error("Could not create " .. path, 0)
  end
  made_dirs[path] = true
end

-- Whether a file exists, checked without starting a process.
function M.file_exists(path)
  local file = io.open(path, "r")
  if not file then
    return false
  end
  file:close()
  return true
end

-- The first of paths that exists, else what `command -v name` finds in a
-- login shell. Results are kept until the next setup(): the server's PATH may
-- not include the tool, and the login-shell fallback is slow.
local found_bins = {}
local function find_bin(name, paths)
  if found_bins[name] ~= nil then
    return found_bins[name] or nil
  end
  for _, path in ipairs(paths) do
    if M.file_exists(path) then
      found_bins[name] = path
      return path
    end
  end
  local found = rex.exec({ "/bin/sh", "-lc", "command -v " .. name }, { timeout = 3 })
  local path = found and found.ok and trim(found.stdout) or ""
  found_bins[name] = path ~= "" and path or false
  return found_bins[name] or nil
end

local function write_file(path, text)
  local file = assert(io.open(path, "w"))
  assert(file:write(text))
  assert(file:close())
end

local function read_file(path)
  local file = io.open(path, "r")
  if not file then
    return nil
  end
  local text = file:read("*l")
  file:close()
  return text
end

local function mark_pending(block_id, session_id)
  local suffix = assert(id_suffix(block_id, "block"), "A Rex pane is required")
  ensure_dir(M.pending)
  write_file(M.pending .. "/" .. suffix, session_id .. "\n")
end

local function clear_pending(block_id)
  local suffix = id_suffix(block_id, "block")
  if suffix then
    os.remove(M.pending .. "/" .. suffix)
  end
end

local function unique_label(base, except_id, sessions)
  local taken = {}
  for _, session in ipairs(sessions or call("session.list").sessions or {}) do
    if session.session_id ~= except_id then
      taken[session.label] = true
    end
  end
  local label, n = base, 2
  while taken[label] do
    label = base .. "-" .. n
    n = n + 1
  end
  return label
end

local function tilde(path)
  if path == home then
    return "~"
  end
  if path:sub(1, #home + 1) == home .. "/" then
    return "~" .. path:sub(#home + 1)
  end
  return path
end

local function expand_home(path)
  if path == "~" then
    return home
  end
  if path:sub(1, 2) == "~/" then
    return home .. path:sub(2)
  end
  return path
end

local function find_zoxide()
  if windows then
    return "zoxide.exe"
  end
  return find_bin("zoxide", {
    "/opt/homebrew/bin/zoxide",
    "/usr/local/bin/zoxide",
    home .. "/.local/bin/zoxide",
    home .. "/.cargo/bin/zoxide",
    home .. "/.nix-profile/bin/zoxide",
    "/usr/bin/zoxide",
  })
end

-- Avoid /Applications/Rex.app/Contents/MacOS/rex: on case-insensitive macOS
-- volumes that matches the GUI binary "Rex", not the CLI.
local function find_rex()
  return find_bin("rex", {
    home
      .. "/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex",
    "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex",
    home .. "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex",
    "/opt/homebrew/bin/rex",
    "/usr/local/bin/rex",
    home .. "/.local/bin/rex",
    "/usr/bin/rex",
  })
end

-- Directories to offer: zoxide's list, most used first, then each root's subfolders.
local function candidate_dirs()
  local dirs, seen = {}, { [home] = true }
  local function add(path)
    path = normalize(trim(path)):gsub("/+$", "")
    if path ~= "" and not seen[path] and #dirs < M.options.max_dirs then
      seen[path] = true
      dirs[#dirs + 1] = path
    end
  end
  local zoxide = M.options.zoxide and find_zoxide()
  local listed = zoxide and rex.exec({ zoxide, "query", "--list" }, { timeout = 3 })
  if listed and listed.ok then
    for line in listed.stdout:gmatch("[^\n]+") do
      add(line)
    end
  end
  for _, root in ipairs(M.options.dir_roots or {}) do
    local result
    if windows then
      result = powershell(
        [[Get-ChildItem -LiteralPath $env:REX_DIRECTORY -Directory -Exclude '.*' |
        ForEach-Object FullName]],
        expand_home(normalize(root))
      )
    else
      result = rex.exec(
        { "/usr/bin/find", expand_home(root), "-mindepth", "1", "-maxdepth", "1", "-type", "d", "-not", "-name", ".*" },
        { timeout = 3 }
      )
    end
    if result and result.ok then
      local found = {}
      for line in result.stdout:gmatch("[^\n]+") do
        found[#found + 1] = line
      end
      table.sort(found)
      for _, path in ipairs(found) do
        add(path)
      end
    end
  end
  return dirs
end

local function looks_like_path(text)
  text = normalize(text)
  return text:match("^[~/.]") ~= nil or text:find("/", 1, true) ~= nil
end

-- Expand ~ and relative paths (from ~), and return the absolute directory.
local function resolve_dir(text)
  local path = expand_home(normalize(text))
  if windows then
    if not path:match("^%a:/") and not path:match("^//") then
      path = home .. "/" .. path
    end
    local result = powershell(
      [[if ([IO.Directory]::Exists($env:REX_DIRECTORY)) {
      [IO.DirectoryInfo]::new($env:REX_DIRECTORY).FullName
    } else { exit 1 }]],
      path
    )
    if not result or not result.ok then
      error("Not a directory: " .. text, 0)
    end
    local resolved = normalize(trim(result.stdout))
    if resolved:match("^%a:/$") then
      return resolved
    end
    return (resolved:gsub("/+$", ""))
  end
  if path:sub(1, 1) ~= "/" then
    path = home .. "/" .. path
  end
  local result = rex.exec({ "/bin/sh", "-c", 'cd -- "$1" 2>/dev/null && pwd', "sh", path }, { timeout = 3 })
  if not result or not result.ok then
    error("Not a directory: " .. text, 0)
  end
  return trim(result.stdout)
end

-- Check whether clutch.rex is managing our shell hooks and whether they are active.
-- Returns (active, state, clutch_shell_module). Falls back cleanly when used without clutch.rex.
local function shell_hook_state()
  if windows then
    return true, "inline", nil
  end
  local ok, clutch_shell = pcall(require, "clutch.manage.shell")
  if not ok or type(clutch_shell) ~= "table" or type(clutch_shell.plugin_state) ~= "function" then
    return true, "unknown", nil
  end
  local active, state = clutch_shell.plugin_state("session-names.rex")
  if state == "none" then
    return true, "unknown", nil
  end
  return active, state, clutch_shell
end

-- Ask the user whether to approve pending/changed shell hooks before creating a "Name It Later" session.
local function maybe_approve_shell_hook(hook_state, clutch_shell)
  if not clutch_shell or (hook_state ~= "pending" and hook_state ~= "changed") then
    return {}
  end
  local verb = hook_state == "changed" and "updated & paused" or "not approved yet"
  local decision, reason, detail = rex.ui.pick({
    title = "Shell hook is " .. verb,
    placeholder = "Name It Later uses a shell hook to detect your first cd",
    items = {
      {
        id = "approve",
        title = "Approve Shell Hooks & Continue",
        subtitle = "Pin SHA-256 and enable in clutch.rex (takes effect in new shells)",
        icon = "gear",
      },
      {
        id = "skip",
        title = "Continue Without Auto-Naming",
        subtitle = "Keep Rex's generated session name (shell hook stays disabled)",
        icon = "tag",
      },
    },
  })
  if decision == nil then
    if reason == "cancelled" then
      return nil
    end
    error("Could not prompt for shell hook approval: " .. (detail or reason or "no answer"), 0)
  end
  if decision == "approve" then
    local ok, err = clutch_shell.approve("session-names.rex")
    if not ok then
      error("Could not approve shell hooks: " .. tostring(err), 0)
    end
    return {}
  end
  return { skip_autoname = true }
end

-- Ask for a name or a directory. Returns a table with label and/or dir,
-- {} to name the session after its first cd, { skip_autoname = true } to keep
-- Rex's default name without arming cd detection, or nil when cancelled.
local function ask_target(title)
  local hook_active, hook_state, clutch_shell = shell_hook_state()
  local later_item = {
    id = "later",
    title = "Name It Later",
    subtitle = "Use the first directory you cd into",
    icon = "clock",
  }
  if not hook_active then
    later_item.icon = "gear"
    if hook_state == "pending" then
      later_item.subtitle = "Shell hook not approved yet — select to approve"
    elseif hook_state == "changed" then
      later_item.subtitle = "Shell hook updated & paused — select to approve"
    elseif hook_state == "disabled" then
      later_item.subtitle = "Requires shell hook (currently disabled in config)"
    end
  end

  local items = { later_item }
  for _, dir in ipairs(candidate_dirs()) do
    items[#items + 1] = { id = dir, title = dir:match("([^/]+)$"), subtitle = tilde(dir), icon = "folder" }
  end
  local choice, reason, detail = rex.ui.pick({
    title = title,
    placeholder = "Type a name or path, or choose a directory",
    items = items,
    allow_other = true,
  })
  if choice == nil then
    if reason == "cancelled" then
      return nil
    end
    error("Could not ask for a session name: " .. (detail or reason or "no answer"), 0)
  end
  if choice == "later" then
    if not hook_active then
      if hook_state == "disabled" then
        return { skip_autoname = true }
      end
      return maybe_approve_shell_hook(hook_state, clutch_shell)
    end
    return {}
  end
  local text = type(choice) == "table" and trim(choice.text) or choice
  if text == "" then
    if not hook_active then
      if hook_state == "disabled" then
        return { skip_autoname = true }
      end
      return maybe_approve_shell_hook(hook_state, clutch_shell)
    end
    return {}
  end
  if type(choice) == "table" and not looks_like_path(text) then
    return { label = text }
  end
  local dir = resolve_dir(text)
  return { dir = dir, label = dir == "/" and "root" or dir:match("^(%a):/$") or dir:match("([^/]+)$") }
end

local function shell_quote(text)
  return "'" .. text:gsub("'", [['\'']]) .. "'"
end

-- Name an existing session as asked; cd its pane when a directory was chosen.
local function apply_target(session_id, block_id, target)
  if target.label then
    if block_id then
      clear_pending(block_id)
    end
    call("session.set_label", { session_id = session_id, label = unique_label(target.label, session_id) })
  elseif target.skip_autoname then
    if block_id then
      clear_pending(block_id)
    end
  elseif block_id then
    mark_pending(block_id, session_id)
  end
  if target.dir and block_id then
    local pane, err = rex.block(block_id, "com.superlogical.terminal")
    if not pane then
      error("Could not find the new pane: " .. tostring(err), 0)
    end
    local command = windows and ("Set-Location -LiteralPath '" .. target.dir:gsub("'", "''") .. "'")
      or ("cd -- " .. shell_quote(target.dir))
    pane:write({ data = command .. "\r" })
  end
end

local function app_clients()
  local apps = {}
  for _, client in ipairs(call("client.list").clients or {}) do
    if client.info and client.info.kind == "app" and client.connection_state == "connected" then
      apps[#apps + 1] = client
    end
  end
  return apps
end

-- Show a session in the app that asked, or in every connected app.
local function show_session(ctx, session_id, window_id)
  local args = { session_id = session_id, window_id = window_id }
  if ctx and ctx.client_id and (ctx.origin == "palette" or ctx.origin == "key") then
    rex.client.queue("session.select", args)
    return
  end
  for _, app in ipairs(app_clients()) do
    rex.call("client.perform", { client_id = app.client_id, action = "session.select", args = args })
  end
end

local function client_has_session(client, session_id)
  for _, sid in ipairs(client.session_ids or {}) do
    if sid == session_id then
      return true
    end
  end
  return false
end

-- Wait until the app client has attached to the new session, then give its
-- window a short beat to render before popping the picker over it.
local function wait_for_session_loaded(session_id, client_id)
  local apps = app_clients()
  if #apps == 0 then
    return false
  end
  for _ = 1, 40 do
    for _, app in ipairs(apps) do
      if (not client_id or client_id == "" or app.client_id == client_id) and client_has_session(app, session_id) then
        rex.exec({ "/bin/sleep", "0.2" }, { timeout = 2 })
        return true
      end
    end
    rex.exec({ "/bin/sleep", "0.05" }, { timeout = 2 })
    apps = app_clients()
    if #apps == 0 then
      return false
    end
  end
  return false
end

-- Launch the naming prompt in a detached CLI call so M.new_session can return
-- immediately and let rex.client.queue("session.select") switch to the new
-- session first (even when Remote Control is disabled).
local function spawn_name_picker(session_id, block_id, client_id)
  local rex_bin = find_rex()
  if not rex_bin then
    return false
  end
  local result = rex.exec({
    "/bin/sh",
    "-c",
    '("$1" --autostart=false do -s "$2" --timeout 10m name_new_session session="$2" block="$3" client="$4" >/dev/null 2>&1 </dev/null &)',
    "sh",
    rex_bin,
    session_id,
    block_id or "",
    client_id or "",
  }, { timeout = 2 })
  return result ~= nil and result.ok == true
end

-- The app's Settings > Shell > Startup command, as an argv, or nil when unset.
-- Plain words are split on spaces; anything shell-like runs through sh.
local function startup_command()
  local result = rex.exec(
    { "/usr/bin/defaults", "read", "com.superlogical.rex", "Workspace.terminalStartupCommand" },
    { timeout = 5 }
  )
  if not result or not result.ok then
    return nil
  end
  local command = trim(result.stdout)
  if command == "" then
    return nil
  end
  if command:match("^[%w%s/._+=:,@%-]+$") then
    local argv = {}
    for word in command:gmatch("%S+") do
      argv[#argv + 1] = word
    end
    return argv
  end
  return { "/bin/sh", "-c", "exec " .. command }
end

local function session_exists(session_id)
  for _, session in ipairs(call("session.list").sessions or {}) do
    if session.session_id == session_id then
      return true
    end
  end
  return false
end

-- Prompt to name a newly created session once its window has loaded.
function M.name_new_session(_, args)
  local session_id = args and args.session
  if not id_suffix(session_id, "session") then
    return
  end
  local block_id = args.block and args.block ~= "" and args.block or nil
  local client_id = args.client and args.client ~= "" and args.client or nil
  wait_for_session_loaded(session_id, client_id)
  if not session_exists(session_id) then
    return
  end
  rex.call("session.attach", { session_id = session_id })
  local target = ask_target("Name This Session") or { skip_autoname = true }
  apply_target(session_id, block_id, target)
  return { session_id = session_id, label = target.label, dir = target.dir }
end

-- On Windows pick first so Rex can start the terminal in the selected folder.
-- Install the first-cd callback only in a session created with Name It Later.
local function windows_session(ctx)
  local target = ask_target("Name This Session") or { skip_autoname = true }
  local later = not target.label and not target.skip_autoname
  local options = { cwd = target.dir }
  if later then
    ensure_dir(M.pending)
    options.shell = "none"
    options.command = {
      "pwsh.exe",
      "-NoLogo",
      "-NoExit",
      "-Command",
      [[
      $global:RexPreviousLocationAction = $ExecutionContext.SessionState.InvokeCommand.LocationChangedAction
      $ExecutionContext.SessionState.InvokeCommand.LocationChangedAction = {
        param($sender, $eventArgs)
        if ($global:RexPreviousLocationAction) { $global:RexPreviousLocationAction.Invoke($sender, $eventArgs) }
        $location = $eventArgs.NewPath
        if ($location.Provider.Name -eq 'FileSystem' -and $location.Path -ne $HOME) {
          rex --autostart=false do autoname_session "block=$env:REX_BLOCK" "dir=$($location.Path)" | Out-Null
          if ($LASTEXITCODE -eq 0) {
            $ExecutionContext.SessionState.InvokeCommand.LocationChangedAction = $global:RexPreviousLocationAction
          }
        }
      }
    ]],
    }
  end
  local label = target.label and unique_label(target.label)
  local session = call("session.create", {
    label = label,
    initial_windows = {
      {
        layout = rex.layout.block({
          flavor = "com.superlogical.terminal.shell",
          options = next(options) and options or nil,
        }),
      },
    },
  })
  local window = session.initial_windows[1]
  if later then
    mark_pending(window.block_ids[1], session.session_id)
  end
  show_session(ctx, session.session_id, window.window_id)
  return { session_id = session.session_id, label = label, dir = target.dir }
end

-- Rex forwards calls through the initiating app. Reattaching to the source
-- returns this connection's ID, even when several apps share the session.
-- Keep the first result only for the duration of this action.
local function remote_connection(ctx, expected)
  local ok, connection = pcall(function()
    if not id_suffix(ctx.client_id, "client") or not id_suffix(ctx.session_id, "session") then
      return
    end
    local me = assert(rex.client.inspect({})).client
    if me.client_id ~= ctx.client_id or me.connection_state ~= "connected" or me.info.kind ~= "app" then
      return
    end
    local server = rex.server(ctx.server)
    local instance = assert(server.call("server.status")).instance_id
    if type(instance) ~= "string" or instance == "" or (expected and instance ~= expected.instance_id) then
      return
    end
    local source = assert(server.call("session.attach", { session_id = ctx.session_id }))
    local id = source.client_id
    if
      not id_suffix(id, "client")
      or source.view.session_id ~= ctx.session_id
      or (expected and id ~= expected.client_id)
    then
      return
    end
    local inspected = assert(server.call("client.inspect", { client_id = id }))
    local app = inspected.client
    if
      app.client_id ~= id
      or app.connection_state ~= "connected"
      or app.info.kind ~= "app"
      or not me.info.platform
      or app.info.platform ~= me.info.platform
      or not client_has_session(app, ctx.session_id)
    then
      return
    end
    for _, action in ipairs(inspected.actions or {}) do
      if action.kind == "client" and action.name == "session.select" then
        return { host = server, client_id = id, instance_id = instance }
      end
    end
  end)
  if ok then
    return connection
  end
end

-- The provider runs in the session host's config. Never enumerate this
-- machine's history on behalf of a pane that belongs to a different host.
local function provider_context(ctx)
  if M.options.share_projects ~= true or ctx.server or ctx.origin ~= "api" then
    error("Project sharing requires an API call on a server with share_projects enabled.", 0)
  end
  return {
    version = 1,
    instance_id = call("server.status").instance_id,
    client_id = ctx.client_id,
    session_id = ctx.session_id,
  }
end

-- The inline PowerShell callback is specific to local Windows sessions.
-- On Unix a manual installation can source the hook without Clutch.
local function supports_later()
  if windows then
    return false
  end
  local ok, active = pcall(shell_hook_state)
  return ok and active == true
end

local function list_projects(ctx)
  local result = provider_context(ctx)
  result.dirs = candidate_dirs()
  result.name_later = supports_later()
  return result
end

-- The server creates and marks its own first pane. Never accept the ID of
-- a session or block to mark from the caller.
local function create_later(ctx, args)
  local result = provider_context(ctx)
  if
    not id_suffix(ctx.client_id, "client")
    or not id_suffix(ctx.session_id, "session")
    or args.client ~= ctx.client_id
    or args.instance ~= result.instance_id
    or not supports_later()
  then
    error("Name It Later is unavailable on this connection.", 0)
  end
  local app = call("client.inspect", { client_id = ctx.client_id }).client
  if
    app.client_id ~= ctx.client_id
    or app.info.kind ~= "app"
    or app.connection_state ~= "connected"
    or not client_has_session(app, ctx.session_id)
  then
    error("Name It Later requires an attached app.", 0)
  end
  ensure_dir(M.pending)
  local session = call("session.create", {
    initial_windows = { { layout = rex.layout.block({ flavor = "com.superlogical.terminal.shell" }) } },
  })
  local window = session.initial_windows and session.initial_windows[1]
  local block = window and window.block_ids and window.block_ids[1]
  if
    not id_suffix(session.session_id, "session")
    or session.session_id == ctx.session_id
    or not window
    or not id_suffix(window.window_id, "window")
    or not id_suffix(block, "block")
    or block == ctx.block_id
  then
    error("Could not identify the new session's first pane.", 0)
  end
  mark_pending(block, session.session_id)
  result.created = session
  return result
end

-- Rex supplies the app's client ID on this host. Only consume the reply
-- from the verified connection, and never replay client_actions.
local function remote_result(ctx, connection, action, args)
  local ok, reply = pcall(connection.host.call, "client.action", {
    action = action,
    args = args,
    session_id = ctx.session_id,
    block_id = ctx.block_id,
  })
  local result = ok and type(reply) == "table" and reply.result
  if
    type(result) ~= "table"
    or result.version ~= 1
    or result.instance_id ~= connection.instance_id
    or result.client_id ~= connection.client_id
    or result.session_id ~= ctx.session_id
  then
    return
  end
  return result
end

-- The remote plugin uses / separators on both platforms. Only a picker ID
-- can choose a cwd. Keep the exact host path out of local path resolution.
local function remote_projects(ctx, connection)
  local result = remote_result(ctx, connection, "session_names_projects")
  if not result or type(result.dirs) ~= "table" then
    return
  end
  local items, projects = {}, {}
  if result.name_later == true then
    projects.later = { later = true }
    items[1] = {
      id = "later",
      title = "Name It Later",
      subtitle = "Use the first cd on " .. ctx.server .. " (requires shell hook)",
      icon = "clock",
    }
  end
  local limit = math.min(#items + M.options.max_dirs, 1999)
  for _, dir in ipairs(result.dirs) do
    if #items >= limit then
      break
    end
    if type(dir) == "string" and (dir:match("^/") or dir:match("^%a:/")) and not dir:find("%c") then
      local title = trim(dir:match("([^/]+)$") or "")
      if title ~= "" and title ~= "." and title ~= ".." then
        local id = "dir_" .. (#items + 1)
        projects[id] = { label = title, dir = dir }
        items[#items + 1] = { id = id, title = title, subtitle = dir, icon = "folder" }
      end
    end
  end
  if #items > 0 then
    table.insert(items, 1, { id = "default", title = "Use Server Defaults", icon = "terminal" })
    return items, projects
  end
end

local function ask_remote(ctx, connection)
  local title = "New Session on " .. ctx.server
  local items, projects = remote_projects(ctx, connection)
  if not items or not projects then
    local text, reason, detail = rex.ui.input({
      title = title,
      placeholder = "Session name (leave blank for the default)",
      confirm = "Create Session",
    })
    return text and { label = text }, reason, detail
  end
  local choice, reason, detail = rex.ui.pick({
    title = title,
    placeholder = "Type a session name or choose a project",
    items = items,
    allow_other = true,
  })
  if choice == nil then
    return nil, reason, detail
  end
  if choice == "default" then
    return { label = "" }
  end
  if type(choice) == "table" and type(choice.text) == "string" then
    return { label = choice.text }
  end
  if not projects[choice] then
    error("Unknown project. No session was created.", 0)
  end
  return projects[choice]
end

local function remote_session(ctx)
  local initial = remote_connection(ctx)
  if not initial then
    rex.client.queue("session.new")
    return
  end

  local target, reason, detail = ask_remote(ctx, initial)
  if not target then
    if reason == "cancelled" then
      return
    end
    if reason == "unsupported" then
      rex.client.queue("session.new")
      return
    end
    error("Could not ask for a remote session name: " .. (detail or reason or "no answer"), 0)
  end
  local name, dir = trim(target.label or ""), target.dir
  if not target.later and name == "" then
    rex.client.queue("session.new")
    return
  end
  if not target.later and not dir and (looks_like_path(name) or name:find("\\", 1, true) or name:match("^%a:")) then
    error("Enter a session name. Typed remote paths are not supported.", 0)
  end

  local connection = remote_connection(ctx, initial)
  if not connection then
    error("Could not verify the connection to " .. ctx.server .. ". No session was created. Try again.", 0)
  end
  local host = connection.host
  local listed, list = pcall(host.call, "session.list")
  if not listed or not list then
    error("Could not list sessions on " .. ctx.server .. ". No session was created. Try again.", 0)
  end
  -- Even a timeout may have created the session. Never queue another one.
  local label, session
  local hint = "Check the session sidebar on " .. ctx.server .. " before trying again."
  if target.later then
    local result = remote_result(ctx, connection, "session_names_create_later", {
      client = initial.client_id,
      instance = initial.instance_id,
    })
    session = result and result.created
    if
      type(session) ~= "table"
      or not id_suffix(session.session_id, "session")
      or session.session_id == ctx.session_id
    then
      error("Could not confirm creation with Name It Later. " .. hint, 0)
    end
    for _, existing in ipairs(list.sessions or {}) do
      if existing.session_id == session.session_id then
        error("Name It Later returned an existing session. " .. hint, 0)
      end
    end
  else
    label = unique_label(name, nil, list.sessions or {})
    hint = "Look for “" .. label .. "” on " .. ctx.server .. " in the session sidebar."
    local ok, created = pcall(host.call, "session.create", {
      label = label,
      initial_windows = {
        {
          layout = rex.layout.block({
            flavor = "com.superlogical.terminal.shell",
            options = dir and { cwd = dir } or nil,
          }),
        },
      },
    })
    if not ok or not created or not id_suffix(created.session_id, "session") then
      error("Could not confirm creation. " .. hint, 0)
    end
    session = created
  end
  local window = type(session.initial_windows) == "table" and session.initial_windows[1]
  if type(window) ~= "table" or not id_suffix(window.window_id, "window") then
    error("Session created but Rex did not return its first window. " .. hint, 0)
  end
  local current = remote_connection(ctx, initial)
  if not current then
    error("Session created but the app connection could not be verified. " .. hint, 0)
  end
  local selected, reply = pcall(current.host.call, "client.perform", {
    client_id = initial.client_id,
    action = "session.select",
    args = { session_id = session.session_id, window_id = window.window_id },
    timeout_ms = 4000,
  })
  if not selected or not reply or reply.performed_by ~= initial.client_id then
    error("Session created but selection unconfirmed. " .. hint .. " Check Remote Control.", 0)
  end
  return { session_id = session.session_id, label = label, dir = dir }
end

function M.new_session(ctx)
  -- A remote session belongs to another server, but the startup command,
  -- pending markers and detached naming CLI all use the local machine.
  if ctx and ctx.server ~= nil then
    if not ctx.client_id or (ctx.origin ~= "key" and ctx.origin ~= "palette") then
      error("To create a remote session, use New Session in the Rex app.", 0)
    end
    return remote_session(ctx)
  end

  if windows then
    return windows_session(ctx)
  end
  local command = startup_command()
  local options = command and { command = command } or nil
  local session = call("session.create", {
    initial_windows = {
      {
        layout = rex.layout.block({
          flavor = "com.superlogical.terminal.shell",
          options = options,
        }),
      },
    },
  })
  local window = session.initial_windows and session.initial_windows[1] or {}
  local block_id = window.block_ids and window.block_ids[1]
  -- Mark pending before prompting so the new shell's first prompt skips the
  -- launch picker; cancelling clears the marker so cd won't rename it.
  if block_id then
    mark_pending(block_id, session.session_id)
  end
  show_session(ctx, session.session_id, window.window_id)
  if ctx and ctx.client_id and (ctx.origin == "palette" or ctx.origin == "key") then
    if spawn_name_picker(session.session_id, block_id, ctx.client_id) then
      return { session_id = session.session_id }
    end
  else
    wait_for_session_loaded(session.session_id)
  end
  local target = ask_target("Name This Session") or { skip_autoname = true }
  apply_target(session.session_id, block_id, target)
  return { session_id = session.session_id, label = target.label, dir = target.dir }
end

-- Called by the shell hook when a pane changes directory.
function M.autoname(_, args)
  local block_id, dir = args.block, args.dir
  local suffix = id_suffix(block_id, "block")
  if not suffix or type(dir) ~= "string" then
    return
  end
  local marker = M.pending .. "/" .. suffix
  local session_id = read_file(marker)
  if not session_id then
    return
  end
  dir = normalize(dir):gsub("/+$", "")
  -- Going home isn't a choice of project; wait for a real directory.
  if dir == "" or dir == home then
    return { waiting = true }
  end
  os.remove(marker)
  local base = dir:match("([^/]+)$")
  local label = unique_label(base, session_id)
  local ok, err = rex.call("session.set_label", { session_id = session_id, label = label })
  if not ok then
    error(err, 0)
  end
  return { session_id = session_id, label = label }
end

-- Called by the shell hook at a new shell's first prompt. When the Rex app
-- has just opened and made a fresh session, offer the existing sessions.
function M.launch(ctx, args)
  if not M.options.launch_picker then
    return
  end
  local block_id, session_id = args.block, ctx.session_id
  if not id_suffix(block_id, "block") or not id_suffix(session_id, "session") then
    return
  end
  local session_ms = created_ms(session_id)
  local now_ms = os.time() * 1000
  if not session_ms or now_ms - session_ms > 60000 then
    return
  end

  -- Only a session with this pane alone, made just after an app connected.
  local view = call("session.view", { session_id = session_id })
  local panes = 0
  for _, tab in ipairs(view.windows or {}) do
    for _, layer in ipairs(tab.layers or {}) do
      for _, pane in ipairs(layer.blocks or {}) do
        panes = panes + 1
        if pane.block_id ~= block_id then
          return
        end
      end
    end
  end
  if panes ~= 1 then
    return
  end
  local launching
  for _, app in ipairs(app_clients()) do
    local connected = created_ms(app.client_id)
    if connected and session_ms >= connected and session_ms - connected <= M.options.launch_window_ms then
      launching = app
    end
  end
  if not launching then
    return
  end
  ensure_dir(M.launched)
  local guard = M.launched .. "/" .. id_suffix(launching.client_id, "client")
  if read_file(guard) then
    return
  end
  write_file(guard, session_id .. "\n")

  local items = {}
  for _, session in ipairs(call("session.list").sessions or {}) do
    if session.session_id ~= session_id then
      items[#items + 1] = { id = session.session_id, title = session.label, icon = "terminal" }
    end
  end
  items[#items + 1] =
    { id = "new", title = "New Session…", subtitle = "Keep the session Rex just opened and name it", icon = "plus" }

  local choice, reason, detail = rex.ui.pick({
    title = "Open Session",
    placeholder = "Choose a session",
    items = items,
  })
  if choice == nil and reason ~= "cancelled" then
    error("Could not show the session picker: " .. (detail or reason or "no answer"), 0)
  end
  if choice and choice ~= "new" then
    show_session(ctx, choice)
    call("session.destroy", { session_id = session_id })
    return { session_id = choice }
  end
  -- Cancelling either picker keeps the new session without arming first-cd naming.
  local target = choice == "new" and ask_target("Name This Session") or nil
  apply_target(session_id, block_id, target or { skip_autoname = true })
  return { session_id = session_id }
end

function M.setup(options)
  M.options = copy_defaults()
  found_bins = {}
  for key, value in pairs(options or {}) do
    M.options[key] = value
  end
  if M.options.share_projects == true then
    rex.action({
      name = "session_names_projects",
      title = "List Session Projects",
      category = "Session",
      run = list_projects,
    })
    if not windows then
      rex.action({
        name = "session_names_create_later",
        title = "Create Session to Name Later",
        category = "Session",
        args = { client = "string", instance = "string" },
        run = create_later,
      })
    end
  end
  rex.action({
    name = "new_named_session",
    title = "New Session…",
    description = "Name a session now or on first cd, or choose a project on the session host.",
    category = "Session",
    keywords = "create session add name",
    run = M.new_session,
  })
  rex.action({
    name = "name_new_session",
    title = "Name New Session",
    category = "Session",
    args = { session = "string", block = "string", client = "string" },
    run = M.name_new_session,
  })
  rex.action({
    name = "autoname_session",
    title = "Name Session from Directory",
    category = "Session",
    args = { block = "string", dir = "string" },
    run = M.autoname,
  })
  rex.action({
    name = "launch_session_picker",
    title = "Open Session at Launch",
    category = "Session",
    args = { block = "string" },
    run = M.launch,
  })
  if M.options.key then
    rex.bind(M.options.key, "new_named_session")
  end
end

-- Backwards-compatible alias for direct callers.
M.register = M.setup

return M
