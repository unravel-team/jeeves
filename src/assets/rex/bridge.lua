-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2026 Unravel.tech, Vedang Manerikar
-- Shared by the config actions and the optional block. Never eval CLI output.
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
    local args = {session_id=ctx.session_id}
    -- Action streams are already attached. A plugin stream is not.
    local view
    if ctx.block_id then view = api.call('session.attach',args).view
    else view = api.call('session.view',args) end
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
      assert((os.getenv(key) or '')=='','Rex inherited '..key..'; use a clean operator environment')
    end
    local cmd = {exe}
    for _,a in ipairs(argv) do cmd[#cmd+1]=a end
    cmd[#cmd+1]='--home'
    cmd[#cmd+1]=home
    local result = rex.exec(cmd,{timeout=5,stdin=stdin})
    local command = 'Jeeves '..argv[1]
    if result and result.timed_out then error(command..' timed out after 5s',0) end
    if result and result.code==1 and argv[1]=='report' then
      local ok,failure = pcall(rex.json.decode,result.stdout)
      if ok and failure and failure.status=='runtime_error' and failure.message:match('^stale:') then error('stale',0) end
    end
    if not result or not result.ok or result.code~=0 then
      error(command..' failed'..(result and result.code and ' (exit '..result.code..')' or ''),0)
    end
    local obj = rex.json.decode(result.stdout)
    assert(type(obj)=='table' and obj.status=='ok' and obj.schema==1,'Invalid Jeeves response')
    return obj
  end
  function api.export(x)
    local obj = api.run({'artifact',x.project,x.id,'--if-revision',x.revision,'--json'})
    local name = x.path:match('[^/]+$')
    assert(name and name~='.' and name~='..' and not name:find('%c'),'Unsafe evidence name')
    local suffix = '/evidence/'..x.revision..'/'..name
    assert(obj.item.id==x.id and obj.item.revision==x.revision and obj.viewer_path and
      obj.viewer_path:sub(1,1)=='/' and obj.viewer_path:sub(-#suffix)==suffix,'Export unavailable')
    return obj.viewer_path
  end
  function api.window(session,label,layout)
    return api.call('session.new_window',{session_id=session,window_label=label,focus=true,layout=layout})
  end
  function api.viewer(path) return {block={flavor='com.superlogical.viewer.file',options={path=path}}} end
  function api.browser(path) return {block={flavor='com.superlogical.fs.browser',options={working_dir=path}}} end
  return api
end
