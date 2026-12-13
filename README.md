# session-names.rex

A [Rex](https://www.superlogical.com/rex/docs) plugin that makes creating and switching named sessions effortless:

- **New Session… (`Cmd+N`)** — Create a local session right away, then prompt for a session name, path, or directory from your `zoxide` history and any configured project directory roots.
- **Name It Later** — Pick *Name It Later* (or submit an empty prompt) to automatically name the session after the first directory its initial pane `cd`s into (ignoring `~`). Press `Esc` to keep Rex's generated name without auto-naming.
- **Open Session at Launch** — When the Rex app opens and creates a fresh empty session, offer your existing sessions right away and close the empty session if you switch to another.

With a remote pane focused, **Cmd+N** and **New Session…** use Rex’s native session creation by default. [Pair your desktop app](#remote-sessions) to name new sessions on that host. Use **⌥⌘N** on Mac to choose a host explicitly.

## Requirements

- [Rex](https://www.superlogical.com/rex/docs)
- [clutch.rex](https://github.com/kevinswiber/clutch.rex) (or manual `require`/`dofile` in `init.lua`)
- [`zoxide`](https://github.com/ajeetdsouza/zoxide) *(optional — offered first in the directory picker when installed)*

Rex changes quickly, so this plugin tracks the latest Rex preview rather than a range of versions. Local naming was tested with the Rex Mac app 1.0.1 (build 2352) and Rex server/CLI 1.0.2 (snapshot 3112, API revision 40) on 2026-12-09.

## Installation

### With `clutch.rex`

1. If you haven't set up [`clutch.rex`](https://github.com/kevinswiber/clutch.rex) yet, follow the [clutch.rex installation instructions](https://github.com/kevinswiber/clutch.rex#installation) to bootstrap it in `~/.config/rex/init.lua`.
2. Add a plugin spec in `~/.config/rex/plugins/session_names.lua`:

```lua
return {
  {
    "kevinswiber/session-names.rex",
    opts = {},
  },
}
```

3. Reload your Rex config (`rex config reload`) and run **Plugins: Sync** from the command palette (or `rex do clutch_sync reload=true`).
4. Wire up the [shell hook](#shell-hooks) for your shell so *Name It Later* and *Open Session at Launch* work automatically.

### Without a plugin manager

Clone the repository and call `setup()` from `~/.config/rex/init.lua`:

```lua
package.path = os.getenv("HOME") .. "/projects/session-names.rex/lua/?.lua;"
  .. os.getenv("HOME") .. "/projects/session-names.rex/lua/?/init.lua;"
  .. package.path

require("session_names").setup({
  dir_roots = { "~/projects" },
})
```

## Configuration

All options are optional; defaults are shown below:

| Option | Default | Description |
| --- | --- | --- |
| `key` | `"cmd+n"` | Keybinding for **New Session…**. Set to `false` to bind nothing. |
| `remote_clients` | `{}` | Verified app connections keyed by [Rex host label](#remote-sessions). |
| `dir_roots` | `{}` | Directories whose immediate subfolders are offered in the picker (e.g. `{ "~/projects", "~/work" }`). |
| `zoxide` | `true` | Include `zoxide query --list` directories first (most used first). |
| `max_dirs` | `1500` | Maximum number of directories to show (Rex allows up to 2,000 items). |
| `launch_picker` | `true` | Offer existing sessions when the Rex app opens a fresh session. |
| `launch_window_ms` | `15000` | Window (ms) after app connect during which a new session triggers the launch picker. |

Example with custom options:

```lua
return {
  {
    "kevinswiber/session-names.rex",
    opts = {
      key = "cmd+n",
      dir_roots = { "~/projects", "~/work" },
      zoxide = true,
      launch_picker = true,
    },
  },
}
```

### Remote sessions

With a paired remote pane focused, press **Cmd+N** or choose **New Session…**. Enter a name to create the session and open its first window. If the name is taken on that server, the plugin tries `-2`, `-3`, and so on. **Esc** cancels before creation. A blank answer asks Rex to create a native session.

The desktop plugin runs locally. The remote Rex server starts its default shell in its default directory. **No plugin or shell hook is required on the remote host.** The prompt accepts names only. Directory suggestions, path resolution, and **Name It Later** would need remote history, filesystem access, or a remote first-directory-change signal. The plugin rejects path-like input and keeps local startup commands, history, and pending files on your computer.

#### Pair a desktop app

Rex gives the same app different client IDs on different servers. [Client labels can be shared](https://www.superlogical.com/rex/docs/reference/api#clientlist), and multiple devices can attach to the same session. The plugin trusts the pair you supply. **A wrong pairing can switch another app's session.** Leave the option empty if you cannot independently identify both connections.

1. From your local terminal, replace `work` with the saved Rex host label. Compare the app entries before and after connecting your desktop app to the host in a controlled setup where you know which device connected. Use full `client_id` values from the app entries. The CLI itself also appears in JSON output. On a Mac, you can cross-check the local peer PID against Rex in Activity Monitor.

   ```fish
   rex client ls --json
   rex -S work client ls --json
   rex -S work whoami --json
   ```

2. Put the two verified app IDs and the **remote** `instance_id` from `whoami` in your private plugin options. Use the same host label as the focused pane. Keep these values out of shared configurations.

   ```lua
   remote_clients = {
     ["work"] = {
       local_id = "client:<local app UUID>",
       remote_id = "client:<same app's UUID on work>",
       instance_id = "<remote server instance UUID>",
     },
   },
   ```

3. Reload with `rex config reload`. Selection uses [client.perform](https://www.superlogical.com/rex/docs/reference/api#clientperform) and respects the app's **Remote Control** setting. On Mac, find it under **Settings → General → Client Info**. Leave the host unpaired if you prefer native creation.

The plugin checks the exact IDs, connected state, platform, remote server instance, source attachment, and selection capability before prompting, after entering a name, and before selection. If verification fails before creation, Rex handles **New Session** without the supplied name. Verify the pair again when an ID changes. The plugin never substitutes a different client.

If creation times out or selection fails, check the host's session list for the name before trying again. The server may have created the session even if the app declined selection or timed out. The plugin never retries creation automatically. Remote calls to `new_named_session` outside the key binding or palette return an error.

### Windows

Install PowerShell 7 (`pwsh.exe` on PATH). For example, set `opts = { key = "ctrl+alt+n", dir_roots = { "~/src" } }` to list projects under your Windows user profile. You can also enter a path with either slash style.

On Windows, **New Session…** asks first, then starts the terminal in the chosen directory. **Esc** keeps the generated name. **Name It Later** starts PowerShell 7 with a one-time directory change callback in that pane, so it needs no profile edits. The automatic launch picker still requires a separate shell hook. This plugin ships launch hooks for Bash, Zsh, and Fish.

## Actions

| Action | Palette Title | Default Key | Description |
| --- | --- | --- | --- |
| `new_named_session` | **New Session…** | `cmd+n` | Name a local session now or on first `cd`. Name paired remote sessions before creation. Other hosts use native creation. |
| `name_new_session` | **Name New Session** | — | Opens the naming picker once a newly created session has loaded. |
| `autoname_session` | **Name Session from Directory** | — | Called by shell hooks on directory change. |
| `launch_session_picker` | **Open Session at Launch** | — | Called by shell hooks on a new shell's first prompt. |

## Shell Hooks

The **Name It Later** (`cd`) and **Open Session at Launch** features use lightweight shell hooks.

### Managed via `clutch.rex` (recommended)

Set `shell = true` in your spec (or approve the prompt during **Plugins: Sync** / **Plugins: Shell Hooks**), and add one static line once to your shell config:

- **Zsh** (`~/.zshrc`):
  ```zsh
  source "${XDG_DATA_HOME:-$HOME/.local/share}/rex/clutch/shell/init.zsh"
  ```
- **Bash** (`~/.bashrc`):
  ```bash
  source "${XDG_DATA_HOME:-$HOME/.local/share}/rex/clutch/shell/init.bash"
  ```
- **Fish** (`~/.config/fish/config.fish`):
  ```fish
  source "$HOME/.local/share/rex/clutch/shell/init.fish"
  ```

### Direct sourcing (without `clutch.rex` shell loader)

- **Zsh** (`~/.zshrc`): `source "${XDG_DATA_HOME:-$HOME/.local/share}/rex/clutch/session-names.rex/shell/zsh/rex-session-names.zsh"`
- **Bash** (`~/.bashrc`): `source "${XDG_DATA_HOME:-$HOME/.local/share}/rex/clutch/session-names.rex/shell/bash/rex-session-names.bash"`
- **Fish**: `ln -sf ~/.local/share/rex/clutch/session-names.rex/shell/fish/conf.d/rex-session-names.fish ~/.config/fish/conf.d/rex-session-names.fish`

## Testing

```sh
# Inside Rex's GopherLua 5.1 runtime
rex config check tests/session_names_spec.lua

# Standalone LuaJIT / Lua
luajit tests/session_names_spec.lua
```

### Rex API types

CI type-checks the Lua with [lua-language-server](https://github.com/LuaLS/lua-language-server) (`lua-language-server --check . --checklevel=Warning`). The check reads Rex's Lua API from the stubs in `meta/`, which are never loaded at runtime. `meta/rex_api.lua` is written by hand from the [Lua reference](https://www.superlogical.com/rex/docs/reference/lua). `meta/rex_methods.lua` holds the arguments and result of each `rex.session.<method>` and `rex.client.<method>`, generated from the API description of the `rex` on your `PATH`. After a Rex update, regenerate it:

```sh
tools/update-rex-meta.sh
```

The script starts a scratch Rex server and never talks to your own. Run `tests/rex_meta_spec.lua` with LuaJIT or Lua 5.4 to test the generator. Run `python3 tests/ci/test-rex-types.py` to check which calls LuaLS accepts and rejects, and `python3 tests/ci/test-meta-cleanup.py` to check scratch server cleanup on a closed pipe.

## License

MIT License. See [LICENSE](LICENSE).
