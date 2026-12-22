-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2026 Unravel.tech, Vedang Manerikar
local core = dofile(dir..'/cockpit_core.lua')
-- Rex cannot suspend inside pcall. Yield I/O to the callback, so resume
-- catches validation errors without leaving the model permanently busy.
local api = dofile(dir..'/bridge.lua')({
  json=rex.json,
  call=function(...) return coroutine.yield(rex.call,...) end,
  exec=function(...) return coroutine.yield(rex.exec,...) end,
},home,exe)
local function push(list,x) list[#list+1]=x end
local function load(fx)
  local catalog = api.run({'projects','--json'})
  local overview = api.run({'overview','--json'})
  local data = {projects=catalog.projects,index=catalog.index,reports={},decisions={},
    tasks=overview.tasks,workers=overview.workers,research={}}
  local entries
  if fx.section=='log' then
    local kind = fx.view=='decisions' and 'decisions' or 'progress'
    entries = api.run({'report',fx.project,kind,'--json'}).log
  else entries = api.run({'unread','--decisions','--json'}).entries end
  for _,x in ipairs(entries) do
    if x.kind=='progress' then push(data.reports,x) end
    if x.kind=='decisions' or x.needs_you then push(data.decisions,x) end
  end
  for _,x in ipairs(data.tasks) do
    for _,g in ipairs(x.groups) do if g=='needs-you' and fx.section=='unread' then push(data.decisions,x) end end
  end
  if fx.view=='research' then
    for _,p in ipairs(data.projects) do
      if not fx.project or fx.project==p.project then
        local argv = {'artifacts',p.project}
        if fx.worker then push(argv,'--worker'); push(argv,fx.worker) end
        push(argv,'--json')
        for _,item in ipairs(api.run(argv).items) do push(data.research,item) end
      end
    end
  end
  assert(type(overview.observed_at)=='string' and type(data.workers)=='table')
  return {data=data,at=overview.observed_at,warning=overview.warnings[1]}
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
  local fresh = api.run({'overview','--json'})
  for _,x in ipairs(fresh.workers) do
    if x.name==w.name and x.task_id==w.task_id and x.backend=='rex' and x.live=='running' and
       x.host_id==host and x.session_id==ctx.session_id and x.window_id==w.window_id and x.block_id==w.block_id then
      local view = placement(ctx,host)
      assert(w.window_id and w.window_id~='' and api.blocks(view,host,'com.superlogical.terminal','com.superlogical.terminal.shell')[w.block_id]==w.window_id)
      api.call('session.focus_block',{session_id=ctx.session_id,block_id=w.block_id})
      return {}
    end
  end
  error('Worker moved')
end
local function execute(ctx,host,fx)
  if fx.type=='load' then
    assert(api.session(ctx)==host,'Wrong host')
    return load(fx)
  end
  placement(ctx,host)
  if fx.type=='jump' then return jump(ctx,host,fx.worker) end
  if fx.type=='export' then
    local path = api.export(fx.item)
    -- A board can move into a managed window. Never split that window.
    local layout = fx.browser and api.browser(path:match('^(.+)/[^/]+$')) or api.viewer(path)
    placement(ctx,host)
    api.window(ctx.session_id,'Jeeves evidence',layout)
    return {}
  end
  assert(fx.type=='write' and fx.host==host)
  local result = api.run(fx.argv,fx.stdin)
  if fx.stdin then assert(result.result=='saved' and result.notification=='pending')
  else assert(result.result=='moved') end
  return result
end

-- preview.2: self.cache is per-block and transient. Never serialize the model.
local function apply(self,fx)
  local m = self.cache.model
  while fx do
    local ok,result
    if fx.type=='input' then
      local draft = self:input{title='Reply to Jeeves (Enter to review, Esc to cancel)',text=fx.draft}
      ok,result = true,{draft=draft}
    else
      local co = coroutine.create(execute)
      local ctx = {session_id=m.opts.session,host_id=m.opts.host,block_id=self.id}
      local a,b
      ok,result,a,b = coroutine.resume(co,ctx,m.opts.host,fx)
      while ok and coroutine.status(co)=='suspended' do
        ok,result,a,b = coroutine.resume(co,result(a,b))
      end
      if not ok then result={conflict=result=='stale'} end
    end
    result.ok,result.type,result.seq = ok,'result',fx.seq
    fx = core.reduce(m,result)
  end
end
local function poll(self)
  local m = self.cache.model
  if m.view=='tasks' and not m.pending and m.mode=='list' then apply(self,core.reduce(m,{key='R'})) end
  self:after(m.stale and 60 or 10,poll)
end
local function method(name,args)
  return {description='Jeeves '..name,args=args,run=function(self,values)
    local response,fx = core.rpc(self.cache.model,name,values)
    if not response then error(fx) end
    apply(self,fx)
    return response
  end}
end
local styles = {
  heading=rex.tui.style{bold=true},quote=rex.tui.style{fg='#88bbff'},
  divider=rex.tui.style{fg='#74bdb2'},selected=rex.tui.style{fg='#172532',bg='#99dcec',bold=true},
  footer=rex.tui.style{fg='#a2c4e8'},notice=rex.tui.style{fg='#ffc673',bold=true},
}
local keys = {esc='Escape',up='Up',down='Down',enter='Enter',tab='Tab',
  page_up='PageUp',page_down='PageDown',backspace='Backspace'}
rex.block_type{
  name='org.jeeves.cockpit.board',title='Jeeves Cockpit',
  options={session_id='string',host_id='string'},
  create=function(self)
    local m,fx = core.init{host=self.options.host_id,session=self.options.session_id,
      width=rex.text.width}
    self.cache.model=m
    apply(self,fx)
    self:after(10,poll)
  end,
  draw=function(self,frame)
    local m = self.cache.model
    if not m then return end
    for n,row in ipairs(core.rows(m,frame.width,frame.height)) do
      local col = 1
      for _,span in ipairs(row) do
        local style = styles[span.style]
        col = frame:print(col,n,style and style(span.text) or span.text)
      end
    end
  end,
  key=function(self,e)
    local k = keys[e.key] or (e.text and e.text~='' and e.text or e.key)
    apply(self,core.reduce(self.cache.model,{key=k,text=e.text}))
  end,
  methods={summary=method('summary',{}),refresh=method('refresh',{}),
    show=method('show',{view='string',project='string?',id='string?'})},
}
