local M = { entries = {}, results = {} }
local ns = vim.api.nvim_create_namespace('OpviStatus')
local highlight_group = vim.api.nvim_create_augroup('OpviStatusHighlights', { clear = true })

local ticker
local frame = 1
local managed_highlights = {}

local TOOL_LABELS = {
  bash = 'đang chạy lệnh (bash)',
  edit = 'đang sửa file (edit)',
  glob = 'đang tìm file (glob)',
  grep = 'đang tìm kiếm (grep)',
  patch = 'đang sửa file (patch)',
  read = 'đang đọc file (read)',
  task = 'đang chạy agent (task)',
  webfetch = 'đang tải trang (webfetch)',
  write = 'đang ghi file (write)',
}

local SPINNER = {
  '  󰮯   ',
  '    ',
  '  󰮯  ',
  '     ',
  '    󰮯 ',
  '      ',
}

local ICON_SETS = {
  ascii = {
    spinner = { '-', '\\', '|', '/' },
    idle = '*', retry = '!', error = 'x', success = 'ok',
  },
  unicode = {
    spinner = SPINNER,
    idle = '●', retry = '⚠', error = '✗', success = '✓',
  },
  nerd = {
    spinner = SPINNER,
    idle = '󰑮', retry = '⚠', error = '✗', success = '✓',
  },
}

local function status_config() return require('opvi.config').opts.status end

local function define_highlight(name, value)
  local current = vim.api.nvim_get_hl(0, { name = name })
  -- Keep user-provided groups; refresh only groups previously set by Opvi.
  if vim.tbl_isempty(current) or vim.deep_equal(current, managed_highlights[name]) then
    vim.api.nvim_set_hl(0, name, value)
    managed_highlights[name] = vim.api.nvim_get_hl(0, { name = name })
  end
end

local function define_highlights()
  define_highlight('OpviStatusTool', { link = 'DiagnosticInfo' })
  define_highlight('OpviStatusRetry', { link = 'DiagnosticWarn' })
  define_highlight('OpviStatusError', { link = 'DiagnosticError' })
  define_highlight('OpviStatusElapsed', { link = 'Comment' })
  local comment = vim.api.nvim_get_hl(0, { name = 'Comment', link = false })
  define_highlight('OpviStatusPending', {
    fg = comment.fg, ctermfg = comment.ctermfg, italic = true,
  })
end

vim.api.nvim_create_autocmd('ColorScheme', {
  group = highlight_group,
  callback = define_highlights,
})

local function icons()
  local configured = status_config().icons
  local style = type(configured) == 'string' and configured or 'auto'
  if style == 'auto' then style = vim.g.have_nerd_font and 'nerd' or 'ascii' end
  local base = ICON_SETS[style] or ICON_SETS.ascii
  if type(configured) ~= 'table' then return base end
  return vim.tbl_extend('force', {}, base, configured)
end

local function elapsed(started)
  local seconds = math.max(0, math.floor((vim.uv.now() - started) / 1000))
  if seconds < 60 then return seconds .. 's' end
  local minutes = math.floor(seconds / 60)
  if minutes < 60 then return string.format('%dm %02ds', minutes, seconds % 60) end
  return string.format('%dh %02dm', math.floor(minutes / 60), minutes % 60)
end

local function shorten(text, width)
  if width <= 1 then return '…' end
  if vim.api.nvim_strwidth(text) <= width then return text end
  local result, used = '', 0
  for char in text:gmatch('[%z\1-\127\194-\244][\128-\191]*') do
    local char_width = vim.api.nvim_strwidth(char)
    if used + char_width > width - 1 then return result .. '…' end
    result, used = result .. char, used + char_width
  end
  return result
end

local function flat(text)
  return vim.trim(tostring(text or ''):gsub('%s+', ' '))
end

local KINDS = {
  error = {
    group = 'OpviStatusError',
    icon = function(icons_now) return icons_now.error or 'x' end,
    text = function(entry) return flat(entry.error) end,
  },
  retry = {
    group = 'OpviStatusRetry',
    icon = function(icons_now) return icons_now.retry or '!' end,
    text = function() return 'mất kết nối, đang thử lại…' end,
  },
  tool = {
    group = 'OpviStatusTool',
    text = function(entry)
      return TOOL_LABELS[entry.tool] or ('đang dùng ' .. tostring(entry.tool))
    end,
  },
  active = {
    group = 'OpviStatusPending',
    text = function(entry)
      if entry.state == 'submitted' then return 'đang gửi…' end
      return 'đang xử lý…'
    end,
  },
}

local function kind_for(entry) return KINDS[entry.kind] or KINDS.active end
local function status_text(entry) return kind_for(entry).text(entry) end
local function status_group(entry) return kind_for(entry).group end

local function active_icon(entry, icons_now)
  local kind = kind_for(entry)
  if kind.icon then return kind.icon(icons_now) end
  local frames = icons_now.spinner
  if status_config().spinner and type(frames) == 'table' and #frames > 0 then
    return frames[(frame - 1) % #frames + 1]
  end
  return icons_now.idle or '*'
end

local function buffer_visible(buf)
  return vim.api.nvim_buf_is_valid(buf) and #vim.fn.win_findbuf(buf) > 0
end

local function draw(entry, force)
  if not entry.decorate or not vim.api.nvim_buf_is_valid(entry.buf) then return end
  if not force and not buffer_visible(entry.buf) then return end
  define_highlights()
  local row = entry.row
  if entry.mark then
    local position = vim.api.nvim_buf_get_extmark_by_id(entry.buf, ns, entry.mark, {})
    if #position > 0 then row = position[1] end
  end
  row = math.min(row, vim.api.nvim_buf_line_count(entry.buf) - 1)
  local window = vim.fn.bufwinid(entry.buf)
  local width = window ~= -1 and vim.api.nvim_win_get_width(window) or vim.o.columns
  local position = status_config().position
  local icons_now = icons()
  local icon = active_icon(entry, icons_now)
  local prefix = position == 'above' and (icon .. ' ') or ('  ' .. icon .. ' ')
  local suffix = status_config().show_elapsed and entry.kind ~= 'error'
    and (' · ' .. elapsed(entry.started)) or ''
  local line_width = 0
  if position == 'eol' then
    local line = vim.api.nvim_buf_get_lines(entry.buf, row, row + 1, false)[1] or ''
    line_width = vim.fn.strdisplaywidth(line)
  end
  local available = width - line_width - vim.api.nvim_strwidth(prefix) - vim.api.nvim_strwidth(suffix)
  if available < 1 then
    if entry.mark then
      vim.api.nvim_buf_del_extmark(entry.buf, ns, entry.mark)
      entry.mark = nil
    end
    return
  end
  local text = shorten(status_text(entry), math.min(60, available))
  local group = status_group(entry)
  local chunks = { { prefix, group }, { text, group } }
  if suffix ~= '' then
    chunks[#chunks + 1] = { suffix, 'OpviStatusElapsed' }
  end
  local opts = { id = entry.mark, priority = 100 }
  if position == 'above' then
    opts.virt_lines = { chunks }
    opts.virt_lines_above = true
  else
    opts.virt_text = chunks
    opts.virt_text_pos = 'eol'
  end
  entry.mark = vim.api.nvim_buf_set_extmark(entry.buf, ns, row, 0, opts)
end

local function stop_ticker()
  if not ticker then return end
  ticker:stop()
  ticker:close()
  ticker = nil
end

local function ticker_needed()
  if not status_config().spinner and not status_config().show_elapsed then return false end
  for _, entry in pairs(M.entries) do
    if entry.decorate then return true end
  end
  return false
end

local function ensure_ticker()
  if ticker or not ticker_needed() then return end
  local interval = status_config().spinner and math.max(16, status_config().spinner_interval or 120) or 1000
  ticker = vim.uv.new_timer()
  ticker:start(interval, interval, vim.schedule_wrap(function()
    if not ticker_needed() then return stop_ticker() end
    if status_config().spinner then frame = frame + 1 end
    for _, entry in pairs(M.entries) do draw(entry) end
  end))
end

local function remove(entry, keep_mark)
  M.entries[entry.key] = nil
  if entry.timer then
    entry.timer:stop(); entry.timer:close(); entry.timer = nil
  end
  if not keep_mark and entry.mark and vim.api.nvim_buf_is_valid(entry.buf) then
    vim.api.nvim_buf_del_extmark(entry.buf, ns, entry.mark)
  end
  if not ticker_needed() then stop_ticker() end
end

function M.clear(buf)
  local active = {}
  for _, entry in pairs(M.entries) do
    if entry.mark then
      active[entry.buf] = active[entry.buf] or {}
      active[entry.buf][entry.mark] = true
    end
  end
  for _, buffer in ipairs(buf and { buf } or vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(buffer) then
      for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buffer, ns, 0, -1, {})) do
        if not (active[buffer] and active[buffer][mark[1]]) then
          vim.api.nvim_buf_del_extmark(buffer, ns, mark[1])
        end
      end
    end
  end
end

function M.stop(buf)
  for _, entry in pairs(vim.tbl_extend('force', {}, M.entries)) do
    if not buf or entry.buf == buf then remove(entry) end
  end
  if buf then
    if vim.api.nvim_buf_is_valid(buf) then vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1) end
  else
    for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_is_valid(buffer) then vim.api.nvim_buf_clear_namespace(buffer, ns, 0, -1) end
    end
  end
end

function M.track(session, context, message_id, decorate)
  if not status_config().enabled then return end
  local key = session.id .. ':' .. message_id
  local buf = context.buf == 0 and vim.api.nvim_get_current_buf() or context.buf
  local entry = {
    key = key,
    buf = buf,
    decorate = decorate,
    row = (context.range and context.range.from[1] or context.cursor[1]) - 1,
    started = vim.uv.now(),
    kind = 'active',
    state = 'submitted',
  }
  if M.entries[key] then remove(M.entries[key]) end
  M.entries[key] = entry
  draw(entry)
  ensure_ticker()
  local poll_interval = status_config().interval
  local timeout = status_config().timeout
  local function alive() return M.entries[key] == entry end
  local function finish(result)
    if result.state ~= 'succeeded' then
      entry.kind, entry.error = 'error', result.error or result.state
      draw(entry, true)
      vim.notify('Opvi: ' .. result.state .. (result.error and (': ' .. result.error) or ''), vim.log.levels.ERROR)
    end
    remove(entry, result.state ~= 'succeeded')
    M.results[key] = result
    vim.api.nvim_exec_autocmds('User', {
      pattern = 'OpviPromptFinished',
      data = {
        session_id = session.id, message_id = message_id, state = result.state, error = result.error,
      }
    })
  end
  entry.timer = vim.uv.new_timer()
  entry.timer:start(0, poll_interval, vim.schedule_wrap(function()
    if not alive() or entry.inflight then return end
    if not vim.api.nvim_buf_is_valid(entry.buf) then
      remove(entry); return
    end
    if vim.uv.now() - entry.started > timeout then
      return finish({ state = 'unknown', error = 'Status tracking timed out; execution may still be running' })
    end
    entry.inflight = true
    require('opvi.tmux').binding(session.target, function(id, binding_error)
      if not alive() then return end
      if not id then
        entry.inflight, entry.last_error = false, binding_error
        entry.kind = 'retry'
        draw(entry)
        return
      end
      if id ~= session.id then
        remove(entry); return
      end
      require('opvi.progress').read(session.id, message_id, function(result, err)
        entry.inflight = false
        if not alive() then return end
        if not result then
          entry.last_error = err
          entry.kind = 'retry'
          draw(entry)
          return
        end
        entry.last_error = nil
        if result.finished then return finish(result) end
        entry.state = result.state
        entry.tool = result.tool
        entry.kind = result.tool and 'tool' or 'active'
        draw(entry)
      end, alive)
    end, session.socket)
  end))
end

return M
