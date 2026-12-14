-- Smoke tests for session-names.rex.
-- Runs cleanly under both Rex's GopherLua 5.1 (`rex config check tests/session_names_spec.lua`)
-- and standalone LuaJIT / Lua 5.4 (`luajit tests/session_names_spec.lua`).

local script_path = debug.getinfo(1, "S").source:gsub("^@", "")
local root_dir = script_path:match("^(.*)/tests/[^/]+$") or "."
package.path = root_dir .. "/lua/?.lua;" .. root_dir .. "/lua/?/init.lua;" .. package.path

local registered_actions = {}
local registered_bindings = {}
local forward_to_rex = true

if type(rex) ~= "table" then
  ---@diagnostic disable-next-line: missing-fields
  _G.rex = {
    action = function(def)
      registered_actions[def.name] = def
    end,
    bind = function(key, action)
      registered_bindings[key] = action
    end,
  }
else
  local orig_action = rex.action
  local orig_bind = rex.bind
  ---@type table
  local mock_rex = rex
  mock_rex.action = function(def)
    registered_actions[def.name] = def
    if forward_to_rex then
      return orig_action(def)
    end
  end
  mock_rex.bind = function(key, action, args)
    registered_bindings[key] = action
    if forward_to_rex then
      return orig_bind(key, action, args)
    end
  end
end

-- Load both platform variants so the same cases run on Windows and Unix.
local function load_platform(separator)
  local config, getenv = package.config, os.getenv
  rawset(package, "config", separator .. config:sub(2))
  rawset(os, "getenv", function(name)
    if name == "USERPROFILE" then
      return "C:\\Users\\tester"
    end
    if name == "HOME" then
      return "/home/tester"
    end
    return getenv(name)
  end)
  package.loaded.session_names = nil
  local ok, plugin = pcall(require, "session_names")
  rawset(package, "config", config)
  rawset(os, "getenv", getenv)
  assert(ok, plugin)
  return plugin
end
local win = load_platform("\\")
local sn = load_platform("/")

-- 1. Default setup registers all 4 actions and binds cmd+n (verified with real Rex API)
sn.setup()
forward_to_rex = false
assert(registered_actions["new_named_session"], "new_named_session action missing")
assert(registered_actions["name_new_session"], "name_new_session action missing")
assert(registered_actions["autoname_session"], "autoname_session action missing")
assert(registered_actions["launch_session_picker"], "launch_session_picker action missing")
assert(registered_bindings["cmd+n"] == "new_named_session", "default cmd+n binding missing")
assert(sn.options.zoxide == true, "default zoxide should be true")
assert(sn.options.max_dirs == 1500, "default max_dirs should be 1500")
assert(type(sn.options.dir_roots) == "table" and #sn.options.dir_roots == 0, "default dir_roots should be empty")

-- 2. Custom options override defaults and key = false skips binding
registered_bindings = {}
sn.setup({ key = false, max_dirs = 250, dir_roots = { "~/code" } })
assert(next(registered_bindings) == nil, "key = false should bind nothing")
assert(sn.options.max_dirs == 250, "max_dirs override failed")
assert(sn.options.dir_roots[1] == "~/code", "dir_roots override failed")

-- 3. Reloading with empty opts resets defaults cleanly (and register alias works)
sn.register({})
assert(sn.options.max_dirs == 1500, "re-setup should reset defaults")
assert(#sn.options.dir_roots == 0, "re-setup should reset dir_roots to empty")
assert(registered_bindings["cmd+n"] == "new_named_session", "default binding should return on reset")

-- 4. new_session creates & selects the session immediately, then name_new_session
--    waits for the app to attach and prompts over the new session window.
do
  ---@type table
  local mock_rex = rex

  local saved = {
    call = rex.call,
    exec = rex.exec,
    ui = rex.ui,
    layout = rex.layout,
    client = rex.client,
    block = rex.block,
    file_exists = sn.file_exists,
    pending = sn.pending,
  }

  local tmpdir = (os.getenv("TMPDIR") or os.getenv("TEMP") or "/tmp"):gsub("/+$", "")
  local block_suffix = "00000000-0000-7000-8000-000000000042"
  local fake_block = "block:" .. block_suffix
  local fake_session = "session:00000000-0000-7000-8000-000000000001"
  local fake_window = "window:00000000-0000-7000-8000-000000000002"
  local fake_client = "client:00000000-0000-7000-8000-000000000099"
  local marker_path = tmpdir .. "/" .. block_suffix

  local function file_exists(path)
    local f = io.open(path, "r")
    if f then
      f:close()
      return true
    end
    return false
  end

  local function run_case(cfg)
    os.remove(marker_path)
    local plugin = cfg.windows and win or sn
    plugin.pending = tmpdir
    plugin.setup({ zoxide = false, dir_roots = cfg.windows and { "~/src" } or {} })
    local created

    local events = {}
    local queued = {}
    local writes = {}
    local labels = {}
    ---@type { bin: string, session: string, block: string, client: string }?
    local spawned = nil
    local list_calls = 0

    mock_rex.layout = {
      block = function(spec)
        return spec
      end,
    }
    mock_rex.exec = function(argv, options)
      if cfg.windows then
        assert(argv[1] == "pwsh.exe")
        local path = options.env.REX_DIRECTORY
        if path == "C:/Users/tester/src" then
          return { ok = true, stdout = "C:\\Users\\tester\\src\\my app\r\n" }
        end
        return { ok = true, stdout = path }
      end
      assert(not (cfg.ctx and cfg.ctx.server), "remote creation must not run local commands")
      if argv[1] == "/bin/mkdir" then
        return { ok = true, stdout = "" }
      end
      if argv[1] == "/bin/sleep" then
        events[#events + 1] = "sleep:" .. tostring(argv[2])
        return { ok = true, stdout = "" }
      end
      if argv[1] == "/usr/bin/defaults" then
        return { ok = false, stdout = "" }
      end
      if argv[1] == "/bin/sh" then
        if argv[2] == "-lc" then
          return { ok = false, stdout = "" }
        elseif argv[3] and argv[3]:find("name_new_session", 1, true) then
          events[#events + 1] = "spawn:name_new_session"
          spawned = { bin = argv[5], session = argv[6], block = argv[7], client = argv[8] }
          return { ok = true, stdout = "" }
        end
        return { ok = true, stdout = cfg.resolved_dir or "" }
      end
      return { ok = false, stdout = "" }
    end
    ---@diagnostic disable-next-line: duplicate-set-field
    sn.file_exists = function(path)
      if cfg.has_rex == false then
        return false
      end
      return path == "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"
    end
    mock_rex.call = function(method, args)
      events[#events + 1] = method
      if method == "session.create" then
        created = args
        return {
          session_id = fake_session,
          initial_windows = { { window_id = fake_window, block_ids = { fake_block } } },
        }
      elseif method == "client.list" then
        list_calls = list_calls + 1
        local attached = list_calls >= (cfg.attach_on_poll or 1)
        return {
          clients = {
            {
              client_id = fake_client,
              info = { kind = "app" },
              connection_state = "connected",
              session_ids = attached and { fake_session } or {},
            },
          },
        }
      elseif method == "session.attach" then
        return { ok = true }
      elseif method == "session.list" then
        if cfg.session_closed then
          return { sessions = {} }
        end
        return { sessions = { { session_id = fake_session, label = "calm-otter" } } }
      elseif method == "session.set_label" then
        labels[#labels + 1] = args
        return { ok = true }
      end
      return { ok = true }
    end
    mock_rex.client = {
      queue = function(action, args)
        events[#events + 1] = "client.queue:" .. action
        queued[#queued + 1] = { action = action, args = args }
      end,
    }
    mock_rex.block = function(target, kind)
      return {
        id = target,
        write = function(_, args)
          events[#events + 1] = "block.write"
          writes[#writes + 1] = { target = target, kind = kind, method = "write", args = args }
          return { ok = true }
        end,
      }
    end
    mock_rex.ui = {
      pick = function(opts)
        events[#events + 1] = "ui.pick"
        if cfg.on_pick then
          local c, r = cfg.on_pick(opts)
          if c ~= nil or r ~= nil then
            return c, r
          end
        end
        return cfg.pick_choice, cfg.pick_reason
      end,
    }

    local res = plugin.new_session(cfg.ctx or { client_id = fake_client, origin = "key" })
    local pending_after_create = file_exists(marker_path)
    local name_res = nil
    if spawned and cfg.run_followup ~= false then
      name_res = sn.name_new_session({}, {
        session = spawned.session,
        block = spawned.block,
        client = spawned.client,
      })
    end
    local pending_after = file_exists(marker_path)
    os.remove(marker_path)
    return {
      res = res,
      created = created,
      name_res = name_res,
      events = events,
      queued = queued,
      writes = writes,
      labels = labels,
      spawned = spawned,
      pending_after_create = pending_after_create,
      pending_after = pending_after,
    }
  end

  for _, origin in ipairs({ "key", "palette" }) do
    local remote = run_case({ ctx = { client_id = fake_client, origin = origin, server = "Windows" } })
    assert(#remote.events == 1 and remote.events[1] == "client.queue:session.new")
    assert(remote.queued[1].args == nil, "let the client choose the remote shell and session")
    assert(not remote.pending_after_create and not remote.spawned and not remote.res)
  end
  local ok, err = pcall(run_case, { ctx = { origin = "api", server = "Windows" } })
  assert(not ok and tostring(err):find("remote session", 1, true), "remote API calls need an explicit error")

  local project = run_case({
    windows = true,
    on_pick = function(opts)
      assert(opts.items[2].title == "my app")
      return opts.items[2].id
    end,
  })
  assert(project.created.label == "my app")
  assert(project.created.initial_windows[1].layout.options.cwd == "C:/Users/tester/src/my app")
  assert(#project.writes == 0 and not project.pending_after)
  local typed = run_case({ windows = true, pick_choice = { text = "D:\\code\\example" } })
  assert(typed.created.label == "example" and typed.res.dir == "D:/code/example")
  local later = run_case({ windows = true, pick_choice = "later" })
  assert(later.pending_after and later.created.initial_windows[1].layout.options.command[1] == "pwsh.exe")
  local cancelled = run_case({ windows = true, pick_reason = "cancelled" })
  assert(not cancelled.pending_after and cancelled.created.initial_windows[1].layout.options == nil)

  -- 4a. new_session creates, marks pending, queues session.select, and returns BEFORE picking;
  --     name_new_session then waits for app attachment before opening ui.pick.
  local pending_during_pick = false
  local r1 = run_case({
    attach_on_poll = 2,
    pick_choice = { text = "api-work" },
    on_pick = function()
      pending_during_pick = file_exists(marker_path)
    end,
  })
  assert(r1.events[1] == "session.create", "expected session.create first, got " .. tostring(r1.events[1]))
  assert(
    r1.events[2] == "client.queue:session.select",
    "expected queued session.select second, got " .. tostring(r1.events[2])
  )
  assert(
    r1.events[3] == "spawn:name_new_session",
    "expected detached picker spawn third, got " .. tostring(r1.events[3])
  )
  assert(r1.events[4] == "client.list", "expected wait poll before ui.pick, got " .. tostring(r1.events[4]))
  assert(r1.pending_after_create, "pending marker should exist immediately after session creation")
  assert(
    r1.spawned and r1.spawned.session == fake_session and r1.spawned.block == fake_block,
    "followup should get session & block IDs"
  )
  assert(pending_during_pick, "pending marker should exist before ui.pick opens")
  assert(not r1.pending_after, "pending marker should be cleared after naming")
  assert(#r1.labels == 1 and r1.labels[1].label == "api-work", "session should be renamed to api-work")
  assert(#r1.writes == 0, "naming without a path should not write cd")
  assert(
    #r1.queued == 1 and r1.queued[1].action == "session.select",
    "session.select should be queued via rex.client.queue"
  )

  -- 4b. Picking a directory clears pending, renames, and sends cd
  local r2 = run_case({
    pick_choice = "/tmp/my-app",
    resolved_dir = "/tmp/my-app",
  })
  assert(not r2.pending_after, "pending marker should be cleared before cd")
  assert(#r2.labels == 1 and r2.labels[1].label == "my-app", "session should be named after directory")
  assert(#r2.writes == 1 and r2.writes[1].args.data == "cd -- '/tmp/my-app'\r", "pane should cd to chosen dir")
  assert(
    r2.writes[1].target == fake_block and r2.writes[1].kind == "com.superlogical.terminal",
    "cd should go to the new terminal pane"
  )

  -- 4c. Cancelling (Esc) keeps the new session and clears pending so cd won't rename it
  local r3 = run_case({
    pick_choice = nil,
    pick_reason = "cancelled",
  })
  assert(r3.name_res and r3.name_res.session_id == fake_session, "cancelled prompt should keep created session")
  assert(not r3.pending_after, "cancelled prompt should clear pending marker so cd won't rename")
  assert(#r3.labels == 0, "cancelled prompt should not rename session")

  -- 4d. When rex CLI cannot be located, falls back to prompting inline
  local r4 = run_case({
    has_rex = false,
    pick_choice = "later",
  })
  assert(r4.spawned == nil, "should not spawn when rex binary is unavailable")
  assert(#r4.queued == 1 and r4.queued[1].action == "session.select", "should still queue session.select")
  assert(r4.pending_after, "Name It Later should keep pending marker")

  -- 4e. When clutch.manage.shell reports pending hooks, Name It Later warns and offers inline approval
  local approved = false
  local pick_log = {}
  package.loaded["clutch.manage.shell"] = {
    plugin_state = function(name)
      assert(name == "session-names.rex")
      return false, "pending"
    end,
    approve = function(name)
      assert(name == "session-names.rex")
      approved = true
      return true
    end,
  }
  local r5 = run_case({
    on_pick = function(opts)
      pick_log[#pick_log + 1] = opts
      if #pick_log == 1 then
        return "later"
      end
      return "approve"
    end,
  })
  assert(#pick_log == 2, "expected target picker + inline approval picker")
  assert(pick_log[1].items[1].icon == "gear", "pending hook should warn on Name It Later")
  assert(pick_log[1].items[1].subtitle:find("not approved", 1, true), "pending subtitle should mention approval")
  assert(approved, "Approve Shell Hooks & Continue should invoke clutch.manage.shell.approve")
  assert(r5.pending_after, "approving should keep pending marker")

  -- 4f. Choosing Continue Without Auto-Naming clears pending marker cleanly
  local pick_log2 = {}
  local r6 = run_case({
    on_pick = function(opts)
      pick_log2[#pick_log2 + 1] = opts
      if #pick_log2 == 1 then
        return "later"
      end
      return "skip"
    end,
  })
  assert(not r6.pending_after, "skipping auto-naming should clear pending marker")
  package.loaded["clutch.manage.shell"] = nil

  -- 4g. If the session was closed before name_new_session opened, skip the picker
  local r7 = run_case({
    session_closed = true,
    pick_choice = { text = "should-not-run" },
  })
  assert(r7.name_res == nil and #r7.labels == 0, "closed session should not prompt or rename")

  -- 4h. Cancelling either launch picker (Open Session or Name This Session) skips auto-naming
  local saved_launched = sn.launched
  local now_ms = os.time() * 1000
  local function uuidv7_from_ms(ms, tail)
    local high = math.floor(ms / 65536)
    local low = ms - high * 65536
    return string.format("%08x-%04x-7000-8000-%s", high, low, tail)
  end
  local function run_launch_case(picks)
    local launch_client_suffix = uuidv7_from_ms(now_ms - 1000, "000000000101")
    local launch_session_suffix = uuidv7_from_ms(now_ms, "000000000102")
    local launch_block_suffix = uuidv7_from_ms(now_ms, "000000000103")
    local launch_client = "client:" .. launch_client_suffix
    local launch_session = "session:" .. launch_session_suffix
    local launch_block = "block:" .. launch_block_suffix
    local launch_marker = tmpdir .. "/" .. launch_block_suffix
    local launch_guard = tmpdir .. "/" .. launch_client_suffix
    os.remove(launch_marker)
    os.remove(launch_guard)
    sn.pending = tmpdir
    sn.launched = tmpdir
    sn.setup({ zoxide = false, dir_roots = {}, launch_picker = true })

    local idx = 0
    mock_rex.exec = function(argv)
      if argv[1] == "/bin/mkdir" then
        return { ok = true, stdout = "" }
      end
      return { ok = false, stdout = "" }
    end
    mock_rex.call = function(method)
      if method == "session.view" then
        return { windows = { { layers = { { blocks = { { block_id = launch_block } } } } } } }
      elseif method == "client.list" then
        return { clients = { { client_id = launch_client, info = { kind = "app" }, connection_state = "connected" } } }
      elseif method == "session.list" then
        return { sessions = { { session_id = launch_session, label = "calm-otter" } } }
      end
      return { ok = true }
    end
    mock_rex.ui = {
      pick = function()
        idx = idx + 1
        local p = picks[idx] or { nil, "cancelled" }
        return p[1], p[2]
      end,
    }
    sn.launch({ session_id = launch_session }, { block = launch_block })
    local has_pending = file_exists(launch_marker)
    os.remove(launch_marker)
    os.remove(launch_guard)
    return has_pending
  end

  assert(not run_launch_case({ { nil, "cancelled" } }), "Esc on Open Session should not arm auto-naming")
  assert(
    not run_launch_case({ { "new" }, { nil, "cancelled" } }),
    "Esc on Name This Session from launch should not arm auto-naming"
  )
  assert(run_launch_case({ { "new" }, { "later" } }), "Name It Later from launch should arm auto-naming")
  sn.launched = saved_launched

  -- The provider only marks a pane returned by its own create. The ordinary
  -- hook consumes that marker once, for the matching pane and session.
  do
    local source = "session:00000000-0000-7000-8000-000000000010"
    local caller = {
      origin = "api",
      client_id = fake_client,
      session_id = source,
      block_id = "block:00000000-0000-7000-8000-000000000011",
    }
    local expected = { client = fake_client, instance = "instance" }
    local live, attached, created, renamed = true, true, 0, 0
    local hooks = package.loaded["clutch.manage.shell"]
    package.loaded["clutch.manage.shell"] = {
      plugin_state = function()
        return live, live and "approved" or "pending"
      end,
    }
    mock_rex.call = function(method, args)
      if method == "server.status" then
        return { instance_id = "instance" }
      elseif method == "client.inspect" then
        assert(args.client_id == fake_client)
        return {
          client = {
            client_id = fake_client,
            info = { kind = "app" },
            connection_state = "connected",
            session_ids = attached and { source } or {},
          },
        }
      elseif method == "session.create" then
        created = created + 1
        local layout = args.initial_windows[1].layout
        assert(not args.label and not layout.options and layout.flavor == "com.superlogical.terminal.shell")
        return {
          session_id = fake_session,
          initial_windows = { { window_id = fake_window, block_ids = { fake_block } } },
        }
      elseif method == "session.list" then
        return { sessions = { { session_id = source, label = "work" } } }
      elseif method == "session.set_label" then
        renamed = renamed + 1
        assert(args.session_id == fake_session and args.label == "work-2")
        return {}
      end
      error(method)
    end
    mock_rex.layout = {
      block = function(spec)
        return spec
      end,
    }
    mock_rex.exec = function(argv)
      assert(argv[1] == "/bin/mkdir" and argv[3] == tmpdir)
      return { ok = true }
    end
    sn.pending = tmpdir
    local opts = { key = false, share_projects = true, zoxide = false }
    win.setup(opts)
    assert(not registered_actions.session_names_projects.run(caller).name_later)
    assert(not registered_actions.session_names_create_later)
    sn.setup(opts)
    local create = registered_actions.session_names_create_later.run
    local projects = registered_actions.session_names_projects.run
    assert(projects(caller).name_later)
    live = false
    assert(not projects(caller).name_later and not pcall(create, caller, expected))
    live = true
    assert(not pcall(create, caller, { client = fake_client, instance = "restarted" }))
    assert(not pcall(create, caller, { client = "different", instance = "instance" }))
    attached = false
    assert(not pcall(create, caller, expected))
    attached = true
    assert(created == 0 and not file_exists(marker_path))
    local result = create(caller, expected)
    assert(created == 1 and result.created.session_id == fake_session and file_exists(marker_path))
    assert(not sn.autoname({}, { block = caller.block_id, dir = "/other" }))
    assert(sn.autoname({}, { block = fake_block, dir = "/home/tester" }).waiting)
    assert(renamed == 0 and file_exists(marker_path))
    assert(sn.autoname({}, { block = fake_block, dir = "/home/tester/work" }).label == "work-2")
    assert(not file_exists(marker_path) and renamed == 1)
    assert(not sn.autoname({}, { block = fake_block, dir = "/other" }) and renamed == 1)
    sn.setup({ key = false })
    assert(not pcall(create, caller, expected) and created == 1)
    package.loaded["clutch.manage.shell"] = hooks
  end

  mock_rex.call = saved.call
  mock_rex.exec = saved.exec
  mock_rex.ui = saved.ui
  mock_rex.layout = saved.layout
  mock_rex.client = saved.client
  mock_rex.block = saved.block
  sn.file_exists = saved.file_exists
  sn.pending = saved.pending
end

-- Listing directories is opt-in on the server and uses that server's settings.
do
  local saved = rex
  local def, calls = nil, 0
  ---@type table
  local mock = {
    action = function(action)
      if action.name == "session_names_projects" then
        def = action
      end
    end,
    call = function(method)
      assert(method == "server.status")
      return { instance_id = "host" }
    end,
    exec = function(argv)
      calls = calls + 1
      if argv[1] == "/usr/bin/find" then
        assert(argv[2] == "/home/tester/src")
        return { ok = true, stdout = "/home/tester/src/zeta\n/home/tester/src/alpha\n/home/tester/src/third\n" }
      end
      assert(argv[1] == "/usr/bin/zoxide" and argv[2] == "query")
      return { ok = true, stdout = "/home/tester/src/zeta\n/home/tester\n" }
    end,
  }
  _G.rex = mock
  local exists = sn.file_exists
  -- Pin the provider's zoxide path independently of the test machine.
  ---@diagnostic disable-next-line: duplicate-set-field
  sn.file_exists = function(path)
    return path == "/usr/bin/zoxide"
  end
  sn.setup({ key = false })
  assert(not def, "do not expose project paths by default")
  sn.setup({ key = false, share_projects = true, dir_roots = { "~/src" }, max_dirs = 2 })
  assert(def and calls == 0, "do not look for projects during config load")
  local result = def.run({ origin = "api", client_id = "app", session_id = "source" })
  assert(
    result.version == 1 and result.instance_id == "host" and result.client_id == "app" and result.session_id == "source"
  )
  assert(
    calls == 2
      and #result.dirs == 2
      and result.dirs[1] == "/home/tester/src/zeta"
      and result.dirs[2] == "/home/tester/src/alpha"
  )
  assert(not pcall(def.run, { server = "other", origin = "api" }), "never list desktop paths for a remote pane")
  assert(not pcall(def.run, { origin = "palette" }), "only serve API requests")
  sn.setup({ key = false })
  assert(not pcall(def.run, { origin = "api" }), "a previous registration must respect an opt-out")
  assert(calls == 2)
  sn.file_exists = exists
  _G.rex = saved
end

-- Remote identity comes from the calling connection, even with identical app metadata.
do
  local saved = rex
  local function id(kind, number)
    return kind .. ":00000000-0000-7000-8000-" .. string.format("%012d", number)
  end
  local here, there, other = id("client", 1), id("client", 2), id("client", 3)
  local source, target, window = id("session", 4), id("session", 5), id("window", 6)
  local function run(fault, origin, projects)
    local caller = fault == "fresh" and other or there
    local attaches, dispatched = 0, nil
    local ctx =
      { server = "work", origin = origin or "key", client_id = here, session_id = source, block_id = id("block", 7) }
    local lookups, requests = 0, 0
    local prompts, queued, creates, performs = 0, 0, 0, 0
    local function app(client_id)
      return {
        client_id = client_id,
        connection_state = "connected",
        info = { kind = "app", name = "Rex", label = "same", platform = "macos" },
        session_ids = { source },
      }
    end
    -- Both attached apps have identical metadata. Only an exact lookup is safe.
    local clients = { [there] = app(there), [other] = app(other) }
    local function remote(method, args)
      if method == "server.status" then
        return { instance_id = fault == "restart" and prompts > 0 and "new" or "instance" }
      elseif method == "session.attach" then
        assert(args.session_id == source)
        attaches = attaches + 1
        if fault == "no-attach" then
          return nil, "unsupported"
        end
        local changed = (fault == "changed" and prompts > 0) or (fault == "late-change" and creates > 0)
        return {
          client_id = fault == "invalid" and "bad-id" or changed and other or caller,
          view = { session_id = fault == "wrong-source" and target or source },
        }
      elseif method == "client.inspect" then
        if fault == "missing" then
          return nil, "not_found"
        end
        local client = clients[args.client_id]
        if fault == "stale" then
          client = clients[other]
        elseif fault == "lost" or (fault == "late" and creates > 0) then
          client.connection_state = "lost"
        elseif fault == "proxy" then
          client.info.kind = "cli"
        elseif fault == "detached" then
          client.session_ids = {}
        end
        local actions = { { name = "session.select", kind = "client" } }
        return { client = client, actions = fault == "unsupported" and {} or actions }
      elseif method == "client.action" and args.action == "session_names_create_later" then
        creates = creates + 1
        assert(projects and projects.later and attaches == 2 and prompts == 1)
        assert(args.session_id == source and args.block_id == ctx.block_id)
        assert(args.args.client == caller and args.args.instance == "instance" and not args.client_id)
        if fault == "unknown" then
          error("timeout")
        end
        local created = { session_id = target, initial_windows = { { window_id = window } } }
        if fault == "partial" then
          created.initial_windows = {}
        end
        if fault == "same" then
          created.session_id = source
        end
        return {
          result = {
            version = 1,
            instance_id = "instance",
            client_id = fault == "wrong-reply" and other or caller,
            session_id = source,
            created = created,
          },
        }
      elseif method == "client.action" then
        requests = requests + 1
        assert(lookups == 1 and attaches == 1 and prompts == 0, "use the verified host before prompting")
        assert(args.action == "session_names_projects" and args.session_id == source and args.block_id == ctx.block_id)
        assert(not args.client_id and not args.origin and not args.server and not args.args)
        if not projects then
          return nil, "unknown action"
        end
        if projects.raises then
          error("request timed out")
        end
        return projects.reply, projects.err
      elseif method == "session.list" then
        if fault == "list-error" then
          error("timeout")
        elseif fault == "list-failed" then
          return nil, "unavailable"
        end
        return {
          sessions = {
            { session_id = source, label = "work" },
            fault == "existing" and { session_id = target, label = "other" } or nil,
          },
        }
      elseif method == "session.create" then
        creates = creates + 1
        assert(args.label == "work-2")
        local layout = args.initial_windows[1].layout
        assert(layout.flavor == "com.superlogical.terminal.shell")
        if projects and projects.cwd then
          assert(layout.options.cwd == projects.cwd and not layout.options.command and not layout.options.shell)
        else
          assert(not layout.options)
        end
        if fault == "unknown" then
          error("timeout")
        end
        return { session_id = target, initial_windows = fault == "partial" and {} or { { window_id = window } } }
      elseif method == "client.perform" then
        performs = performs + 1
        dispatched = args.client_id
        assert(args.client_id == caller and args.action == "session.select" and args.timeout_ms == 4000)
        assert(args.args.session_id == target and args.args.window_id == window)
        if fault == "refused" or fault == "timeout" then
          return nil, fault
        end
        return { performed_by = fault == "mismatch" and other or caller }
      end
      error(method)
    end
    ---@type table
    local mock = {
      action = function(def)
        registered_actions[def.name] = def
      end,
      bind = function(key, action)
        registered_bindings[key] = action
      end,
      server = function(label)
        assert(label == ctx.server)
        lookups = lookups + 1
        return { call = remote }
      end,
      layout = {
        block = function(spec)
          return spec
        end,
      },
      client = {
        inspect = function()
          return { client = app(fault == "wrong-local" and other or here) }
        end,
        queue = function(action, args)
          assert(action == "session.new" and args == nil)
          queued = queued + 1
        end,
      },
      ui = {
        pick = function(opts)
          prompts = prompts + 1
          assert(projects and projects.pick and opts.allow_other)
          return projects.pick(opts)
        end,
        input = function()
          assert(not projects or not projects.pick, "expected a directory picker")
          prompts = prompts + 1
          if fault == "input-failed" then
            return nil, "failed", "Prompt unavailable"
          end
          if fault == "cancelled" then
            return nil, fault
          end
          return ({ blank = " ", path = "~/project", drive = "D:\\project" })[fault] or " work "
        end,
      },
    }
    _G.rex = mock
    if fault ~= "fresh" then
      sn.setup()
    end
    local action = origin == "palette" and "new_named_session" or registered_bindings["cmd+n"]
    local ok, result = pcall(registered_actions[action].run, ctx)
    _G.rex = saved
    assert(requests == prompts, "only ask for projects once the connection is verified")
    assert(performs == 0 or dispatched == caller, "selected a different connection")
    return {
      ok = ok,
      result = result,
      prompts = prompts,
      queued = queued,
      creates = creates,
      performs = performs,
      attaches = attaches,
    }
  end
  local function listing(dirs)
    return { result = { version = 1, instance_id = "instance", client_id = there, session_id = source, dirs = dirs } }
  end
  local function later(fault, choice)
    local reply = listing({})
    reply.result.name_later = true
    return run(fault, "key", {
      later = true,
      reply = reply,
      pick = function(opts)
        assert(#opts.items == 2 and opts.items[1].id == "default")
        assert(opts.items[2].title == "Name It Later" and opts.items[2].id == "later")
        return choice or "later"
      end,
    })
  end
  local deferred = later("success")
  assert(
    deferred.ok and deferred.creates == 1 and deferred.queued == 0 and deferred.performs == 1 and deferred.attaches == 3
  )
  assert(deferred.result.session_id == target and not deferred.result.label)
  local native = later("success", "default")
  assert(native.ok and native.queued == 1 and native.creates == 0)
  for _, fault in ipairs({ "changed", "restart", "list-failed" }) do
    local r = later(fault)
    assert(not r.ok and r.creates == 0 and r.queued == 0 and r.performs == 0, fault)
  end
  for _, fault in ipairs({ "unknown", "wrong-reply", "partial", "same", "existing", "late-change", "refused" }) do
    local r = later(fault)
    assert(not r.ok and r.creates == 1 and r.queued == 0 and tostring(r.result):find("sidebar"), fault)
    assert(r.performs == (fault == "refused" and 1 or 0), fault)
  end
  for _, path in ipairs({ "/srv/a b/work", "D:/repos/work" }) do
    local project = {
      cwd = path,
      reply = listing({ path }),
      pick = function(opts)
        for _, item in ipairs(opts.items) do
          if item.title == "work" and item.subtitle == path then
            return item.id
          end
        end
        error("missing project")
      end,
    }
    project.reply.client_actions = { { action = "session.new" } }
    local r = run("success", "palette", project)
    assert(
      r.ok
        and r.result.dir == path
        and r.result.label == "work-2"
        and r.creates == 1
        and r.performs == 1
        and r.queued == 0,
      tostring(r.result)
    )
    for _, fault in ipairs({ "changed", "restart", "list-failed" }) do
      r = run(fault, "key", project)
      assert(not r.ok and r.creates == 0 and r.queued == 0, fault)
    end
    r = run("refused", "key", project)
    assert(not r.ok and r.creates == 1 and r.performs == 1 and r.result:find("sidebar"), "no duplicate on refusal")
  end
  local function pick(choice, reason)
    return run("success", "key", {
      reply = listing({ "/srv/work" }),
      pick = function()
        return choice, reason
      end,
    })
  end
  local named = pick({ text = " work " })
  assert(named.ok and named.result.dir == nil and named.creates == 1)
  local cancelled = pick(nil, "cancelled")
  assert(cancelled.ok and cancelled.creates == 0 and cancelled.queued == 0)
  local default = pick("default")
  assert(default.ok and default.queued == 1 and default.creates == 0)
  local blank = pick({ text = " " })
  assert(blank.ok and blank.queued == 1 and blank.creates == 0)
  for _, choice in ipairs({ "unknown", "later", { text = "/etc" }, { text = "D:/project" } }) do
    local r = pick(choice)
    assert(not r.ok and r.creates == 0 and r.queued == 0)
  end
  for _, unavailable in ipairs({
    { err = "unknown action" },
    { raises = true },
    { reply = true },
    { reply = {} },
    { reply = listing({}) },
    { reply = listing({ "relative", "/bad\nname", "/bad/..", "/bad/   " }) },
  }) do
    local r = run("success", "palette", unavailable)
    assert(r.ok and r.creates == 1 and r.result.dir == nil, "fall back to name input")
  end
  for _, field in ipairs({ "version", "instance_id", "client_id", "session_id" }) do
    local reply = listing({ "/srv/work" })
    reply.result[field] = "different"
    local r = run("success", "key", { reply = reply })
    assert(r.ok and r.creates == 1 and not r.result.dir, "ignore an unrelated listing")
  end
  for _, origin in ipairs({ "key", "palette" }) do
    local r = run("success", origin)
    assert(r.ok and r.result.session_id == target and r.result.label == "work-2")
    assert(r.prompts == 1 and r.queued == 0 and r.creates == 1 and r.performs == 1 and r.attaches == 3)
    -- Reuse the registered action after a reconnect without reloading the plugin.
    local fresh = run("fresh", origin)
    assert(fresh.ok and fresh.performs == 1 and fresh.attaches == 3)
  end
  for _, fault in ipairs({
    "no-attach",
    "wrong-source",
    "invalid",
    "proxy",
    "wrong-local",
    "missing",
    "stale",
    "lost",
    "detached",
    "unsupported",
    "blank",
  }) do
    local r = run(fault)
    assert(r.ok and r.queued == 1 and r.creates == 0 and r.performs == 0, fault)
    assert(r.prompts == (fault == "blank" and 1 or 0), fault)
  end
  for _, fault in ipairs({ "changed", "restart", "list-error", "list-failed", "input-failed" }) do
    local r = run(fault)
    assert(not r.ok and r.prompts == 1 and r.queued == 0 and r.creates == 0 and r.performs == 0, fault)
    local message = tostring(r.result)
    if fault == "input-failed" then
      assert(message:find("Prompt unavailable", 1, true))
    else
      assert(message:find("work", 1, true) and message:find("No session was created. Try again.", 1, true), fault)
    end
  end
  for _, fault in ipairs({ "cancelled", "path", "drive" }) do
    local r = run(fault)
    assert(r.ok == (fault == "cancelled") and r.queued == 0 and r.creates == 0 and r.performs == 0)
  end
  for _, fault in ipairs({ "unknown", "partial", "late", "late-change", "refused", "timeout", "mismatch" }) do
    local r = run(fault)
    assert(not r.ok and tostring(r.result):find("work%-2") and tostring(r.result):find("sidebar"), fault)
    assert(r.creates == 1 and r.queued == 0)
    local dispatched = fault == "refused" or fault == "timeout" or fault == "mismatch"
    assert(r.performs == (dispatched and 1 or 0), fault)
    assert((tostring(r.result):find("Remote Control", 1, true) ~= nil) == dispatched, fault)
    if fault == "late" or fault == "late-change" then
      assert(tostring(r.result):find("connection", 1, true), fault)
    end
  end
end

io.stderr:write("PASS session-names.rex smoke tests (" .. _VERSION .. ")\n")
