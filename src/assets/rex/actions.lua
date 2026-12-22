-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2026 Unravel.tech, Vedang Manerikar
-- Setup supplies lexical dir, home and exe. No palette argument selects a host or path.
local api = dofile(dir..'/bridge.lua')(rex,home,exe)
local size = dofile(dir..'/cockpit_core.lua').size
local creator,board = 'org.jeeves.cockpit','org.jeeves.cockpit.board'
local function pick(title,items)
  if #items == 0 then error('No matching Jeeves items') end
  local id = rex.ui.pick{title=title,items=items}
  if not id then return end
  for n,item in ipairs(items) do if item.id==id then return id,n end end
end
local function reader(ctx)
  local host = api.session(ctx)
  local catalog = api.run({'projects','--json'})
  local choices = {}
  if catalog.index then choices[1]={id=':index',title='Project index'} end
  for _,p in ipairs(catalog.projects) do
    choices[#choices+1]={id=p.project,title=p.title..' ('..p.unread..' progress, '..p.decisions..' decisions)'}
  end
  local project = pick('Jeeves reports and research',choices)
  if not project then return end
  local root,path = home..'/projects',home..'/projects/INDEX.md'
  if project ~= ':index' then
    assert(project:match('^[a-z0-9][a-z0-9.-]*$'))
    local asks = false
    for _,p in ipairs(catalog.projects) do
      if p.project==project then asks=p.decisions>0 or p.needs_you>0 end
    end
    local options = {{id='progress',title='Progress'},{id='decisions',title='Decisions'}}
    if asks then options[1],options[2] = options[2],options[1] end
    local items = api.run({'artifacts',project,'--json'}).items
    for n,item in ipairs(items) do
      local name = item.path:match('[^/]+$')
      if not name or #name>100 or name:find('%c') then name='Item '..n end
      options[n+2]={id=item.id,title=item.source..': '..name..' ('..size(item.bytes)..')'}
    end
    local id,n = pick('Open '..project,options)
    if not id then return end
    if n <= 2 then
      api.run({'report',project,id,'--json'})
      root = root..'/'..project
      path = root..'/'..id..'.md'
    else
      path = api.export(items[n-2]); root = path:match('^(.+)/[^/]+$')
    end
  end
  local now,view = api.session(ctx)
  assert(now==host,'Manager host changed')
  return api.preview(ctx,host,view,path,root)
end
local function open(ctx,view,id)
  local host,snapshot = api.session(ctx)
  local boards = api.blocks(snapshot,host,creator,board)
  local choices = {}
  for index,win in ipairs(snapshot.windows) do
    for _,layer in ipairs(win.layers) do
      for _,b in ipairs(layer.blocks) do
        if b.flavor==board and not boards[b.block_id] then
          error('Cockpit unavailable. Use Jeeves: Browse reports and research on the manager host.',0)
        elseif boards[b.block_id] then
          local name = (win.label or ''):gsub('%c',' ')
          if name=='' or name:find('window:') or name:find('block:') then name='Cockpit' end
          choices[#choices+1]={id=b.block_id,title=index..'. '..name..' / pane '..(#choices+1)}
        end
      end
    end
  end
  local target
  if #choices == 0 then
    local found = false
    local available = api.call('block_creator.list',{})
    for _,c in ipairs(available.creators) do
      if c.name==creator and c.host_id==host then
        for _,f in ipairs(c.flavors) do if f.flavor==board then found=true end end
      end
    end
    if not found then
      if pick('Cockpit unavailable. Use the built-in reader?',{{id='reader',title='Open reader'}}) then return reader(ctx) end
      return
    end
    local win = api.window(ctx.session_id,'Jeeves Cockpit',{block={flavor=board,options={session_id=ctx.session_id,host_id=host}}})
    assert(#win.block_ids==1,'Check the new cockpit window')
    target = win.block_ids[1]
  elseif #choices==1 then target=choices[1].id
  else target=pick('Choose a cockpit',choices) end
  if not target then return end
  local now,latest = api.session(ctx)
  assert(now==host and api.blocks(latest,host,creator,board)[target],'Cockpit moved or unavailable')
  if view then
    api.call('block.method',{session_id=ctx.session_id,block_id=target,method='show',args={view=view,id=id}})
  end
  return api.call('session.focus_block',{session_id=ctx.session_id,block_id=target})
end
rex.action{name='jeeves_reader',title='Jeeves: Browse reports and research',run=reader}
rex.action{name='jeeves_open',title='Jeeves: Open cockpit',run=function(ctx) return open(ctx) end}
rex.action{name='jeeves_decisions',title='Jeeves: Decisions',run=function(ctx) return open(ctx,'decisions') end}
rex.action{name='jeeves_choose',title='Jeeves: Choose view',run=function(ctx)
  local view = pick('Jeeves view',{{id='reports',title='Reports'},{id='decisions',title='Decisions'},
    {id='tasks',title='Tasks'},{id='research',title='Research'},{id='reader',title='Standalone reader'}})
  if view=='reader' then return reader(ctx) end
  if view then return open(ctx,view) end
end}
rex.action{name='jeeves_filter',title='Jeeves: Find public task or project ID',run=function(ctx)
  api.session(ctx)
  local term = rex.ui.input{title='Public task/project ID only (shared prompt)'}
  if not term then return end
  if #term>128 or not term:match('^[%w._%-]+$') then
    error('Enter a public ID: 1–128 letters, digits, dots, underscores or hyphens.',0)
  end
  local options = {}
  for _,task in ipairs(api.run({'overview','--json'}).tasks) do
    if task.id:find(term,1,true) or (task.project or ''):find(term,1,true) then
      options[#options+1]={id=task.id,title=task.id..': '..task.title:gsub('%c',' ')..' ['..task.groups[1]..']'}
    end
  end
  local id = pick('Matching task IDs',options)
  if id then return open(ctx,'tasks',id) end
end}
