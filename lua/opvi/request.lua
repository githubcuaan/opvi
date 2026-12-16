local M = { generation = 0, pending = {} }
local function valid(id) return type(id) == 'string' and id:match('^ses[%w_-]+$') end

function M.cancel()
  M.generation = M.generation + 1
  local pending = M.pending
  M.pending = {}
  for _, cleanup in pairs(pending) do cleanup() end
end

function M.ready(target, callback)
  local deadline = vim.uv.now() + require('opvi.config').opts.session.request_timeout
  local generation = M.generation
  local function poll()
    if generation ~= M.generation then return end
    if vim.uv.now() >= deadline then
      return callback(nil, 'TUI companion unavailable; update tmux-ocnest and open the TUI')
    end
    require('opvi.tmux').session_option(target.id or target.target, '@opencode_session_bridge',
      function(value, err)
        if generation ~= M.generation then return end
        if not value then return callback(nil, err) end
        local stamp = value:match('^2:(%d+):')
        if stamp and math.abs(vim.uv.gettimeofday() * 1000 - tonumber(stamp)) < 3000 then
          return callback(true)
        end
        vim.defer_fn(poll, 200)
      end, target.socket)
  end
  poll()
end

function M.open(target, id, callback)
  if not valid(id) then return callback(nil, 'Invalid conversation ID') end
  local tmux = require('opvi.tmux')
  local token = vim.fn.sha256(tostring(vim.uv.hrtime()) .. ':' .. tostring(vim.fn.getpid()) .. ':' .. id)
  local name, socket = target.id or target.target, target.socket
  local deadline = vim.uv.now() + require('opvi.config').opts.session.request_timeout
  local generation = M.generation
  local function active() return generation == M.generation end
  local function get(option, cb) tmux.session_option(name, option, cb, socket) end
  local function set(option, value, cb) tmux.set_session_option(name, option, value, cb, socket) end
  local finished = false
  local function cleanup()
    -- Only the holder of this request's token may clean up the shared options.
    get('@opencode_session_request', function(raw)
      local success, value = pcall(vim.json.decode, raw or '')
      if success and type(value) == 'table' and value.token == token then
        set('@opencode_session_request', nil, function() end)
      end
    end)
    get('@opencode_session_request_result', function(raw)
      local success, result = pcall(vim.json.decode, raw or '')
      if success and type(result) == 'table' and result.token == token then
        set('@opencode_session_request_result', nil, function() end)
      end
    end)
  end
  M.pending[token] = cleanup
  local function finish(ok, err)
    if finished then return end
    finished = true
    M.pending[token] = nil
    cleanup()
    if active() then callback(ok, err) end
  end
  local function check()
    if not active() or finished then return end
    if vim.uv.now() >= deadline then return finish(nil, 'TUI did not open conversation ' .. id .. ' (timeout)') end
    get('@opencode_session_request_result', function(raw, err)
      if not active() or finished then return end
      if not raw then return finish(nil, err) end
      local ok, result = pcall(vim.json.decode, raw)
      if ok and type(result) == 'table' and result.token == token then
        if result.ok ~= true then return finish(nil, result.error or 'TUI could not open conversation ' .. id) end
        return tmux.binding(name, function(bound, binding_error)
          if not active() or finished then return end
          if not bound then return finish(nil, binding_error) end
          if bound == id then return finish(true) end
          if bound ~= '' then return finish(nil, 'TUI switched to another conversation; ask again') end
          vim.defer_fn(check, 100)
        end, socket)
      end
      vim.defer_fn(check, 100)
    end)
  end
  M.ready(target, function(ok, ready_error)
    if not active() or finished then return end
    if not ok then return finish(nil, ready_error) end
    set('@opencode_session_request',
          vim.json.encode({ token = token, action = 'open', sessionID = id }), function(result, failure)
            if not active() or finished then return end
            if result == nil then return finish(nil, failure) end
            check()
          end)
  end)
end

return M
