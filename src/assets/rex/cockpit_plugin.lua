-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2026 Unravel.tech, Vedang Manerikar
-- Not loaded by actions.lua. The isolated preview probe must supply the actual
-- rex.block_type registration, key translation, frame origin and invalidation.
local core = dofile(dir..'/cockpit_core.lua')
local api = dofile(dir..'/bridge.lua')(rex,home,exe)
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
  return {data=data,at=overview.observed_at,warning=overview.warnings[1]}
end
local function jump(ctx,host,w)
  local fresh = api.run({'overview','--json'})
  for _,x in ipairs(fresh.workers) do
    if x.name==w.name and x.task_id==w.task_id and x.backend=='rex' and x.live=='running' and
       x.host_id==host and x.session_id==ctx.session_id and x.window_id==w.window_id and x.block_id==w.block_id then
      local now,view = api.session(ctx)
      assert(now==host and api.blocks(view,host,'com.superlogical.terminal','com.superlogical.terminal.shell')[w.block_id]==w.window_id)
      api.call('session.focus_block',{session_id=ctx.session_id,block_id=w.block_id})
      return {}
    end
  end
  error('Worker moved')
end
local function execute(ctx,host,fx)
  assert(api.session(ctx)==host,'Wrong host')
  if fx.type=='load' then return load(fx) end
  if fx.type=='jump' then return jump(ctx,host,fx.worker) end
  if fx.type=='export' then
    local path = api.export(fx.item)
    -- A board can move into a managed window. Never split that window.
    local layout = fx.browser and api.browser(path:match('^(.+)/[^/]+$')) or api.viewer(path)
    assert(api.session(ctx)==host)
    api.window(ctx.session_id,'Jeeves evidence',layout)
    return {}
  end
  -- Even mark-read waits for private key delivery and stdin verification.
  error('Writes disabled pending the isolated preview test')
end

-- One closure per block, not self.state. SDK hooks are deliberately not
-- registered here. Verify rex.tui.style and frame:print signatures before use.
return function(ctx)
  local host = api.session(ctx)
  local model,initial = core.init{host=host,session=ctx.session_id,home=home,exe=exe}
  local function apply(fx)
    while fx do
      local ok,result = pcall(execute,ctx,host,fx)
      if not ok then result={} end
      result.ok,result.type,result.seq = ok,'result',fx.seq
      fx = core.reduce(model,result)
    end
  end
  apply(initial)
  return {
    key=function(key,text) apply(core.reduce(model,{key=key,text=text})) end,
    reconnect=function() apply(core.reduce(model,{type='reconnect'})) end,
    draw=function(frame,width,height,styles)
      for n,row in ipairs(core.rows(model,width,height)) do frame:print(0,n-1,row.text,styles[row.style]) end
    end,
    method=function(method,args)
      local response,effect = core.rpc(model,method,args)
      if not response then return nil,effect end
      apply(effect)
      return response
    end,
  }
end
