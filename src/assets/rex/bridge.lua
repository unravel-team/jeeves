-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2026 Unravel.tech, Vedang Manerikar
-- Shared by the config actions and the optional block. Never eval CLI output.
local function decode(s)
  -- Jeeves emits UTF-8 strings, integer counts, arrays without null elements,
  -- and nullable object fields. Zig only escapes ASCII controls as \uXXXX.
  local at = 1
  local function peek()
    at = s:find('%S',at) or #s+1
    return s:sub(at,at)
  end
  local escapes = {n='\n',t='\t',r='\r',b='\b',f='\f',['/']='/', ['"']='"',['\\']='\\'}
  local function str()
    assert(peek() == '"')
    local chunks = {}
    at = at+1
    while true do
      local stop = assert(s:find('["\\%c]',at))
      chunks[#chunks+1] = s:sub(at,stop-1)
      at = stop+1
      if s:sub(stop,stop)=='"' then return table.concat(chunks) end
      assert(s:sub(stop,stop)=='\\')
      local esc = s:sub(at,at)
      at = at+1
      if esc == 'u' then
        local code = assert(s:sub(at,at+3):match('^00%x%x$'))
        chunks[#chunks+1] = string.char(tonumber(code,16)); at = at+4
      else chunks[#chunks+1] = assert(escapes[esc]) end
    end
  end
  local function value(depth)
    assert(depth < 16)
    local c = peek()
    if c == '"' then return str() end
    if c == '{' or c == '[' then
      local close = c == '{' and '}' or ']'
      local result,seen = {},{}
      at = at+1
      if peek() ~= close then
        repeat
          local key = #result+1
          if c == '{' then
            key = str(); assert(not seen[key] and peek()==':'); seen[key]=true; at=at+1
          end
          result[key] = value(depth+1)
          if peek() == close then break end
          assert(peek()==','); at=at+1
        until false
      end
      at=at+1
      return result
    end
    local token = assert(s:match('^[%w%-]+',at))
    at=at+#token
    if token=='null' then return nil end
    if token=='true' or token=='false' then return token=='true' end
    return assert(tonumber(token:match('^%-?%d+$')))
  end
  local obj = value(0)
  assert(peek()=='' and obj.status=='ok' and obj.schema==1,'Invalid Jeeves response')
  return obj
end

return function(rex,home,exe)
  local api = {}
  function api.call(method,args)
    local result,why = rex.call(method,args)
    if not result then error(why or method..' failed') end
    return result
  end
  function api.session(ctx)
    assert(not ctx.server and ctx.session_id and ctx.session_id~='', 'Select a local manager session')
    local host = api.call('server.status',{}).host_id
    assert(type(host)=='string' and host~='' and (not ctx.host_id or ctx.host_id==host),'Wrong manager host')
    local view = api.call('session.view',{session_id=ctx.session_id})
    assert(view.session_id==ctx.session_id,'Session changed')
    return host,view
  end
  function api.blocks(view,host,creator,flavor)
    local matches = {}
    for _,win in ipairs(view.windows) do
      for _,layer in ipairs(win.layers) do
        for _,b in ipairs(layer.blocks) do
          if b.creator_name==creator and b.flavor==flavor and b.host_id==host and
             (not b.host or b.host=='') and not b.availability and b.block_id and b.block_id~='' then
            matches[b.block_id] = win.window_id
          end
        end
      end
    end
    return matches
  end
  function api.run(argv,stdin)
    for _,key in ipairs({'JEEVES_HOST','JEEVES_FORWARDED','JEEVES_DEPUTY','JEEVES_WORKER_NAME',
        'JEEVES_WORKER_SESSION_ID','JEEVES_WORKER_PID'}) do
      assert((os.getenv(key) or '')=='','Use a clean local operator environment')
    end
    local cmd = {exe,'--home',home}
    for _,a in ipairs(argv) do cmd[#cmd+1]=a end
    local result = rex.exec(cmd,{timeout=5,stdin=stdin})
    assert(result and result.ok and not result.timed_out and result.exit_code==0,'Jeeves command failed; check in a trusted terminal')
    return decode(result.stdout)
  end
  function api.export(x)
    local obj = api.run({'artifact',x.project,x.id,'--if-revision',x.revision,'--json'})
    assert(obj.item.id==x.id and obj.item.revision==x.revision and obj.viewer_path and
      obj.viewer_path:sub(1,1)=='/' and obj.viewer_path:match('/evidence/(%x+)$')==x.revision,'Export unavailable')
    return obj.viewer_path
  end
  function api.window(session,label,layout)
    return api.call('session.new_window',{session_id=session,window_label=label,focus=true,layout=layout})
  end
  function api.viewer(path) return {block={flavor='com.superlogical.viewer.file',options={path=path}}} end
  function api.browser(path) return {block={flavor='com.superlogical.fs.browser',options={working_dir=path}}} end
  return api
end
