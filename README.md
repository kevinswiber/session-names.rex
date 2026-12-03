# session-names.rex

A [Rex](https://www.superlogical.com/rex/docs) plugin for [lazy.rex](../lazy.rex) that names new sessions interactively (or from the first directory you `cd` into) and offers existing sessions when the Rex app opens.

## Installation with `lazy.rex`

Add to `~/.config/rex/lua/plugins/session_names.lua`:

```lua
return {
  {
    "session-names.rex",
    dev = true, -- or "<owner>/session-names.rex" once hosted on GitHub
    opts = {
      key = "cmd+n",            -- false to disable keybinding
      dir_roots = { "~/src" },  -- folders whose subfolders are offered
      zoxide = true,            -- offer zoxide directories first
      max_dirs = 1500,          -- max directories in picker
      launch_picker = true,     -- offer existing sessions when app opens
      launch_window_ms = 15000,
    },
  },
}
```

## Shell Hooks

For automatic naming on first `cd` and the launch session picker, source the hook for your shell:

- **zsh** (`~/.zshrc`): `source <plugin-dir>/shell/zsh/rex-session-names.zsh`
- **bash** (`~/.bashrc`): `source <plugin-dir>/shell/bash/rex-session-names.bash`
- **fish**: copy or symlink `shell/fish/conf.d/rex-session-names.fish` into `~/.config/fish/conf.d/`
