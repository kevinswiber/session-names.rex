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

io.stderr:write("PASS session-names.rex smoke tests (" .. _VERSION .. ")\n")
