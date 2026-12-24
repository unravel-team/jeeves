-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2026 Unravel.tech, Vedang Manerikar
-- The lab takes the same core as cockpit_plugin.lua, but no command bridge.
return function(rex,core)
  local style=rex.tui.style
  local ink={
    heading=style{fg='#91e3ec',bold=true}, selected=style{fg='#102637',bg='#91e3ec',bold=true},
    divider=style{fg='#619eac'}, muted=style{fg='#97afc6'}, bold=style{bold=true},
    attention=style{fg='#ffc779'}, blocked=style{fg='#ff928b'},
    hot=style{fg='#301b28',bg='#ffad91',bold=true}, calm=style{fg='#12322f',bg='#7ee3bb',bold=true},
    code=style{fg='#bfafff'}, link=style{fg='#91e3ec',underline=true},
  }
  local names={'Projects','Tasks','Work','Local Changes','Housekeeping'}
  local views={'reports','work','work','local-changes','housekeeping'}
  local function snapshot()
    local data={projects={},tasks={},workers={},['local-changes']={},housekeeping={}}
    local titles={'Choose a cache policy','Check the export','Test offline mode','Index new files','Trim the bundle','Draft release notes'}
    local states={'needs_you','needs_review','failed','working','working','suspect'}
    for i,name in ipairs({'Estuary','Grove','Orbit','Quartz','Linen','Sage'}) do
      local id,path='lab-'..i,'/demo/'..name
      data.projects[i]={project=name,unread=8-i,needs_you=i==1 and 2 or 0,decisions=i<4 and 1 or 0}
      data.tasks[i]={project=name,id=id,title=titles[i],groups={i==1 and 'needs-you' or i==2 and 'needs-review' or 'active'},status='in_progress'}
      data.workers[i]={name='runner-'..i,task_id=id,agent='pi',role='worker',live='running',attention_state=states[i],progress_age=i*95}
      local commits={}
      for j=1,7-i do commits[j]={id=('c%07d'):format(i*10+j),subject=titles[i+j-1]} end
      data['local-changes'][i]={repo=path,path=path,vcs='jj',remote=true,error='',ahead_count=#commits,commits=commits,diff='src/index.zig | 4 ++--',
        push={remote='origin',url='/remotes/demo.git',bookmark='main',ref='refs/heads/main',commit=('c'):rep(40),local_commit=('b'):rep(40),
          remote_commit=('a'):rep(40),head='@-',move=true,count=#commits,reason=#commits>0 and '' or 'Nothing to push.'}}
      local clean=i%2==1
      data.housekeeping[i]={id=path,path=path,summary=name,repository=name,kind='workspace',status=clean and 'landed' or 'dirty',
        reason=clean and 'Changes merged' or 'Uncommitted edits',safe_actions=clean and {'trash-workspace'} or {}}
    end
    return data
  end
  local function open(self,n)
    local c=self.cache
    local m,load=core.init{launch={view=views[n]},width=rex.text.width,host='lab',session='lab'}
    local data=snapshot()
    if n==2 then data.workers={} end
    core.reduce(m,{type='result',seq=load.seq,ok=true,data=data,at='12:00'})
    if n==3 then core.reduce(m,{key='i'}) end
    if n==5 then core.reduce(m,{key='a'}) end
    c.model,c.index,c.help=m,n,false
  end

  -- Each bar represents one item in board order. The tick is a replay clock,
  -- not a measure of real worker progress.
  local metrics={
    {'Unread reports',function(x) return x.unread end},
    {'Queue rank',function(x) return x.priority end},
    {'Min since progress',function(x) return math.floor(x.worker.progress_age/60) end},
    {'Local commits',function(x) return x.ahead_count end},
    {'Safe actions',function(x) return #x.safe_actions end},
  }
  local samples={2,3,4,2,6,5,7,4,3,1,3,5,4,6,8,5,3,2,1,2,3,1,4,3}
  local levels={'▁','▂','▃','▄','▅','▆','▇','█'}
  local function pulse(t)
    local s=''
    for i=t,t+15 do s=s..levels[samples[i%#samples+1]] end
    return s,samples[(t+15)%#samples+1]
  end
  local function draw(self,frame)
    local c,w,h=self.cache,frame.width,frame.height
    if w<1 or h<1 then return end
    local function put(x,y,s,tone)
      if y>h or x>w then return end
      return frame:print(x,y,ink[tone] and ink[tone](s) or s)
    end
    if w<48 or h<12 then put(1,1,('Lab: need 48x12'):sub(1,w),'attention'); return end
    local m,n=c.model,c.index
    local wide=w>=100 and h>=17
    local width=wide and w-30 or w
    local x=put(1,1,' LAB ','hot')
    for i,name in ipairs(names) do
      x=put(x,1,' '..i..(w>=72 and ' '..name or '')..' ',i==n and 'selected' or 'muted')
    end
    local chart,now=pulse(c.tick)
    put(1,3,c.paused and ' HOLD ' or ' DEMO ',c.paused and 'hot' or 'calm')
    put(8,3,chart,'heading')
    put(26,3,('queue %d  %s'):format(now,names[n]),'bold')
    if w>=64 then put(w-15,3,' READ ONLY ','hot') end
    if c.help then
      local commands={'1-5     Switch board','j / k   Move or scroll','Tab     List / details','Space   Freeze / play simulated queue','i       Task / worker details','?       Return to the board','Read only. Production actions are disabled.'}
      for i,line in ipairs(commands) do put(3,4+i,line,i==1 and 'heading' or 'muted') end
    else
      local rows=core.rows(m,width,h-4,true)
      -- Replace the production action hints. This block never executes effects.
      put(1,5,('%s   %d / %d   ·   %s'):format(names[n],m.pos,#m.list,m.reader and 'Details' or 'List'),'heading')
      for i=2,#rows-1 do
        local col=1
        for _,span in ipairs(rows[i]) do col=put(col,i+4,span.text,span.style) end
      end
      if wide then
        local left=width+3
        local metric,value=metrics[n][1],metrics[n][2]
        put(left,5,metric,'heading')
        local peak=1
        for _,item in ipairs(m.list) do peak=math.max(peak,value(item)) end
        for i,item in ipairs(m.list) do
          local v=value(item)
          local size=math.floor(12*v/peak+0.5)
          local label=item.project or item.summary or item.path:match('[^/]+$')
          local y=i+(n==1 and 6 or 5)
          put(left,y,('%-8s %2d '):format(label,v),i==m.pos and 'selected' or 'muted')
          put(left+12,y,('█'):rep(size)..('·'):rep(12-size),i==m.pos and 'heading' or 'divider')
        end
        local item=m.list[m.pos]
        local status=item.attention or item.status or (item.repo and 'local only' or item.needs_you>0 and 'needs you' or 'unread')
        local warn=status=='dirty' or status=='failed' or status=='suspect' or status:find('needs')
        put(left,14,' '..status:gsub('_',' '):upper()..' ',warn and 'hot' or 'calm')
        put(left,16,n==2 and 'Lower rank comes first' or 'Scale: 0 to '..peak,'muted')
      end
    end
    put(1,h,' 1-5 boards  j/k move  Tab focus  ? keys ','selected')
    if w>=65 then put(43,h,' Space pause/play ','muted') end
  end
  local function tick(self)
    local c=self.cache
    c.scheduled=false
    if c.paused then return end
    c.tick=(c.tick+1)%#samples
    self:redraw()
    c.scheduled=true
    self:after(0.5,tick)
  end
  rex.block_type{
    name='org.jeeves.lab.board',title='Jeeves / Replay',options={},draw=draw,
    create=function(self)
      self.cache.tick,self.cache.scheduled=0,true
      open(self,3)
      self:redraw()
      self:after(0.5,tick)
    end,
    key=function(self,e)
      local c=self.cache
      local k=({down='j',up='k',tab='Tab',space=' ',['shift+/']='?'})[e.key] or e.key
      if k=='?' or e.text=='?' then c.help=not c.help
      elseif k:match('^[1-5]$') then open(self,tonumber(k))
      elseif k==' ' then
        c.paused=not c.paused
        if not c.paused and not c.scheduled then tick(self); return end
      elseif not c.help and (k=='j' or k=='k' or k=='Tab' or (k=='i' and c.model.view=='tasks')) then
        core.reduce(c.model,{key=k})
      end
      self:redraw()
    end,
  }
end
