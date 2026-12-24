-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2026 Unravel.tech, Vedang Manerikar
local api = dofile(dir..'/bridge.lua')(rex,home,exe,tool_dirs)
local creator,board = 'org.jeeves.cockpit','org.jeeves.cockpit.board'
local function open(ctx,view,command,decisions,return_to_board)
  local host,source = api.session(ctx)
  if return_to_board then
    local function find(current)
      for id,window in pairs(api.blocks(current,host,creator,board)) do
        local summary=rex.call('block.method',{session_id=current.session_id,block_id=id,method='summary'})
        if summary and summary.view==view then
          return {session_id=current.session_id,block_id=id,window_id=window,host_id=host}
        end
      end
    end
    local target=find(source)
    if target then return api.focus(ctx,target,creator,board) end
    for _,session in ipairs(api.call('session.list',{}).sessions or {}) do
      local sid=session.session_id
      if sid~=ctx.session_id then
        local current=api.attach_view(sid)
        if current and current.session_id==sid then
          target=find(current)
          if target then return api.focus(ctx,target,creator,board) end
        end
      end
    end
  end
  local available = api.call('block_creator.list',{})
  local found = false
  for _,c in ipairs(available.creators) do
    if c.name==creator and c.host_id==host then
      for _,f in ipairs(c.flavors) do if f.flavor==board then found=true end end
    end
  end
  assert(found,'Jeeves board unavailable. Run jeeves doctor and repair with jeeves init.')
  local options = {client_id=ctx.client_id,session_id=ctx.session_id,host_id=host,view=view,command=command,
    project='',decisions=decisions or false,needs_you=false,commits=false,dedicated=true}
  local terminals=api.blocks(source,host,'com.superlogical.terminal','com.superlogical.terminal.shell')
  for _,win in ipairs(source.windows or {}) do
    local id=ctx.block_id or (win.window_id==source.active_window_id and win.focused_block_id)
    if id and terminals[id]==win.window_id then
      options.source_session_id,options.source_window_id,options.source_block_id=ctx.session_id,win.window_id,id
      break
    end
  end
  local label=api.title(command)
  local win = api.window(ctx.session_id,label,{block={flavor=board,label=label,options=options}})
  assert(#win.block_ids==1,'Check the new cockpit window')
  local target=win.block_ids[1]
  local now,latest = api.session(ctx)
  assert(now==host and api.blocks(latest,host,creator,board)[target],'Cockpit moved or unavailable')
  return api.focus_tab(ctx,win.window_id,target)
end
local function action(name,title,view,command,decisions)
  rex.action{name='jeeves_'..name,title='Jeeves: '..title,
    run=function(ctx) return open(ctx,view,command,decisions) end}
end
rex.action{name='jeeves_tasks_board',title='Jeeves: Tasks board',
  run=function(ctx) return open(ctx,'work','tasks',false,true) end}
action('open','Open Reports','reports','projects')
action('decisions','Open Unread & Decisions','reports','unread',true)
action('work','Open Work & Workers','work','tasks')
action('changes','Open Local Changes','local-changes','local-changes')
action('housekeeping','Open Housekeeping','housekeeping','housekeeping')
action('jump','Jump to worker','work','tasks')
action('reader','Browse reports and research','reports','projects')
local core=dofile(dir..'/cockpit_core.lua')
rex.action{name='jeeves_view_file',title='Jeeves: View file from pane',
  run=function(ctx) return api.from_pane(ctx,core) end}
