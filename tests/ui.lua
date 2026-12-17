vim.opt.rtp:prepend(vim.fn.getcwd())
local function keys(text)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(text, true, false, true), 'x', false)
end

local function main()
  require('opvi').setup()
  dofile('plugin/opvi.lua')
  assert(vim.fn.exists(':OpviAsk') == 2 and vim.fn.exists(':OpviConnect') == 2)
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'á🙂 some code' })
  local context = require('opvi.context').capture()
  local value
  local parent = vim.api.nvim_get_current_win()
  local initial_lines = {}
  for _ = 1, 20 do initial_lines[#initial_lines + 1] = 'á🙂 some code' end
  vim.api.nvim_buf_set_lines(0, 0, -1, false, initial_lines)
  vim.api.nvim_win_set_cursor(parent, { 10, 0 })
  local parent_position = vim.api.nvim_win_get_position(parent)
  local cursor_position = vim.api.nvim_win_call(parent, function()
    return { vim.fn.winline(), vim.fn.wincol() }
  end)
  local cursor_row = parent_position[1] + cursor_position[1] - 1
  local cursor_col = parent_position[2] + cursor_position[2] - 1
  require('opvi.ui.ask').open('Explain @this', context, function(input) value = input or false end)
  local buf = vim.api.nvim_get_current_buf()
  local win = vim.api.nvim_get_current_win()
  assert(vim.bo[buf].filetype == 'opvi_ask')
  local function size()
    local opts = vim.api.nvim_win_get_config(win)
    return opts.width, opts.height
  end
  local initial_width, initial_height = size()
  assert(initial_width == math.min(44, math.floor(vim.o.columns * 0.8), vim.o.columns - 4))
  assert(initial_height == 1, 'A single short line should start one row high')
  local initial_config = vim.api.nvim_win_get_config(win)
  assert(initial_config.row == cursor_row - 1
    and initial_config.col == cursor_col,
    'Ask should start one row above the invoking cursor')
  local function content(lines)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.api.nvim_exec_autocmds('TextChanged', { buffer = buf })
  end
  content({ string.rep('a', 60) })
  assert(select(1, size()) > initial_width and select(2, size()) == 1,
    'Long text should widen before wrapping')
  content({ string.rep('a', 200) })
  local max_width = math.min(80, math.floor(vim.o.columns * 0.8), vim.o.columns - 4)
  assert(select(1, size()) == max_width and select(2, size()) == math.ceil(200 / max_width),
    'Text past maximum width should wrap and grow vertically')
  local expanded = vim.api.nvim_win_get_config(win)
  assert(expanded.row == cursor_row - 1 and expanded.col == cursor_col,
    'Resizing should remain anchored to the invoking cursor')
  content({ string.rep('a', 2000) })
  assert(select(2, size()) == math.min(10, vim.o.lines - 6), 'Height should have a cap')
  content({ string.rep('🙂', 25) })
  assert(select(1, size()) >= 52, 'Wide characters should use display width')
  content({ 'one', 'two' })
  assert(select(1, size()) == initial_width and select(2, size()) == 2,
    'Removing text should shrink the window')
  content({ 'Explain @this' })
  vim.api.nvim_win_set_cursor(win, { 1, 13 })
  assert(vim.wait(3000, function()
    local clients = vim.lsp.get_clients({ bufnr = buf })
    return clients[1] and clients[1].initialized
  end), 'Completion LSP did not initialize')
  assert(vim.api.nvim_buf_get_lines(buf, 0, -1, false)[1] == 'Explain @this')
  local response
  vim.lsp.get_clients({ bufnr = buf })[1]:request('textDocument/completion', {
    textDocument = { uri = vim.uri_from_bufnr(buf) }, position = { line = 0, character = 13 },
  }, function(err, result) assert(not err, vim.inspect(err)); response = result end, buf)
  assert(vim.wait(3000, function() return response ~= nil end), 'Completion request timed out')
  assert(response[1].textEdit.range.start.character == 8, 'Completion must replace @')
  keys('A<S-CR>Second line')
  assert(vim.wait(3000, function() return vim.api.nvim_buf_line_count(buf) == 2 end),
    'Shift+Enter did not insert a newline')
  vim.api.nvim_exec_autocmds('TextChangedI', { buffer = buf })
  assert(vim.api.nvim_win_get_config(win).height == 2)
  keys('<CR>')
  assert(vim.wait(3000, function() return value ~= nil end), 'Submit timed out')
  assert(value == 'Explain @this\nSecond line', vim.inspect(value))
  assert(vim.api.nvim_get_current_win() == parent)

  value = nil
  local edge_lines = {}
  for _ = 1, 30 do edge_lines[#edge_lines + 1] = string.rep('x', 120) end
  vim.api.nvim_buf_set_lines(0, 0, -1, false, edge_lines)
  vim.api.nvim_win_set_cursor(parent, { 30, 110 })
  vim.cmd('normal! zb')
  local edge_position = vim.api.nvim_win_get_position(parent)
  local edge_cursor = vim.api.nvim_win_call(parent, function()
    return { vim.fn.winline(), vim.fn.wincol() }
  end)
  require('opvi.ui.ask').open('first\nsecond\nthird\nfourth', context, function(input) value = input or false end)
  local edge_config = vim.api.nvim_win_get_config(0)
  assert(edge_config.height == 4, 'Window did not expand for default text')
  assert(edge_config.row == math.min(edge_position[1] + edge_cursor[1] - 2,
    vim.o.lines - edge_config.height - 3),
    'Ask should shift upward near the bottom edge')
  assert(edge_config.col == math.min(edge_position[2] + edge_cursor[2] - 1,
    vim.o.columns - edge_config.width - 2), 'Ask should stay inside the right edge')
  keys('<Esc>')
  assert(vim.wait(3000, function() return value ~= nil end), 'Cancel timed out')
  assert(value == false)
  value = nil
  vim.api.nvim_win_set_cursor(parent, { 1, 0 })
  vim.cmd('normal! zt')
  local top_position = vim.api.nvim_win_get_position(parent)
  local top_line = vim.api.nvim_win_call(parent, function() return vim.fn.winline() end)
  require('opvi.ui.ask').open('', context, function(input) value = input or false end)
  assert(vim.api.nvim_win_get_config(0).row == math.max(0, top_position[1] + top_line - 2),
    'Ask should remain visible near the top edge')
  keys('<Esc>')
  assert(vim.wait(3000, function() return value ~= nil end), 'Cancel timed out')
  assert(value == false)
  print('PASS multiline ask, resize, completion, submit and cancel')
end
local ok, err = xpcall(main, debug.traceback)
if not ok then io.stderr:write(err .. '\n'); vim.cmd('cquit 1') else vim.cmd('qa!') end
