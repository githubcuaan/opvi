# opvi.nvim

Neovim Ask UI for OpenCode V2, bound to conversations managed by
[tmux-ocnest](https://github.com/githubcuaan/tmux-ocnest).

https://github.com/user-attachments/assets/c5dce014-e445-4495-abe1-15d3ed1b5850

## Install

Requires Neovim 0.11+ (`getregionpos` for accurate selections), OpenCode V2, tmux, and the manager's dependencies
(Bash, Python 3, jq, a supported hash utility). Run Neovim inside tmux.
Ask uses a floating, multiline input window.

Local lazy.nvim configuration:

```lua
{
  dir = '/home/andev/dev/projects/personal/opvi',
  name = 'opvi.nvim',
  opts = {
    tmux = {
      manager_path = '/home/andev/dev/projects/personal/tmux-ocnest',
    },
  },
  keys = {
    { '<leader>ca', function() require('opvi').ask('@this: ') end,
      mode = { 'n', 'x' }, desc = 'Ask OpenCode' },
    { '<leader>cb', function() require('opvi').ask('@buffer: ') end,
      desc = 'Ask about buffer' },
  },
}
```

## Usage

`:OpviConnect`, `:OpviAsk [initial text]`, `:OpviAskSession [initial text]`,
`:OpviDisconnect`, `:checkhealth opvi`.

```lua
require('opvi').ask('@this: ') -- input, normal or visual mode
require('opvi').prompt('Explain @buffer') -- send immediately
require('opvi').ask_session('@this: ') -- choose conversation, then input
require('opvi').prompt_session('Explain @buffer') -- choose conversation, then send
```

## Statusline

`require('opvi.lualine').component` shows whether this Neovim is bound to a
conversation: `󰚩 <session title>` when connected, `󱚧` otherwise.

A function component with options must be wrapped in its own table:

```lua
lualine_c = {
  {
    require('opvi.lualine').component,
    color = function() return require('opvi.lualine').color() end,
  },
},
```

`require('opvi.lualine').spec()` returns that whole `{ component, color = ... }`
pair, so `lualine_c = { require('opvi.lualine').spec() }` also works.

Icons and color are overridable, all optional:

```lua
require('opvi').setup({
  lualine = { fg = '#999999', connected = '', idle = '' },
})
```

The color defaults to a muted gray `#585858`. Keep one color for every state:
the glyph already carries the state, and a fixed color stays readable on any
statusline background. A highlight group name does not work here, because
lualine resolves component colors with `nvim_get_hl_by_name` and crashes when a
runtime-created group cannot be resolved.

State lives in `require('opvi.state')`: `phase` is `idle`, `connecting`,
`connected`, or `error`, plus `session`, `title`, and `error`. Every change
emits `User OpviStateChanged` with `phase`, `session_id`, and `title` in the
event data, so other consumers only need a redraw:

```lua
vim.api.nvim_create_autocmd('User', {
  pattern = 'OpviStateChanged',
  callback = function() vim.lualine.redrawstatus({ refresh = { 'statusline' } }) end,
})
```

The title refreshes on connect and after each accepted prompt, once OpenCode has
generated it; before that the component shows the session ID. `:OpviDisconnect`
returns it to `󱚧`.

Context placeholders: `@this`, `@buffer`, `@buffers`, `@visible`,
`@diagnostics`, `@quickfix`, `@marks`. Visual selections are captured before
connecting, preserving UTF-8, tabs, block selections and exclusive selection.
Saved buffers use file/line/column references, including character and line selections.
Unsaved/unnamed buffers and block selections include the exact selected content inline.
In Ask, `Enter` and `Shift+Enter` insert a newline in Insert mode. Press `Esc`
to enter Normal mode, then `Enter` to send or `Esc` to cancel. The window
starts at 44 columns by one line, grows with text up to 80 columns (or 80%
of the editor) and 10 displayed lines, then scrolls. Its top edge starts one
row above the invoking cursor and it grows downward, shifting to fit near
screen edges. An in-process LSP completion provider (enable your completion
plugin's LSP source) also supports omnifunc (`<C-x><C-o>`).
Custom contexts are callbacks receiving the captured context:

```lua
require('opvi').setup({
  contexts = { ['@project'] = function(context) return context.directory end },
  ask = { prompt = 'Ask OpenCode: ' },
  api = { timeout = 10000, startup_timeout = 30000, lock_timeout = 60000 }, -- milliseconds
  status = {
    enabled = true,
    interval = 1000, -- history polling, milliseconds
    timeout = 300000,
    position = 'eol', -- 'eol' avoids moving code; 'above' uses virtual lines
    spinner = true,
    spinner_interval = 120,
    show_elapsed = true,
    icons = 'auto', -- 'nerd', 'unicode', 'ascii', or an icon override table
  },
})
```

## Connection behavior

Inside a manager session, use its binding. Else resolve the manager session
from Neovim's current directory and the manager's prefix/hash convention.
Missing tmux sessions are started through `scripts/start.sh`. When the TUI is
at home (no binding), Opvi discovers root, non-archived conversations in the
current directory that are not bound by another manager session. It opens the
only available conversation automatically, lets you choose when there are
multiple (including **New conversation**), or creates a new conversation if
none is available. Each creation request uses a unique, retry-safe ID. Opvi asks the tmux-ocnest **TUI
companion v2** to open the conversation and waits for the TUI to bind it before
sending any prompt. The TUI companion must be configured in OpenCode's
`cli.json` (`plugins`, for example
`"/home/andev/dev/projects/personal/tmux-ocnest/opencode-plugin"`); without
it Opvi reports an error instead of creating
an invisible conversation. Open the popup/TUI before asking.

```lua
require('opvi').setup({
  session = {
    create = 'companion', -- default; 'api' is legacy/headless mode only
    request_timeout = 10000, -- milliseconds
    page_size = 50,
  },
})
```

`create = 'api'` preserves the old create-and-bind behavior for an older
manager or isolated headless tests, but the TUI may stay on its home page.
Deleted/stale bindings produce an error rather than silently replacing them.
Bindings belong to tmux sessions, shared by clients attached to that session.
Opvi serializes connection creation across Neovim processes with a Python/fcntl
lock keyed by tmux socket and session name. The lock is released on normal exit,
disconnect, or process death. Conversation selection occurs outside the lock;
manager scripts run inside that critical section;
external manager launches/rebinds do not share the lock, so detected binding
changes abort rather than being overwritten. Resolved targets use stable tmux IDs.
Use `:OpviAskSession` (or `ask_session` / `prompt_session`) to show the existing
conversation picker even when the TUI is already bound. The picker includes
**New conversation**; choosing another conversation asks the TUI to open it
before sending. Cancelling or an intervening binding change sends nothing.

API calls inherit `@opencode_api_command`, or `@opencode_command` plus `api`.
CLI stdout is captured in a private anonymous temporary file and then drained
fully to Neovim. This avoids truncated JSON when OpenCode exits before large
piped output is flushed, including a single message containing large tool output.
An explicit `api.command = { 'opencode', 'api', ... }` overrides this for Opvi;
keep its server context identical to the manager. The manager retains its own
startup/request timeout settings. Opvi request timeouts are configured above.

Ask captures selection before asynchronous work and validates the binding again
before sending. Requests use `POST /api/session/{id}/prompt` with `{text=...}`.
Acknowledgement means accepted input, not completed generation. Failed prompts
remain in `require('opvi').last_prompt`; POST requests are never automatically
retried, since a timeout may occur after acceptance.

Each accepted message is tracked separately. For `@this`, extmarks follow edits.
By default, progress is virtual text at the end of the anchor line, so appearing
and disappearing does not shift buffer lines. A spinner animates while tracking
is active; it stops when all entries finish. `status.position = 'above'` keeps
the older virtual-line layout. Pending, running tool, retry, and error states
use `OpviStatusPending`, `OpviStatusTool`, `OpviStatusRetry`, and
`OpviStatusError`; elapsed time uses `OpviStatusElapsed`. These groups can be
overridden by themes. Pending text is italic, errors are truncated to fit the
window, and full error details remain in notifications and `last_error`.
`icons = 'auto'` uses Nerd Font icons when `vim.g.have_nerd_font` is set and
ASCII otherwise. Set `icons = 'unicode'` to force the animated glyph frames
without that flag. Individual icons and spinner frames can be overridden with a
table.
Status animation only redraws buffers that are visible in a window.
Failed/interrupted turns retain an error decoration. Tracking timeout reports
unknown, not success, and does not stop server execution. `:OpviDisconnect`
clears decorations and stops polling.
Use `:OpviClearStatus` to dismiss finished/error decorations in the current buffer,
or `:OpviClearStatus!` for all buffers, without disconnecting or stopping active
tracking. Lua: `require('opvi').clear_status()` (current buffer), or
`require('opvi').clear_status(false)` (all buffers). Stored results remain available.
History is fetched in small pages; malformed JSON retries the same read-only
page at a smaller size. A read failure shows `mất kết nối, đang thử lại…`
(with the configured retry icon), not an agent failure. Its detail is available
in the tracked entry's `last_error`.
Responses, permissions, and questions remain in OpenCode's TUI. V1 TUI commands
and agent mentions are not emulated.

`User OpviPromptAccepted` includes `session_id` and `message_id`.
`User OpviPromptFinished` additionally includes `state` and optional `error`.
`require('opvi').requests` retains submission text, rendered payload, acknowledgement
and ambiguous-error state. Starting another Ask does not discard pending POST
acknowledgements. `require('opvi.status').results` is keyed by `sessionID:messageID`.

## Tests

```sh
nvim --headless -u NONE -l tests/run.lua
nvim --headless -u NONE -l tests/ui.lua
python3 tests/concurrency.py
```

Unit and UI tests do not send real prompts. Live tests create a private tmux server
and a throwaway conversation, verify zero-cost pricing and the actual selected
model before sending, then assert the assistant's answer and successful outcome.
Model defaults to `opencode/space-bunny-free`; `OPVI_E2E_MODEL` may select another
catalog-confirmed zero-cost model. Missing model, switch error, or paid pricing
fails the test before submission. The runner cleans up its own session and tmux
server, including on failure:

```sh
python3 tests/live.py
```

Ask UI/context behavior adapted from Nick van Dyke's MIT-licensed
`opencode.nvim`; see LICENSE.
