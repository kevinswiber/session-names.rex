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
  rex.action = function(def)
    registered_actions[def.name] = def
    if forward_to_rex then
      return orig_action(def)
    end
  end
  rex.bind = function(key, action, args)
    registered_bindings[key] = action
    if forward_to_rex then
      return orig_bind(key, action, args)
    end
  end
end

local sn = require("session_names")

-- 1. Default setup registers all 3 actions and binds cmd+n (verified with real Rex API)
sn.setup()
forward_to_rex = false
assert(registered_actions["new_named_session"], "new_named_session action missing")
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

-- 4. new_session creates & shows the session BEFORE prompting, and handles
--    naming, directory cd, cancellation, and Remote Control fallback cleanly.
do
  local saved = {
    call = rex.call,
    exec = rex.exec,
    ui = rex.ui,
    layout = rex.layout,
    client = rex.client,
    block = rex.block,
    pending = sn.pending,
  }

  local tmpdir = (os.getenv("TMPDIR") or "/tmp"):gsub("/+$", "")
  local block_suffix = "00000000-0000-7000-8000-000000000042"
  local fake_block = "block:" .. block_suffix
  local fake_session = "session:00000000-0000-7000-8000-000000000001"
  local fake_window = "window:00000000-0000-7000-8000-000000000002"
  local marker_path = tmpdir .. "/" .. block_suffix

  local function file_exists(path)
    local f = io.open(path, "r")
    if f then f:close(); return true end
    return false
  end

  local function run_case(cfg)
    os.remove(marker_path)
    sn.pending = tmpdir
    sn.setup({ zoxide = false, dir_roots = {} })

    local events = {}
    local queued = {}
    local writes = {}
    local labels = {}

    rex.layout = {
      block = function(spec) return spec end,
    }
    rex.exec = function(argv)
      if argv[1] == "/bin/mkdir" then return { ok = true, stdout = "" } end
      if argv[1] == "/usr/bin/defaults" then return { ok = false, stdout = "" } end
      if argv[1] == "/bin/sh" then return { ok = true, stdout = cfg.resolved_dir or "" } end
      return { ok = false, stdout = "" }
    end
    rex.call = function(method, args)
      events[#events + 1] = method
      if method == "session.create" then
        return {
          session_id = fake_session,
          initial_windows = { { window_id = fake_window, block_ids = { fake_block } } },
        }
      elseif method == "client.perform" then
        if cfg.perform_ok == false then return nil, "remote control disabled" end
        return { ok = true }
      elseif method == "session.list" then
        return { sessions = { { session_id = fake_session, label = "calm-otter" } } }
      elseif method == "session.set_label" then
        labels[#labels + 1] = args
        return { ok = true }
      end
      return { ok = true }
    end
    rex.client = {
      queue = function(action, args)
        events[#events + 1] = "client.queue:" .. action
        queued[#queued + 1] = { action = action, args = args }
      end,
    }
    rex.block = {
      call = function(kind, method, args)
        events[#events + 1] = "block." .. method
        writes[#writes + 1] = { kind = kind, method = method, args = args }
        return { ok = true }
      end,
    }
    rex.ui = {
      pick = function(opts)
        events[#events + 1] = "ui.pick"
        if cfg.on_pick then
          local c, r = cfg.on_pick(opts)
          if c ~= nil or r ~= nil then return c, r end
        end
        return cfg.pick_choice, cfg.pick_reason
      end,
    }

    local res = sn.new_session(cfg.ctx or { client_id = "client:00000000-0000-7000-8000-000000000099", origin = "key" })
    local pending_after = file_exists(marker_path)
    os.remove(marker_path)
    return { res = res, events = events, queued = queued, writes = writes, labels = labels, pending_after = pending_after }
  end

  -- 4a. Session is created, marked pending, and shown BEFORE ui.pick; naming clears pending
  local pending_during_pick = false
  local r1 = run_case({
    pick_choice = { text = "api-work" },
    on_pick = function() pending_during_pick = file_exists(marker_path) end,
  })
  assert(r1.events[1] == "session.create", "expected session.create first, got " .. tostring(r1.events[1]))
  assert(r1.events[2] == "client.perform", "expected client.perform second, got " .. tostring(r1.events[2]))
  assert(r1.events[3] == "ui.pick", "expected ui.pick third, got " .. tostring(r1.events[3]))
  assert(pending_during_pick, "pending marker should exist before ui.pick opens")
  assert(not r1.pending_after, "pending marker should be cleared after naming")
  assert(#r1.labels == 1 and r1.labels[1].label == "api-work", "session should be renamed to api-work")
  assert(#r1.writes == 0, "naming without a path should not write cd")
  assert(#r1.queued == 0, "should not queue when client.perform succeeded")

  -- 4b. Picking a directory clears pending, renames, and sends cd
  local r2 = run_case({
    pick_choice = "/tmp/my-app",
    resolved_dir = "/tmp/my-app",
  })
  assert(not r2.pending_after, "pending marker should be cleared before cd")
  assert(#r2.labels == 1 and r2.labels[1].label == "my-app", "session should be named after directory")
  assert(#r2.writes == 1 and r2.writes[1].args.data == "cd -- '/tmp/my-app'\r", "pane should cd to chosen dir")

  -- 4c. Cancelling keeps the new session with pending marker intact
  local r3 = run_case({
    pick_choice = nil,
    pick_reason = "cancelled",
  })
  assert(r3.res and r3.res.session_id == fake_session, "cancelled prompt should still return created session")
  assert(r3.pending_after, "cancelled prompt should keep pending marker for first-cd autonaming")
  assert(#r3.labels == 0, "cancelled prompt should not rename session")

  -- 4d. When client.perform fails (Remote Control off), falls back to rex.client.queue
  local r4 = run_case({
    perform_ok = false,
    pick_choice = "later",
  })
  assert(#r4.queued == 1 and r4.queued[1].action == "session.select", "should fall back to rex.client.queue")
  assert(r4.pending_after, "Name It Later should keep pending marker")

  -- 4e. When lazy.manage.shell reports pending hooks, Name It Later warns and offers inline approval
  local approved = false
  local pick_log = {}
  package.loaded["lazy.manage.shell"] = {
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
      if #pick_log == 1 then return "later" end
      return "approve"
    end,
  })
  assert(#pick_log == 2, "expected target picker + inline approval picker")
  assert(pick_log[1].items[1].icon == "exclamationmark.triangle", "pending hook should warn on Name It Later")
  assert(pick_log[1].items[1].subtitle:find("not approved", 1, true), "pending subtitle should mention approval")
  assert(approved, "Approve Shell Hooks & Continue should invoke lazy.manage.shell.approve")
  assert(r5.pending_after, "approving should keep pending marker")

  -- 4f. Choosing Continue Without Auto-Naming clears pending marker cleanly
  local pick_log2 = {}
  local r6 = run_case({
    on_pick = function(opts)
      pick_log2[#pick_log2 + 1] = opts
      if #pick_log2 == 1 then return "later" end
      return "skip"
    end,
  })
  assert(not r6.pending_after, "skipping auto-naming should clear pending marker")
  package.loaded["lazy.manage.shell"] = nil

  rex.call = saved.call
  rex.exec = saved.exec
  rex.ui = saved.ui
  rex.layout = saved.layout
  rex.client = saved.client
  rex.block = saved.block
  sn.pending = saved.pending
end

io.stderr:write("PASS session-names.rex smoke tests (" .. _VERSION .. ")\n")
