local M = { pending = {}, generation = 0 }

function M.connect(directory, callback, select_session)
  local generation = M.generation
  local tmux, api = require('opvi.tmux'), require('opvi.transport')
  local discovery, request = require('opvi.discovery'), require('opvi.request')
  local config = require('opvi.config').opts
  require('opvi.state').set('connecting')
  tmux.resolve(directory, function(target, err)
    if generation ~= M.generation then return end
    if not target then return callback(nil, err) end
    local lock_key = (target.socket or '') .. ':' .. target.target
    local key = lock_key .. (select_session and ':select' or '')
    if M.pending[key] then
      table.insert(M.pending[key], callback); return
    end
    M.pending[key] = { callback }
    local release
    local function finish(value, failure)
      if release then
        release(); release = nil
      end
      if generation ~= M.generation then return end
      local callbacks = M.pending[key] or {}
      M.pending[key] = nil
      if value then
        M.connected = value
        require('opvi.state').set('connected', value, value.title)
      elseif failure == 'cancelled' then
        if M.connected then
          require('opvi.state').set('connected', M.connected, M.connected.title)
        else
          require('opvi.state').clear()
        end
      else
        require('opvi.state').set('error', M.connected, nil, failure)
      end
      for _, cb in ipairs(callbacks) do cb(value, failure) end
    end
    local function validate(id, target_id)
      api.request('get', '/api/session/' .. id, nil, function(body, failure)
        if generation ~= M.generation then return end
        local data = body and body.data
        if type(data) ~= 'table' or data.id ~= id or type(data.location) ~= 'table'
            or type(data.location.directory) ~= 'string' then
          return finish(nil, failure or 'Invalid or stale session binding')
        end
        finish({ id = id, target = target_id, socket = target.socket, cwd = data.location.directory, title = data.title })
      end)
    end
    local function with_lock(target_id, choice, expected)
      require('opvi.lock').acquire(lock_key, function(unlock, failure)
        if generation ~= M.generation then
          if unlock then unlock() end; return
        end
        if not unlock then return finish(nil, failure) end
        release = unlock
        tmux.binding(target_id, function(current, binding_error)
          if generation ~= M.generation then return end
          if not current then return finish(nil, binding_error) end
          if select_session and current ~= expected then
            return finish(nil, 'Conversation changed while selecting; ask again')
          end
          if current ~= '' and (not select_session or current == choice) then
            return validate(current, target_id)
          end
          local legacy = config.session.create == 'api'
          if not legacy and not choice then return finish(nil, 'No conversation selected') end
          if legacy and select_session and current ~= '' and current ~= choice then
            return finish(nil, 'Switching conversations requires the TUI companion')
          end
          local function open(id)
            if legacy then
              return tmux.binding(target_id, function(bound, read_error)
                if generation ~= M.generation then return end
                if not bound then return finish(nil, read_error) end
                if bound ~= '' then return finish(nil, 'Binding changed during creation; unbound conversation: ' .. id) end
                tmux.bind(target_id, id, function(result, bind_error)
                  if generation ~= M.generation then return end
                  if result == nil then return finish(nil, bind_error) end
                  validate(id, target_id)
                end)
              end, target.socket)
            end
            request.open({ id = target_id, socket = target.socket }, id, function(ok, open_error)
              if generation ~= M.generation then return end
              if not ok then
                return finish(nil,
                  (open_error or 'TUI could not open conversation') .. '; conversation: ' .. id)
              end
              validate(id, target_id)
            end)
          end
          if choice ~= 'new' then return open(choice) end
          local function create()
            api.request('get', '/api/info', nil, function(info, ready_error)
              if generation ~= M.generation then return end
              if not info then return finish(nil, ready_error) end
              local body = { location = { directory = directory } }
              if not legacy then
                body.id = 'ses_opvi_' .. vim.fn.sha256(tostring(vim.uv.hrtime()) .. ':' .. lock_key):sub(1, 24)
              end
              api.request('post', '/api/session', body, function(created, create_error)
                if generation ~= M.generation then return end
                local data = created and created.data
                if type(data) ~= 'table' or type(data.id) ~= 'string' or not data.id:match('^ses[%w_-]+$')
                    or (body.id and data.id ~= body.id) then
                  return finish(nil, create_error or 'Invalid created session ID')
                end
                open(data.id)
              end, true)
            end, true)
          end
          if legacy then
            create()
          else
            request.ready({ id = target_id, socket = target.socket }, function(ok, ready_error)
              if generation ~= M.generation then return end
              if not ok then return finish(nil, ready_error) end
              create()
            end)
          end
        end, target.socket)
      end)
    end
    tmux.ensure(target, function(target_id, failure)
      if generation ~= M.generation then return end
      if not target_id then return finish(nil, failure) end
      tmux.binding(target_id, function(id, binding_error)
        if generation ~= M.generation then return end
        if not id then return finish(nil, binding_error) end
        if not select_session and id ~= '' then return validate(id, target_id) end
        if not select_session and config.session.create == 'api' then return with_lock(target_id, 'new') end
        discovery.list(directory, target, function(items, list_error)
          if generation ~= M.generation then return end
          if not items then return finish(nil, list_error) end
          discovery.pick(items, function(choice)
            if generation ~= M.generation then return end
            if not choice then return finish(nil, 'cancelled') end
            with_lock(target_id, choice, id)
          end, select_session)
        end)
      end, target.socket)
    end)
  end)
end

function M.disconnect()
  M.generation = M.generation + 1
  M.pending = {}
  M.connected = nil
  require('opvi.state').clear()
  require('opvi.request').cancel()
  require('opvi.lock').cancel()
end

return M
