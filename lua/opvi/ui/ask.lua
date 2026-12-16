local M = {}

function M.open(default, context, callback)
  local config = require('opvi.config').opts.ask
  local parent = vim.api.nvim_get_current_win()
  local mode = vim.fn.mode()
  local buf = vim.api.nvim_create_buf(false, true)
  local lines = vim.split(default or '', '\n', { plain = true })
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].filetype = 'opvi_ask'
  vim.bo[buf].omnifunc = 'v:lua.opvi_omnifunc'
  vim.bo[buf].completefunc = 'v:lua.opvi_omnifunc'
  local width = math.min(vim.o.columns - 4, math.max(40, math.floor(vim.o.columns * 0.7)))
  local function height()
    return math.min(math.max(3, vim.api.nvim_buf_line_count(buf)), math.max(1, math.min(12, vim.o.lines - 6)))
  end
  local win = vim.api.nvim_open_win(buf, true, {
    relative = 'editor', style = 'minimal', border = 'rounded',
    title = ' 󰚩 ' .. vim.trim(config.prompt) .. ' ', title_pos = 'left',
    footer = ' Insert: Enter newline  Normal: Enter send  Esc: normal/cancel ', footer_pos = 'right',
    width = width, height = height(),
    row = math.max(0, math.floor((vim.o.lines - height()) / 2) - 1),
    col = math.max(0, math.floor((vim.o.columns - width) / 2)),
  })
  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true
  local ns = vim.api.nvim_create_namespace('opvi_ask')
  local group = vim.api.nvim_create_augroup('OpviAsk' .. buf, { clear = true })
  local closed = false
  local function finish(value)
    if closed then return end
    closed = true
    vim.api.nvim_del_augroup_by_id(group)
    if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
    if vim.api.nvim_buf_is_valid(buf) then vim.api.nvim_buf_delete(buf, { force = true }) end
    if vim.api.nvim_win_is_valid(parent) then
      vim.api.nvim_set_current_win(parent)
      if mode == 'i' then vim.cmd('startinsert') end
    end
    callback(value)
  end
  local function update()
    if not vim.api.nvim_buf_is_valid(buf) then return end
    if vim.api.nvim_win_is_valid(win) then
      local opts = vim.api.nvim_win_get_config(win)
      opts.height = height()
      opts.row = math.max(0, math.floor((vim.o.lines - opts.height) / 2) - 1)
      vim.api.nvim_win_set_config(win, opts)
    end
    vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    for row, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
      for start, token, finish_col in line:gmatch('()(@[%w_]+)()') do
        if require('opvi.context').builders()[token] then
          vim.api.nvim_buf_set_extmark(buf, ns, row - 1, start - 1,
            { end_col = finish_col - 1, hl_group = 'OpviContextPlaceholder' })
        end
      end
    end
  end
  vim.api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI' }, { group = group, buffer = buf, callback = update })
  vim.api.nvim_create_autocmd('WinClosed', { group = group, pattern = tostring(win),
    callback = function() vim.schedule(function() finish(nil) end) end })
  vim.keymap.set('n', '<CR>', function()
    finish(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n'))
  end, { buffer = buf })
  vim.keymap.set('n', '<Esc>', function() finish(nil) end, { buffer = buf })
  vim.lsp.start(vim.tbl_extend('force', require('opvi.ui.cmp'), { opvi_bufnr = buf }), {
    bufnr = buf,
    reuse_client = function(client) return client.config.opvi_bufnr == buf end,
  })
  update()
  vim.api.nvim_win_set_cursor(win, { #lines, #lines[#lines] })
  vim.cmd('startinsert')
end
_G.opvi_completion = function(_, line)
  local prefix, word = line:match('^(.-)(@[%w_]*)$')
  if not prefix then return {} end
  local out = {}
  for key in pairs(require('opvi.context').builders()) do
    if key:sub(1, #word) == word then table.insert(out, prefix .. key) end
  end
  table.sort(out)
  return out
end
_G.opvi_omnifunc = function(findstart, base)
  if findstart == 1 then
    local before = vim.api.nvim_get_current_line():sub(1, vim.api.nvim_win_get_cursor(0)[2])
    return (before:find('@[%w_]*$') or (#before + 1)) - 1
  end
  return _G.opvi_completion('', base)
end
return M
