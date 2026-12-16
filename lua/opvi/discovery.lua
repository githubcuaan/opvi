local M = {}

local function encode(value)
  return tostring(value):gsub('([^%w%-%._~])', function(char) return string.format('%%%02X', char:byte()) end)
end

function M.list(directory, target, callback)
  local api, tmux = require('opvi.transport'), require('opvi.tmux')
  local sessions, seen = {}, {}
  local function page(cursor)
    local path = '/api/session?directory=' .. encode(directory) .. '&parentID=null&archived=false&order=desc'
    if not cursor then path = path .. '&limit=' .. tostring(require('opvi.config').opts.session.page_size) end
    if cursor then path = path .. '&cursor=' .. encode(cursor) end
    api.request('get', path, nil, function(body, err)
      if not body then return callback(nil, err) end
      if type(body.data) ~= 'table' or type(body.cursor) ~= 'table' then
        return callback(nil, 'Invalid session list')
      end
      for _, item in ipairs(body.data) do
        if type(item) == 'table' and type(item.id) == 'string' and item.id:match('^ses[%w_-]+$')
          and type(item.location) == 'table' and item.location.directory == directory
          and not item.parentID and not item.archived then
          sessions[#sessions + 1] = item
        end
      end
      local next_cursor = body.cursor.next
      if next_cursor and #body.data > 0 then
        if type(next_cursor) ~= 'string' or seen[next_cursor] then return callback(nil, 'Invalid session cursor') end
        seen[next_cursor] = true
        return page(next_cursor)
      end
      tmux.bindings(target.prefix or 'opencode-', function(bound, binding_error)
        if not bound then return callback(nil, binding_error) end
        local available = {}
        for _, item in ipairs(sessions) do
          if not bound[item.id] or bound[item.id] == target.target then available[#available + 1] = item end
        end
        callback(available)
      end, target.socket)
    end)
  end
  page()
end

function M.pick(items, callback, always)
  if not always and #items == 0 then return callback('new') end
  if not always and #items == 1 then return callback(items[1].id) end
  local options = {}
  for _, item in ipairs(items) do options[#options + 1] = item end
  options[#options + 1] = { id = 'new', title = 'New conversation' }
  vim.ui.select(options, {
    prompt = 'OpenCode conversation:',
    format_item = function(item) return (item.title or item.id) .. (item.id == 'new' and '' or ' (' .. item.id .. ')') end,
  }, function(item) callback(item and item.id or nil) end)
end

return M
