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
  local data,warning = {},nil
  if fx.catalog then data.projects=api.run({'projects','--json'}).projects end
  local decisions = fx.auto or fx.view=='decisions'
  if fx.view=='tasks' or (decisions and fx.section=='unread') then
    local overview = api.run({'overview','--json'})
    data.tasks,data.workers=overview.tasks,overview.workers
    warning=overview.warnings[1]
  end
  if fx.view=='research' then
    data.research={}
    if fx.project then
      local argv = {'artifacts',fx.project}
      if fx.worker then push(argv,'--worker'); push(argv,fx.worker) end
      push(argv,'--json')
      data.research=api.run(argv).items
    end
  elseif decisions or fx.view=='reports' then
    local entries
    if fx.section=='log' then
      entries=api.run({'report',fx.project,decisions and 'decisions' or 'progress','--json'}).log
    else
      local argv={'unread'}
      if fx.project then push(argv,fx.project) end
      if decisions then push(argv,'--decisions') end
      push(argv,'--json')
      entries=api.run(argv).entries
    end
    data.reports,data.decisions={},{}
    for _,x in ipairs(entries) do
      if x.kind=='progress' then push(data.reports,x) end
      if x.kind=='decisions' or x.needs_you then push(data.decisions,x) end
    end
    for _,x in ipairs(data.tasks or {}) do
      for _,g in ipairs(x.groups) do if g=='needs-you' then push(data.decisions,x) end end
    end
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
      local draft = self:input{title='Shared reply: no secrets. Enter to review, Esc to cancel',text=fx.draft}
      ok,result = true,{draft=draft}
    else
      local co = coroutine.create(execute)
      local ctx = {session_id=m.opts.session,host_id=m.opts.host,block_id=self.id}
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
