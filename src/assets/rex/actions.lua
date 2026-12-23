-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2026 Unravel.tech, Vedang Manerikar
local api = dofile(dir..'/bridge.lua')(rex,home,exe,tool_dirs)
local creator,board = 'org.jeeves.cockpit','org.jeeves.cockpit.board'
local function open(ctx,view,command,decisions,return_to_board)
  local host,snapshot = api.session(ctx)
  local options = {client_id=ctx.client_id,session_id=ctx.session_id,host_id=host,view=view,command=command,
    project='',decisions=decisions or false,needs_you=false,commits=false}
  local target
  if return_to_board then
    for _,session in ipairs(api.call('session.list',{}).sessions or {}) do
      local sid=session.session_id
      local current=api.attach_view(sid)
      if current and current.session_id==sid then
        for id,window in pairs(api.blocks(current,host,creator,board)) do
          local summary=rex.call('block.method',{session_id=sid,block_id=id,method='summary'})
          if summary and summary.view==view then
            return api.focus(ctx,snapshot,{session_id=sid,window_id=window,block_id=id,host_id=host},creator,board)
          end
        end
      end
    end
  end
  for id,window in pairs(api.blocks(snapshot,host,creator,board)) do
    if not return_to_board and window==snapshot.active_window_id then
      assert(not target,'Multiple Jeeves boards in this tab. Select a different tab.')
      target=id
    end
  end
  if not target then
    local available = api.call('block_creator.list',{})
    local found = false
    for _,c in ipairs(available.creators) do
      if c.name==creator and c.host_id==host then
        for _,f in ipairs(c.flavors) do if f.flavor==board then found=true end end
      end
    end
    assert(found,'Jeeves board unavailable. Run jeeves doctor and repair with jeeves init.')
    options.dedicated=true
    local label=api.title(command)
    local win = api.window(ctx.session_id,label,{block={flavor=board,label=label,options=options}})
    assert(#win.block_ids==1,'Check the new cockpit window')
    target=win.block_ids[1]
  else
    api.call('block.method',{session_id=ctx.session_id,block_id=target,method='show',args=options})
    for _,win in ipairs(snapshot.windows) do
      if win.window_id==snapshot.active_window_id and
          ((win.label or '')=='' or win.label=='Window '..win.window_id) then
        api.call('session.set_window_label',{session_id=ctx.session_id,window_id=win.window_id,label=api.title(command)})
      end
    end
  end
  local now,latest = api.session(ctx)
  assert(now==host and api.blocks(latest,host,creator,board)[target],'Cockpit moved or unavailable')
  return api.call('session.focus_block',{session_id=ctx.session_id,block_id=target})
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
