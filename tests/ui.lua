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
  require('opvi.ui.ask').open('Explain @this', context, function(input) value = input or false end)
  local buf = vim.api.nvim_get_current_buf()
  local win = vim.api.nvim_get_current_win()
  assert(vim.bo[buf].filetype == 'opvi_ask')
  assert(vim.api.nvim_win_get_config(win).height >= 3)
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
  assert(vim.api.nvim_win_get_config(win).height >= 3)
  keys('<CR>')
  assert(vim.wait(3000, function() return value ~= nil end), 'Submit timed out')
  assert(value == 'Explain @this\nSecond line', vim.inspect(value))
  assert(vim.api.nvim_get_current_win() == parent)

  value = nil
  require('opvi.ui.ask').open('first\nsecond\nthird\nfourth', context, function(input) value = input or false end)
  assert(vim.api.nvim_win_get_config(0).height == 4, 'Window did not expand for default text')
  keys('<Esc>')
  assert(vim.wait(3000, function() return value ~= nil end), 'Cancel timed out')
  assert(value == false)
  print('PASS multiline ask, resize, completion, submit and cancel')
end
local ok, err = xpcall(main, debug.traceback)
if not ok then io.stderr:write(err .. '\n'); vim.cmd('cquit 1') else vim.cmd('qa!') end
