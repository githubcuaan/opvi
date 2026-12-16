# Opvi - Opencode w nvim

a nvim plugin connect nvim w opencode v2

## Idea

this plugin will take the ui of `/home/andev/.local/share/nvim/lazy/opencode.nvim`

we cannot using that plugin cus it only support opencode v1

## Features

### Connect to session

opencode session is open by `/home/andev/projects/tmux-opencode-session-manager`

each client have it own binded `@opencode_session_id`.

flow:
connect to sesssion:

- if it have a session -> connect
- if it have alot of session but not attach -> make a pop up to choose
- if it doesnt have any session -> post api/session to make one

Migration: see [migration-plan.md](migration-plan.md). Opvi now asks the
tmux-ocnest TUI companion v2 to open a selected/created conversation, waits
for its `@opencode_session_id` binding, then sends the prompt. If multiple
unbound conversations exist for the directory, Neovim shows a picker with a
"New conversation" option. The TUI companion must be enabled in OpenCode's
`cli.json`; `session.create = 'api'` is a legacy/headless fallback only.

### Ask

the ask features is like the ask of opencode.nvim -> using same ui of that and take its logic of @this and @buffer ...

using post api/{sesssion_id}/prompt for send the promtp

### Notes

i got additional config for this plguins in v1, migreate it to v2, add to this plugin `nvim/lua/dnhfan/plugins/configs/opencode/server.lua`
