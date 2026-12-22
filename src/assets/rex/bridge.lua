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
    local timeout = (argv[1]=='local-changes' or argv[1]=='housekeeping' or argv[1]=='overview' or argv[1]=='read') and 60 or 5
    local result = rex.exec(cmd,{timeout=timeout,stdin=stdin})
    local command = 'Jeeves '..argv[1]
    if result and result.timed_out then error(command..' timed out after '..timeout..'s',0) end
    if result and result.code==1 and argv[1]=='housekeeping' and argv[2]=='act' then
      local ok,failure=pcall(rex.json.decode,result.stdout)
      if ok and failure and failure.status=='runtime_error' and type(failure.message)=='string' then
        error(failure.message,0)
      end
    end
    if result and result.code==1 and argv[1]=='report' then
      local ok,failure = pcall(rex.json.decode,result.stdout)
      if ok and failure and failure.status=='runtime_error' and failure.message:match('^stale:') then error('stale',0) end
    end
    if not result or not result.ok or result.code~=0 then
      error(command..' failed'..(result and result.code and ' (exit '..result.code..')' or ''),0)
    end
    local obj = rex.json.decode((result.stdout:gsub('[\r\n]+$','')))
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
  local viewer,browser = 'com.superlogical.viewer.file','com.superlogical.fs.browser'
  local function file(path)
    return {block={flavor=viewer,label='Jeeves preview',options={path=path}}}
  end
  local function folder(path,label)
    return {block={flavor=browser,label=label,options={working_dir=path}}}
  end

  -- Inspect every layer. A renamed terminal window is not a reader, and a
  -- cockpit that moved next to a managed shell must not acquire new panes.
  local function destination(win,host,board,folder_label)
    local anchor,preview,pane,packet
    for _,layer in ipairs(win.layers) do
      for _,b in ipairs(layer.blocks) do
        if b.host_id~=host or (b.host and b.host~='') or b.availability then return end
        if board and b.block_id==board then anchor=board
        elseif b.flavor==viewer or b.flavor==browser then
          if not board then anchor=anchor or b.block_id end
          if b.flavor==viewer and b.label=='Jeeves preview' then preview=b.block_id end
          if b.flavor==browser then
            if b.label==folder_label then pane=b.block_id
            elseif (b.label or ''):find('^Jeeves evidence/') then packet=b.block_id end
          end
        else return end
      end
    end
    return anchor,preview,pane,packet
  end
  local native={html=true,htm=true,png=true,svg=true,pdf=true,jpg=true,jpeg=true,
    webp=true,gif=true,bmp=true,tif=true,tiff=true,avif=true,heic=true}
  local function installed(tool)
    -- Only constant tool names enter the probe. Paths always travel as argv.
    local result=rex.exec({'/bin/sh','-c','command -v '..tool},{timeout=3})
    assert(result and not result.timed_out,'Cannot check for '..tool)
    return result.ok and result.code==0
  end
  local function open_native(path,ext)
    local done=false
    if installed('rex') then
      local r=rex.exec({'rex','open','--autostart=false',path},{timeout=30})
      assert(r and not r.timed_out,'rex open timed out')
      done=r.ok and r.code==0
      if not done then
        -- Match the diagnostic, not a filename or a second line of usage text.
        local message=(r.stderr or ''):match('^%s*([^\r\n]+)') or ''
        local reason=message:lower():match('^[^/]*'):gsub('_',' '):gsub('no connected ','no ')
        if not (reason:find('%f[%a]no clients?%f[%A]') or reason:find('%f[%a]no apps?%f[%A]')
            or reason:find('%f[%a]not connected%f[%A]')) then
          error('rex open failed'..(message~='' and ': '..message or ''),0)
        end
      end
    end
    if not done then
      local system=rex.exec({'uname','-s'},{timeout=3})
      local tool=system and system.stdout:match('^Darwin') and 'open' or 'xdg-open'
      local r=rex.exec({tool,path},{timeout=10})
      assert(r and r.ok and r.code==0,tool..' failed')
    end
    return 'Opened '..path:match('[^/]+$')..((ext=='html' or ext=='htm') and ' in browser' or ' in default app')
  end
  function api.terminal(ctx,path,argv)
    assert(path:sub(1,1)=='/' and not path:find('%c'),'Invalid terminal directory')
    local options={cwd=path,exit={on_completion=true,quick_exit_threshold_ms=0}}
    if argv then
      options.command={'/bin/sh','-c',[[
"$@" && exit 0
printf 'Push failed (exit %s). Opening a shell.\n' "$?" >&2
exec "${SHELL:-/bin/zsh}" -l
]],'jeeves-push'}
      for _,arg in ipairs(argv) do table.insert(options.command,arg) end
    end
    local made=api.call('session.new_split',{session_id=ctx.session_id,anchor_id=ctx.block_id,
      direction='horizontal',side='after',focus=true,layout={block={
        flavor='com.superlogical.terminal.shell',options=options}}})
    local id=made.block_ids[1]
    assert(id and id~='','Missing terminal block')
    api.call('session.focus_block',{session_id=ctx.session_id,block_id=id})
  end
  function api.preview(ctx,host,view,path,browse)
    local function focus(id)
      assert(id and id~='','Missing viewer block')
      api.call('session.focus_block',{session_id=ctx.session_id,block_id=id})
    end
    local ext=(path:match('%.([^./]+)$') or ''):lower()
    if not browse and native[ext] then return open_native(path,ext) end
    if not browse and (ext=='md' or ext=='markdown') then
      local command=installed('glow') and {'glow','-p',path} or {'less','-R',path}
      local made=api.call('session.new_split',{session_id=ctx.session_id,anchor_id=ctx.block_id,
        direction='horizontal',side='after',focus=true,layout={block={
          flavor='com.superlogical.terminal.shell',label='Jeeves Markdown',
          options={command=command,exit={on_completion=true,quick_exit_threshold_ms=0}}}}})
      focus(made.block_ids[1])
      return
    end
    local label = 'Jeeves evidence'
    local directory = path:match('^(.+)/[^/]+$')
    local parent,leaf = directory:match('([^/]+)/([^/]+)$')
    -- Twelve characters of the 64-character revision identify a packet in a pane title.
    if parent=='evidence' then leaf=leaf:sub(1,12) end
    local folder_label = 'Jeeves '..parent..'/'..leaf
    local anchor,preview,pane,packet
    for _,win in ipairs(view.windows) do
      local board,beside,existing,old=destination(win,host,ctx.block_id,folder_label)
      if board then anchor,preview,pane,packet=board,beside,existing,old; break end
      if win.label==label then
        local target,file_id,existing,old=destination(win,host,nil,folder_label)
        if target then anchor,preview,pane,packet=target,file_id,existing,old end
      end
    end
    if browse and pane then focus(pane); return end
    if preview and not browse then
      local item={kind='file',path=path,name=path:match('[^/]+$')}
      local opened=api.call('com.superlogical.viewer.open',{session_id=ctx.session_id,
        block_id=preview,args={items={item},index=0}})
      assert(not opened.declined,'Viewer declined this file')
      focus(preview)
      return
    end
    local layout = browse and folder(directory,folder_label) or file(path)
    if anchor then
      local made = api.call('session.new_split',{session_id=ctx.session_id,anchor_id=anchor,
        direction='horizontal',side='after',focus=true,layout=layout})
      -- One packet browser serves a window. Close the earlier one last: it can be the anchor.
      if browse and packet then api.call('block.close',{session_id=ctx.session_id,block_id=packet}) end
      focus(made.block_ids[1])
      return
    end
    local made=api.window(ctx.session_id,label,layout)
    focus(made.block_ids[1])
  end
  return api
end
