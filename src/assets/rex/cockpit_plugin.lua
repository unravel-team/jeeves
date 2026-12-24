-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2026 Unravel.tech, Vedang Manerikar
local core = dofile(dir..'/cockpit_core.lua')
-- jeeves init places cockpit_ux.lua above this line as load_ux.
local ux = load_ux()(core)
-- Rex cannot suspend inside pcall. Yield I/O to the callback, so resume
-- catches validation errors without leaving the model permanently busy.
local api = dofile(dir..'/bridge.lua')({
  json=rex.json,
  call=function(...) return coroutine.yield(rex.call,...) end,
  exec=function(...) return coroutine.yield(rex.exec,...) end,
},home,exe,tool_dirs)
local function push(list,x) list[#list+1]=x end
local function load(fx,ctx,view)
  local data,warning = {},nil
  if fx.catalog then
    local catalog=api.run({'projects','--json'})
    data.projects=catalog.projects
    if fx.view=='projects' then
      local news={}
      for line in (catalog.index and catalog.index.text or ''):gmatch('[^\r\n]+') do
        local project,headline=line:match('%]%(([^/]+)/progress%.md%).-|%s*([^|]-)%s*|%s*$')
        if project then news[project]=headline end
      end
      for _,p in ipairs(data.projects) do p.news=news[p.project] end
    end
  end
  if fx.view=='tasks' then
    local overview = api.run({'overview','--json'})
    data.tasks,data.workers,data.health=overview.tasks,overview.workers,overview.health
    data.coordinators=overview.coordinators or {}
    warning=overview.warnings[1]
  end
  if fx.view=='local-changes' then
    data[fx.view]=api.run({'local-changes','--json'}).repositories
    for _,repo in ipairs(data[fx.view]) do
      if repo.error~='' then warning='Repository check failed. Press a to inspect.'; break end
    end
  elseif fx.view=='housekeeping' then
    local inventory=api.run({'housekeeping','--json'})
    warning=inventory.errors[1]
    data.housekeeping=inventory.items
    local window=view.windows and api.blocks(view,ctx.host_id,'org.jeeves.cockpit','org.jeeves.cockpit.board')[ctx.block_id]
    for _,x in ipairs(data.housekeeping) do
      if x.kind=='tab' and (not window or x.id==window) then x.protected='current or unknown board window'
      elseif x.kind=='session' and x.id==ctx.session_id then x.protected='current session' end
      if x.protected then x.safe_actions={} end
    end
  elseif fx.view=='research' then
    local argv = {'artifacts',fx.project}
    if fx.worker then push(argv,'--worker'); push(argv,fx.worker) end
    push(argv,'--json')
    data.research={}
    local files=api.run(argv).items
    for _,name in ipairs({'progress.md','decisions.md'}) do
      for _,x in ipairs(files) do
        if x.source=='report' and x.path:match('[^/]+$')==name then push(data.research,x) end
      end
    end
    for _,x in ipairs(files) do if x.source~='report' then push(data.research,x) end end
  elseif fx.view=='reports' then
    data.reports={}
    local documents
    for _,p in ipairs(data.projects) do
      if p.project==fx.project then documents=p.documents; break end
    end
    assert(documents,'Project not found. Press q for projects.')
    for _,kind in ipairs(documents) do
      local file=api.run({'report',fx.project,kind,'--json'})
      for _,entry in ipairs(file.unread) do push(data.reports,entry) end
      for _,entry in ipairs(file.log) do push(data.reports,entry) end
    end
  elseif fx.view=='decisions' then
    local argv={'unread'}
    if fx.project then push(argv,fx.project) end
    if fx.decisions then push(argv,'--decisions') end
    if fx.needs_you then push(argv,'--needs-you') end
    if fx.task then push(argv,'--task'); push(argv,fx.task) end
    if fx.entry then push(argv,'--entry'); push(argv,fx.entry) end
    push(argv,'--json')
    data.decisions=api.run(argv).entries
  end
  return {data=data,at=os.date('%H:%M'),warning=warning}
end
-- Stored creation options are not proof of current placement. Recheck both
-- ends before a focus or an export, including after a slow CLI observation.
local function placement(ctx,host)
  local now,view = api.session(ctx)
  assert(now==host and api.blocks(view,host,'org.jeeves.cockpit','org.jeeves.cockpit.board')[ctx.block_id],
    'Cockpit moved or unavailable')
  return view
end
local function jump(ctx,host,w)
  local fresh=api.run({'overview','--json'})
  local rows=w.task_id and fresh.workers or fresh.coordinators
  for _,x in ipairs(rows or {}) do
    if x.name==w.name and x.task_id==w.task_id and x.role==w.role and x.backend=='rex' and x.live=='running' and
       x.host_id==host and x.session_id==w.session_id and x.window_id==w.window_id and x.block_id==w.block_id then
      placement(ctx,host)
      local _,notice=api.focus(ctx,x,'com.superlogical.terminal','com.superlogical.terminal.shell')
      return {notice=notice}
    end
  end
  error('Agent moved or stopped. Press g to refresh.',0)
end
-- Only a palette-created window can track the board title. Never adopt
-- another window, or overwrite a manual rename, even after moving the board.
local function relabel(ctx,view,fx)
  if not view.windows then return end
  local cache=ctx.cache
  local label=fx.label or api.title(fx.view,fx.project)
  local window=api.blocks(view,ctx.host_id,'org.jeeves.cockpit','org.jeeves.cockpit.board')[ctx.block_id]
  if not window then return end
  if cache.label~=label then
    api.call('session.set_block_label',{session_id=ctx.session_id,block_id=ctx.block_id,label=label})
    cache.label=label
  end
  if not cache.window_label then return end
  for _,win in ipairs(view.windows) do
    if win.window_id==window then
      if (cache.window and cache.window~=window) or win.label~=cache.window_label then
        cache.window_label=nil
        return
      end
      cache.window=window
      if #win.layers==1 and #win.layers[1].blocks==1 and win.label~=label then
        api.call('session.set_window_label',{session_id=ctx.session_id,window_id=window,label=label})
        cache.window_label=label
      end
    end
  end
end
local function execute(ctx,host,fx)
  if fx.type=='load' then
    local now,view=api.session(ctx)
    assert(now==host,'Wrong host')
    relabel(ctx,view,fx)
    return load(fx,ctx,view)
  end
  local view=placement(ctx,host)
  if fx.type=='close' then
    -- Closing our own block can end this callback. Restore the caller first.
    local src=ctx.cache.source
    if src.source_session_id==ctx.session_id and src.source_window_id and src.source_block_id and
       api.blocks(view,host,'com.superlogical.terminal','com.superlogical.terminal.shell')[src.source_block_id]==src.source_window_id then
      api.focus_tab(ctx,src.source_window_id,src.source_block_id)
    end
    api.call('block.close',{session_id=ctx.session_id,block_id=ctx.block_id})
    return {}
  end
  if fx.type=='task' then
    local view=api.run({'tasks','detail',fx.id,'--json'})
    assert(view.task.id==fx.id and view.revision,'Task changed. Refresh with g.')
    return view
  end
  if fx.type=='resolve' then
    local r=api.run({'tasks','close',fx.target,'--if-revision',fx.revision,'--json'})
    assert(r.id==fx.target and (r.result=='closed' or (r.result=='skipped' and r.reason)),'Unexpected close receipt')
    return r
  end
  if fx.type=='stop' then
    -- Never stop by name alone. The flags hold the worker that the operator confirmed.
    local e=fx.expect or {}
    assert(e.task and e.generation and e.agent_session and e.block,'Worker identity incomplete. Press g to refresh.')
    local r=api.run({'worker','stop',fx.name,'--expect-task',e.task,'--expect-generation',e.generation,
      '--expect-agent-session',e.agent_session,'--expect-block',e.block,'--json'})
    assert(r.name==fx.name and (r.phase=='stopped' or r.phase=='cleared'),'Unexpected stop receipt')
    return {}
  end
  if fx.type=='diff' then
    local diff=api.run({'local-changes','diff',fx.path,'--json'})
    assert(diff.path==fx.path,'Repository changed. Refresh with R.')
    return {summary=diff.summary}
  end
  if fx.type=='terminal' then
    local path=fx.target
    if fx.project then
      assert(fx.project:match('^[%w_.-]+$') and fx.project~='..' and fx.project~='.', 'Invalid project')
      path=home..'/projects/'..fx.project
    end
    api.terminal(ctx,path,fx.pushes,fx.op)
    return {}
  end
  if fx.type=='archive' then
    local result=api.run(fx.argv)
    assert(type(result.archived)=='number' and not result.dry_run,'Unexpected read result')
    return {archived=result.archived,closed=fx.closed}
  end
  if fx.type=='act' then
    local window=api.blocks(view,host,'org.jeeves.cockpit','org.jeeves.cockpit.board')[ctx.block_id]
    assert(fx.target~=window and fx.target~=ctx.session_id,'Cannot close this board')
    local r=api.run(fx.argv)
    assert(r.action==fx.action and r.target==fx.target,'Unexpected action receipt')
    if fx.action=='forget-workspace' then
      assert(r.forgot==true and r.destination=='','Unexpected forget receipt')
    elseif fx.action=='trash-workspace' then
      assert(type(r.destination)=='string' and r.destination:sub(1,1)=='/' and
        r.forgot==fx.forget,'Unexpected Trash receipt')
    end
    return {}
  end
  if fx.type=='jump' then return jump(ctx,host,fx.worker) end
  if fx.type=='link' then
    if fx.url:match('^https?://') then
      local r=rex.exec({'rex','open','--autostart=false',fx.url},{timeout=30})
      assert(r and r.ok and r.code==0,'rex open failed. Check the connected client.')
      return {}
    end
    assert(fx.url:match('^file:///'),'Invalid file link')
    local path,kind=api.inspect(fx.url,core)
    placement(ctx,host)
    if kind=='external' then
      if not fx.external then return {url=fx.url,question=core.question(path:match('[^/]+$'))} end
      return {notice=api.external(path)}
    end
    api.view(ctx,path,kind)
    return {}
  end
  if fx.type=='export' then
    local path = api.export(fx.item)
    local view=placement(ctx,host)
    if fx.browser then api.browse(ctx,host,view,path)
    elseif fx.external then return {notice=api.external(path)}
    else api.view(ctx,path,fx.viewer) end
    return {}
  end
  assert(fx.type=='write' and fx.host==host)
  local result = api.run(fx.argv,fx.stdin)
  if fx.argv[1]=='tasks' then
    assert(result.result=='saved' and (result.notification=='queued' or result.notification=='failed'))
  elseif fx.stdin then assert(result.result=='saved' and result.notification=='pending')
  else assert(result.result=='moved') end
  return result
end

-- preview.2: self.cache is per-block and transient. Never serialize the model.
local function apply(self,fx,client_id,painted)
  local m = self.cache.model
  while fx do
    -- Return to Rex between jobs. A coroutine yield alone only transfers
    -- control to the I/O loop below and does not commit a frame.
    if m.progress and not painted then
      self:redraw()
      self:after(0.01,function(block)
        if block.cache.model~=m or m.seq~=fx.seq then return end
        apply(block,fx,client_id,true)
        block:redraw()
      end)
      return
    end
    painted=false
    local ok,result
    if fx.type=='input' then
      local draft,why = self:input{title='Shared reply: no secrets. Enter to send, Esc to cancel',text=fx.draft}
      ok,result = not why,{draft=draft,reason=why}
    elseif fx.type=='copy' then
      -- Rex writes the text to the clipboard of the client, as a terminal
      -- program does with OSC 52. The text never passes through a shell.
      ok,result = pcall(self.copy,self,fx.text)
      result = {reason=not ok and 'Rex refused the text.' or nil}
    else
      local co = coroutine.create(execute)
      local ctx = {session_id=m.opts.session,host_id=m.opts.host,block_id=self.id,cache=self.cache,client_id=client_id or self.cache.client_id}
      local a,b
      ok,result,a,b = coroutine.resume(co,ctx,m.opts.host,fx)
      while ok and coroutine.status(co)=='suspended' do
        ok,result,a,b = coroutine.resume(co,result(a,b))
      end
      if not ok then
        local reason = tostring(result):gsub('^.-%.lua:%d+: ',''):match('^[^\r\n]*')
        reason=reason:gsub('%c',' '):gsub('/[^ ]+','[path]')
        result={conflict=result=='stale',reason=reason~='' and reason or 'Jeeves request failed'}
      end
    end
    result.ok,result.type,result.seq = ok,'result',fx.seq
    fx = core.reduce(m,result)
  end
end
local function poll(self)
  local m = self.cache.model
  apply(self,core.reduce(m,{type='poll'}))
  self:after(m.stale and 60 or 10,poll)
end
-- A palette command replays ordinary keys. Only the last key of
-- a command can start an effect, so the core guards every action as usual.
local function act(self,replay,row,client_id)
  local m=self.cache.model
  for _,k in ipairs(replay or {}) do
    apply(self,core.reduce(m,type(k)=='table' and k or {key=k}),client_id)
  end
  if row then apply(self,core.select(m,row),client_id) end
end
local function method(name,args)
  return {description='Jeeves '..name,args=args,run=function(self,values)
    local response,fx = core.rpc(self.cache.model,name,values)
    if not response then error(fx) end
    if name=='show' then self.cache.client_id=values.client_id end
    apply(self,fx)
    if fx or name=='pushed' then self:redraw() end
    return response
  end}
end
local styles = {}
for name,spec in pairs(ux.styles()) do styles[name]=rex.tui.style(spec) end
local keys = {left='Left',right='Right',space=' ',['shift+/']='?',
  ['shift+8']='*',['shift+1']='!',['shift+,']='<',['shift+.']='>',esc='Escape',up='Up',down='Down',enter='Enter',tab='Tab',['shift+tab']='Shift+Tab',
  pageup='PageUp',pagedown='PageDown',backspace='Backspace'}
local options = {source_session_id='string?',source_window_id='string?',source_block_id='string?',client_id='string?',session_id='string',host_id='string',view='string?',command='string?',project='string?',
  decisions='boolean?',needs_you='boolean?',commits='boolean?',dedicated='boolean?',
  task='string?',entry='string?',target='string?',key='string?'}
rex.block_type{
  name='org.jeeves.cockpit.board',title='Jeeves Cockpit',
  options=options,
  create=function(self)
    local m,fx = core.init{host=self.options.host_id,session=self.options.session_id,
      width=rex.text.width,launch=self.options}
    self.cache.model=m
    self.cache.source=self.options
    self.cache.client_id=self.options.client_id
    self.cache.label=fx.label or api.title(fx.view,fx.project)
    if self.options.dedicated then self.cache.window_label=self.cache.label end
    apply(self,fx)
    self:redraw()
    -- A headless session has no client to supply the initial grid size.
    self:after(0.05,function(block)
      if not block.cache.drawn then
        rex.call('block.method',{session_id=m.opts.session,block_id=block.id,method='resize',args={columns=100,rows=24}})
      end
    end)
    self:after(10,poll)
    -- Motion runs only while something moves: a load, a flash or a live worker.
    if self.every then
      self:every(0.12,function(block)
        if block.cache.model==m and block.cache.drawn and ux.tick(m) then block:redraw() end
      end)
    end
  end,
  draw=function(self,frame)
    local m = self.cache.model
    if not m then return end
    self.cache.drawn=frame.width>0 and frame.height>0
    for n,row in ipairs(ux.rows(m,frame.width,frame.height)) do
      local col = 1
      for _,span in ipairs(row) do
        local style = styles[span.style]
        col = frame:print(col,n,style and style(span.text) or span.text)
      end
    end
  end,
  key=function(self,e)
    local shifted=e.key:match('^shift%+([a-z])$')
    local text=e.text and e.text~='' and e.text or nil
    local k=keys[e.key] or text or (shifted and shifted:upper()) or e.key
    local m=self.cache.model
    local handled,replay,row=ux.key(m,k,text)
    if handled then act(self,replay,row,e.client_id)
    else apply(self,core.reduce(m,{key=k,text=text}),e.client_id) end
    self:redraw()
  end,
  -- No mouse handler: a handler makes Rex track the mouse for the whole
  -- block, and a drag then never selects text.
  methods={summary=method('summary',{}),refresh=method('refresh',{}),
    pushed=method('pushed',{op='integer',done='integer',current='integer',code='integer',stage='integer',moved='integer'}),
    show=method('show',{client_id='string?',view='string',command='string?',session_id='string?',host_id='string?',
      project='string?',decisions='boolean?',needs_you='boolean?',commits='boolean?',
      task='string?',entry='string?',target='string?',key='string?'})},
}
