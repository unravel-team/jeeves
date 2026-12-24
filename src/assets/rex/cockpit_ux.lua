-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2026 Unravel.tech, Vedang Manerikar
-- Presentation layer over cockpit_core. It owns layout, color and motion.
-- It never builds an effect: a command replays keys through core.reduce, so
-- confirmations and stale-data guards stay in the core.
return function(core)
local ui = core.ui
local U = {}
local SPIN = {'⠋','⠙','⠹','⠸','⠼','⠴','⠦','⠧','⠇','⠏'}
local BARS = {'▁','▂','▃','▄','▅','▆','▇','█'}
local LAYOUTS = {'auto','board','side','stacked'}
-- The Kanban board needs room for five lanes and three cards in a lane.
local BOARD_COLUMNS,BOARD_ROWS = 120,24
local TABS = {{'1','Reports','reports'},{'2','Work','work'},{'3','Local Changes','local-changes'},
  {'4','Housekeeping','housekeeping'}}
local HISTORY = 24
local function state(m)
  if not m.ux then m.ux={tick=0,flash=0,toast=0,grow=0,layout=1,history={},hits={}} end
  return m.ux
end
-- What a layout choice draws on this view and grid: board, side or stacked.
-- Auto draws Work as the Kanban board when the grid has room for it.
local function layout_of(m,mode,width,height)
  if m.view=='tasks' and (mode=='board' or mode=='auto' and width>=BOARD_COLUMNS and height>=BOARD_ROWS) then
    return 'board'
  end
  -- The comparison column needs the same grid as in the core.
  local compare = ui.scopes[m.view] and width>=101 and height>=17
  if mode=='side' or mode~='stacked' and width>=(compare and 132 or 110) then return 'side' end
  return 'stacked'
end
-- z moves to the next choice that changes the frame. When that frame is
-- also the frame of auto, auto wins, so the cycle always returns to auto.
local function cycle(m,u)
  local width,height = u.width or 0,u.height or 0
  local now = layout_of(m,LAYOUTS[u.layout],width,height)
  for step=1,#LAYOUTS-1 do
    local n = (u.layout+step-1)%#LAYOUTS+1
    local kind = layout_of(m,LAYOUTS[n],width,height)
    if kind~=now then
      u.layout = kind==layout_of(m,'auto',width,height) and 1 or n
      return
    end
  end
end

-- One palette for Rex styles and for tests. Every color is a pair: the first
-- value is for a dark theme, the second for a light theme. Rex picks one per
-- client from { light = color, dark = color }. Body text sets no color, so
-- it takes the foreground of the theme. A tone has a pill, a text color and
-- a card variant. Every style also has a selected, a flash and a card variant.
local TONES = {need={'#eac46d','#a05a00'},fail={'#fa8888','#c62828'},suspect={'#ff9e64','#c2410c'},
  run={'#7fd88f','#1a7f37'},review={'#c5a8ff','#6f42c1'},ready={'#88bbff','#0969da'},idle={'#8696a8','#5f6c7b'}}
local INK,CARD,SEL,HOT = {'#0b1622','#ffffff'},{'#16222f','#eef2f6'},{'#22384d','#d6e6f5'},{'#2f5270','#b6d4ef'}
local ACC,ACC_BG,TAB_BG,CHIP_BG = {'#82e2ed','#0b7285'},{'#99dcec','#0b7285'},{'#1b2a3a','#e4eaf0'},{'#2a3b4f','#e1e7ee'}
local MUTED,DIM,FAINT,AMBER = {'#9fb3c8','#4b5c6f'},{'#7f93ab','#5b6b7e'},{'#4a5d73','#9aa7b6'},{'#ffc673','#b35900'}
-- theme is nil for the adaptive pairs, or 'light' or 'dark' for one fixed set.
function U.styles(theme)
  local s = {
    text={},dim={fg=DIM},faint={fg=FAINT},accent={fg=ACC,bold=true},
    brand={fg=INK,bg=ACC,bold=true},tab={fg=MUTED,bg=TAB_BG},
    tab_on={fg=INK,bg=ACC_BG,bold=true},tab_key={fg={'#5f7690','#8090a2'},bg=TAB_BG},
    tab_key_on={fg={'#31556b','#bfe6ee'},bg=ACC_BG},live={fg=TONES.run,bold=true},
    busy={fg=TONES.need,bold=true},chip={fg={'#d6deeb','#33414f'},bg=CHIP_BG},
    chip_on={fg=INK,bg=ACC,bold=true},keycap={fg={'#cfe6f5','#1f3a52'},bg={'#24364a','#dfe7ef'},bold=true},
    match={fg=AMBER,bold=true,underline=true},key={fg=AMBER,bold=true},box={fg={'#5f89b3','#7a96b3'}},
    box_title={fg=ACC,bold=true},thumb={fg=ACC},track={fg=CHIP_BG},pane_on={fg=INK,bg=ACC,bold=true},
    pane_off={fg=MUTED,bg=TAB_BG},rule_on={fg=ACC},rule_off={fg={'#2f4257','#c5d0db'}},
    toast={fg={'#0b1622','#3d2a00'},bg={'#ffc673','#ffd98a'},bold=true},
    toast_hot={fg={'#0b1622','#3d2a00'},bg={'#ffe2a8','#ffecc0'},bold=true},
    card={fg=MUTED,bg=CARD},card_num={fg={'#ffffff','#111827'},bg=CARD,bold=true},card_faint={fg=FAINT,bg=CARD},
    pulse1={fg={'#7fd88f','#1a7f37'},bold=true},pulse2={fg={'#5fb873','#3c9a55'}},
    pulse3={fg={'#3f8f55','#74b987'}},pulse4={fg={'#5fb873','#3c9a55'}},
    p1={fg={'#82e2ed','#0b7285'}},p2={fg={'#c5a8ff','#6f42c1'}},p3={fg={'#7fd88f','#1a7f37'}},
    p4={fg={'#ff9e64','#c2410c'}},p5={fg={'#88bbff','#0969da'}},p6={fg={'#f2a7c3','#bf3989'}},
    -- Names that core.lines and core.rows emit.
    heading={bold=true,fg=ACC},quote={fg=TONES.ready},code={fg=TONES.review},bold={bold=true},
    italic={italic=true},bullet={fg={'#74bdb2','#0b7285'},bold=true},link={fg={'#69e0ef','#0969da'},underline=true},
    attention={fg=TONES.need},blocked={fg=TONES.fail},divider={fg={'#74bdb2','#7a96b3'}},
    selected={fg={'#172532','#ffffff'},bg=ACC_BG,bold=true},footer={fg={'#a2c4e8','#4b5c6f'}},
    notice={fg=AMBER,bold=true},hot={fg={'#301b28','#301b28'},bg={'#ffad91','#ffc2ad'},bold=true},
  }
  for tone,color in pairs(TONES) do
    s[tone]={fg=INK,bg=color,bold=true}
    s[tone..'_fg']={fg=color,bold=true}
    s['card_'..tone]={fg=color,bg=CARD,bold=true}
  end
  s.badge,s.badge_calm,s.stale = s.need,s.ready,s.fail
  local function color(c)
    if theme then return c[theme=='light' and 2 or 1] end
    return {dark=c[1],light=c[2]}
  end
  local out = {}
  for name,spec in pairs(s) do
    for suffix,bg in pairs({['']=false,['/sel']=SEL,['/hot']=HOT,['/card']=CARD}) do
      local copy = {}
      for k,v in pairs(spec) do copy[k]=v end
      copy.bg=copy.bg or bg or nil
      if copy.fg then copy.fg=color(copy.fg) end
      if copy.bg then copy.bg=color(copy.bg) end
      out[name..suffix]=copy
    end
  end
  return out
end

local function builder(width,measure)
  local b = {spans={},n=0}
  function b.add(text,style)
    if b.n>=width or text=='' then return b end
    local cells
    text,cells = ui.clip(text,width-b.n,measure)
    local last = b.spans[#b.spans]
    if last and last.style==style then last.text=last.text..text
    else b.spans[#b.spans+1]={text=text,style=style or 'text'} end
    b.n=b.n+cells
    return b
  end
  function b.pad(to,style)
    if to>b.n then b.add(string.rep(' ',to-b.n),style or 'text') end
    return b
  end
  function b.right(text,style,fill)
    local cells = measure(text)
    if b.n+cells+1<=width then b.pad(width-cells,fill); b.add(text,style) end
    return b
  end
  function b.done(style) b.pad(width,style); return b.spans end
  return b
end
local function variant(spans,suffix)
  for _,span in ipairs(spans) do span.style=span.style..suffix end
  return spans
end
-- A graph of the last samples. A zero sample is a faint baseline, so the
-- samples with a value stand out in the tone of the card.
local function spark(b,values,width,tone)
  local top = 1
  for _,v in ipairs(values) do top=math.max(top,v) end
  local from = math.max(1,#values-width+1)
  b.add(string.rep(BARS[1],width-(#values-from+1)),'card_faint')
  for i=from,#values do
    local v = values[i]
    b.add(BARS[1+math.floor(v/top*(#BARS-1)+0.5)],v>0 and 'card_'..tone or 'card_faint')
  end
end
local function gauge(done,total,width)
  local on = total>0 and math.floor(done/total*width+0.5) or 0
  return string.rep('▰',on)..string.rep('▱',width-on)
end

-- Greedy subsequence match. It tries several start points and prefers
-- word starts and runs. It returns a score and the matched byte positions.
local function fuzzy(query,text)
  if query=='' then return 0,{} end
  local q,t = query:lower(),text:lower()
  local best,best_at
  local start,tries = 1,0
  while tries<8 do
    local first = t:find(q:sub(1,1),start,true)
    if not first then break end
    local score,at,pos,ok = 0,{},first,true
    for i=1,#q do
      local found = t:find(q:sub(i,i),pos,true)
      if not found then ok=false; break end
      score=score+10-math.min(6,found-pos)
      if i>1 and found==at[#at]+1 then score=score+8 end
      if found==1 or t:sub(found-1,found-1):find('[^%w]') then score=score+6 end
      at[#at+1],pos = found,found+1
    end
    if ok and (not best or score>best) then best,best_at=score,at end
    start,tries = first+1,tries+1
  end
  return best,best_at
end
U.fuzzy = fuzzy
local function highlight(b,text,at,style,fill)
  for _,i in ipairs(at or {}) do if text:byte(i)>=128 then at=nil; break end end
  if not at or #at==0 then return b.add(text,fill) end
  local pos = 1
  for _,i in ipairs(at) do
    b.add(text:sub(pos,i-1),fill)
    b.add(text:sub(i,i),style)
    pos=i+1
  end
  return b.add(text:sub(pos),fill)
end

local function commands(m)
  local list,x = {},m.list[m.pos]
  local view = m.view
  local function add(label,keys,hint) list[#list+1]={label=label,keys=keys,hint=hint or keys[#keys]} end
  add('Filter by project',{'/','p'},'/ p')
  add('Filter by keyword',{'/','k'},'/ k')
  if #m.filters>0 then
    add('Pop last filter',{'/','u'},'/ u')
    add('Clear filters',{'/','/'},'/ /')
  end
  for _,name in ipairs(ui.projects(m)) do
    add('Filter project: '..name,{'/',{key='p',project=name}},'/ p')
  end
  if x then
    if view=='projects' then
      add('Open project reports',{'Enter'}); add('Mark project read',{'M'})
    end
    if view=='tasks' then
      if x.worker then add('Jump to the live worker pane',{'J'},'Enter') end
      if x.task then add('Reply to the coordinator',{'r'}) end
      add('Toggle technical details',{'i'})
    end
    if x.repo then
      if ui.can_push(x) then add('Push this repository in a split',{'P'}) end
      add('Open a shell in the repository',{'o'})
    end
    if x.safe_actions and ui.can_shell(x) then add('Open a shell in the workspace',{'o'}) end
    if x.source then add('Open file',{'Enter'}); add('Browse the export folder',{'B'}) end
    if x.kind and not x.safe_actions then add('Reply to this entry',{'r'}) end
    add('Focus details',{'Tab'})
    add('Open links in this entry',{'L'})
    add('Copy a command, a link or the details',{'C'})
  end
  if ui.markable[view] then
    local verb = view=='tasks' and 'Close' or view=='housekeeping' and 'Clean up' or
      view=='local-changes' and 'Push' or 'Mark read'
    add(verb..': marked rows or current row',{'x'})
    add('Mark row and advance',{'m'}); add('Mark all eligible rows',{'*','a'},'* a')
    add('Invert marks',{'t'}); add('Clear all marks',{'U'})
  end
  if view=='tasks' then add('Cycle group: All Active / Needs You / Running / In Review',{'v'}) end
  if view=='reports' then add('Cycle section: Unread / Read / All',{'v'}) end
  if ui.scopes[view] then add('Toggle all rows / '..ui.scopes[view]:lower()..' rows',{'a'}) end
  if view=='projects' or view=='reports' or view=='decisions' then add('Archive closed-task progress',{'c'}) end
  add('Refresh',{'g'})
  add('Unread and decisions',{'D'}); add('Project files',{'f'})
  for _,tab in ipairs(TABS) do add('Go to '..tab[2],{tab[1]}) end
  add('Layout: cycle auto / board / side by side / stacked',{},'z')
  list[#list].layout=true
  add('Help: all keys',{'?'}); add('Back, or close the board',{'q'})
  return list
end
-- Commands first, then rows. Rows appear only for a typed query.
function U.search(m,query)
  local found = {}
  for order,c in ipairs(commands(m)) do
    local score,at = fuzzy(query,c.label)
    if score then found[#found+1]={score=score+1,order=order,at=at,item=c,label=c.label} end
  end
  if query~='' then
    for n=1,math.min(#m.list,300) do
      local label = ui.title(m,m.list[n])
      local score,at = fuzzy(query,label)
      if score then found[#found+1]={score=score,order=1000+n,at=at,row=n,label=label} end
    end
  end
  table.sort(found,function(a,b)
    if a.score~=b.score then return a.score>b.score end
    return a.order<b.order
  end)
  return found
end
local function typed(s,k,text)
  if k=='Backspace' then return (s:gsub('[^\128-\191][\128-\191]*$','')) end
  text = text or (#k==1 and k or nil)
  if text and not text:find('%c') and #s+#text<=64 then return s..text end
  return s
end
local function busy(m) return m.pending or m.progress or m.saved end
-- Returns handled, keys to replay through core.reduce, and a row to select.
function U.key(m,k,text)
  local u = state(m)
  local p = u.palette
  if p then
    if k=='Escape' then u.palette=nil
    elseif k=='Enter' then
      local hit = p.items[p.choice]
      if not hit then return true end
      if busy(m) then p.message='Busy. Try again in a moment.'; return true end
      u.palette=nil
      if hit.row then return true,nil,hit.row end
      if hit.item.layout then cycle(m,u); return true end
      return true,hit.item.keys
    elseif k=='Up' or k=='Down' or k=='Tab' or k=='Shift+Tab' then
      local step = (k=='Up' or k=='Shift+Tab') and -1 or 1
      p.choice=math.max(1,math.min(#p.items,p.choice+step))
    else
      local query = typed(p.query,k,text)
      if query~=p.query then p.query,p.choice,p.items,p.message=query,1,U.search(m,query),nil end
    end
    return true
  end
  if m.mode~='list' or m.prefix or u.plain then return false end
  if k==':' or k=='ctrl+k' or k=='ctrl+p' then
    u.palette={query='',choice=1,items=U.search(m,'')}
    return true
  end
  if k=='z' then cycle(m,u); return true end
  -- On the Kanban board, Left and Right select a card in the nearest lane
  -- that has cards. At the first or the last lane, the selection stays.
  local step = (k=='Left' or k=='h') and -1 or (k=='Right' or k=='l') and 1
  if step and not m.reader and m.list[m.pos] and
      layout_of(m,LAYOUTS[u.layout],u.width or 0,u.height or 0)=='board' then
    local lanes,from,depth = {},U.lane(m.list[m.pos]),1
    for n,x in ipairs(m.list) do
      local c = U.lane(x)
      lanes[c]=lanes[c] or {}
      table.insert(lanes[c],n)
      if n==m.pos then depth=#lanes[c] end
    end
    for c=from+step,step<0 and 1 or U.lanes,step do
      if lanes[c] then return true,nil,lanes[c][math.min(depth,#lanes[c])] end
    end
    return true
  end
  return false
end
function U.click(m,x,y)
  local u = state(m)
  if u.palette or u.plain or m.mode~='list' or m.prefix or busy(m) then return false end
  for _,hit in ipairs(u.hits) do
    if y==hit.y and x>=hit.x1 and x<=hit.x2 then return true,hit.keys,hit.row end
  end
  return false
end
-- The plugin calls this on a short timer. True means a frame changed.
function U.tick(m)
  local u = state(m)
  u.tick,u.ticking = u.tick+1,true
  if m.pending or m.progress or u.tick<=u.flash or u.tick<=u.toast or u.tick<=u.grow then return true end
  return (u.pulse or u.palette or m.mode=='pick') and u.tick%4==0 or false
end

local function badge(m,id)
  local d = m.data
  if id=='reports' then
    local needs,unread = 0,0
    for _,p in ipairs(d.projects or {}) do
      needs,unread = needs+(p.needs_you or 0),unread+(p.unread or 0)+(p.decisions or 0)
    end
    if needs>0 then return needs,'badge' end
    return unread,'badge_calm'
  end
  local n = 0
  if id=='work' then
    for _,t in ipairs(d.tasks or {}) do if t.rank==1 and (t.priority or 9)<9 then n=n+1 end end
    return n,'badge'
  end
  for _,x in ipairs(d[id] or {}) do
    if x.repo and x.ahead_count>0 or x.safe_actions and #x.safe_actions>0 then n=n+1 end
  end
  return n,'badge_calm'
end
local function tab_row(m,u,width,measure,y)
  local b = builder(width,measure)
  local status,style
  if m.pending=='load' or m.progress then status,style = SPIN[u.tick%#SPIN+1]..' syncing','busy'
  elseif m.stale then status,style = ' STALE ','stale'
  else status,style = '● live '..((m.at or ''):match('%d%d:%d%d') or '--:--'),'live' end
  b.add(' JEEVES ','brand').add(' ')
  local active = ui.view_name(m)
  local short = width<96
  for _,tab in ipairs(TABS) do
    local on = tab[3]==active
    local from = b.n+1
    b.add(' '..tab[1]..' ',on and 'tab_key_on' or 'tab_key')
    b.add((short and tab[2]:match('^%S+') or tab[2])..' ',on and 'tab_on' or 'tab')
    local n,tone = badge(m,tab[3])
    if n>0 then b.add(' '..n..' ',tone) end
    u.hits[#u.hits+1]={y=y,x1=from,x2=b.n,keys={tab[1]}}
    b.add(' ')
  end
  b.right(status..' ',style)
  return b.done()
end
local function context_row(m,u,width,measure)
  local b = builder(width,measure)
  if m.progress then
    b.add(' '..SPIN[u.tick%#SPIN+1]..' ','busy').add(m.progress,'notice')
    if m.batch then
      local total,cells = #m.batch.jobs,math.min(24,math.max(6,width-b.n-4))
      local on = math.floor((m.batch.index-1)/total*cells+0.5)
      -- The head of the bar blinks while the current job runs.
      local head = u.tick%2==0 and '▰' or '▱'
      b.add('  ').add(string.rep('▰',on),'accent').add(head,'busy').add(string.rep('▱',cells-on-1),'faint')
    end
    return b.done()
  end
  local title = ({projects='Projects',decisions='Unread',research='Files',reports='Report entries',
    tasks='Work',['local-changes']='Local Changes',housekeeping='Housekeeping'})[m.view]
  b.add(' '..title,'accent')
  if #m.filters>0 then
    b.add('  ').add(ui.filter_label(m),m.editing and 'chip_on' or 'chip')
    if ui.marked(m)>0 then b.add(' ').add(' '..ui.marked(m)..' marked ','need') end
    b.right('/ filters  : commands ','faint')
    return b.done()
  end
  if m.project then b.add(' › ','faint').add(m.project,'text') end
  b.add(' ').add(' '..m.pos..'/'..#m.list..' ','chip')
  if ui.marked(m)>0 then b.add(' ').add(' '..ui.marked(m)..' marked ','need') end
  local scope = ui.scope(m)
  if m.view=='tasks' then
    -- The v key cycles these groups. The counts follow the a scope.
    local counts = {0,0,0,0}
    for _,t in ipairs(m.data.tasks or {}) do
      if m.show_all or (t.priority or 9)<9 then
        counts[1]=counts[1]+1
        if t.rank==1 then counts[2]=counts[2]+1 end
        if t.worker and t.worker.live=='running' then counts[3]=counts[3]+1 end
        if t.rank==4 then counts[4]=counts[4]+1 end
      end
    end
    b.add('  ')
    for n,label in ipairs({'All','Needs you','Running','In review'}) do
      b.add(' '..label..' '..counts[n]..' ',n==m.group and 'chip_on' or 'chip')
    end
    scope=m.show_all and 'all rows · a active' or 'v group · a all'
  end
  if scope~='' then b.add('  ').add(scope,'dim') end

  b.right(': commands  z '..LAYOUTS[u.layout]..' ','faint')
  return b.done()
end

local CARDS = {{1,'NEEDS YOU','need'},{2,'FAILED','fail'},{3,'SUSPECT','suspect'},{5,'WORKING','run'},
  {4,'IN REVIEW','review'}}
local function sample(m,u)
  if not m.counts or u.sampled==m.counts then return end
  u.sampled=m.counts
  for rank,n in ipairs(m.counts) do
    local h = u.history[rank] or {}
    h[#h+1]=n
    if #h>HISTORY then table.remove(h,1) end
    u.history[rank]=h
  end
end
-- Two rows of cards on a wide grid, one compact strip on a narrow one.
local function telemetry(m,u,width,measure,rows)
  local h,c = m.data.health,m.counts
  local fleet = ('%d/%d'):format(h.running,h.deputies)
  local healthy = h.manager=='running'
  if width<96 then
    local b = builder(width,measure)
    b.add(' Manager ','dim').add(healthy and '● ' or '✗ ',healthy and 'run_fg' or 'fail_fg').add(h.manager,'text')
    b.add('  Deputies ','dim').add(gauge(h.running,h.deputies,4)..' '..fleet,'run_fg')
    for _,card in ipairs(CARDS) do
      b.add('  ').add(' '..c[card[1]]..' ',c[card[1]]>0 and card[3] or 'idle').add(' '..card[2]:lower(),'dim')
    end
    rows[#rows+1]=b.done()
    return
  end
  local gap = 1
  local cell = math.floor((width-gap*#CARDS)/(#CARDS+1))
  local top,bottom = builder(width,measure),builder(width,measure)
  -- Each card has a bar in its tone at the left edge, as a status light.
  local function card(label,tone,value,graph,last)
    local from = top.n
    top.add('▌'..ui.clip(' '..label,cell-2,measure),'card_'..tone).pad(from+cell,'card')
    bottom.add('▌','card_'..tone).add(' '..value..' ','card_num')
    graph(bottom,math.max(3,cell-#value-5))
    bottom.pad(from+cell,'card')
    if not last then top.add(string.rep(' ',gap)); bottom.add(string.rep(' ',gap)) end
  end
  local fleet_tone = healthy and 'run' or 'fail'
  local label = 'FLEET'
  for _,long in ipairs({'MANAGER '..h.manager:upper(),'FLEET · manager '..h.manager}) do
    if measure(long)<=cell-3 then label=long end
  end
  card(label,fleet_tone,fleet,function(b,room)
    b.add(gauge(h.running,h.deputies,math.min(10,room)),'card_'..fleet_tone)
    if h.unknown>0 then b.add(' '..h.unknown..' unknown','card_suspect')
    elseif healthy then b.add(' ●','pulse'..(math.floor(u.tick/4)%4+1)..'/card'); u.pulse=true end
  end)
  for i,spec in ipairs(CARDS) do
    local n = c[spec[1]]
    local tone = n>0 and spec[3] or 'idle'
    card(spec[2],tone,tostring(n),function(b,room)
      spark(b,u.history[spec[1]] or {n},math.min(HISTORY,room),tone)
    end,i==#CARDS)
  end
  rows[#rows+1]=top.done()
  rows[#rows+1]=bottom.done()
end

local PILLS = {needs_you={'NEEDS YOU','need'},failed={'FAILED','fail'},suspect={'SUSPECT','suspect'},
  needs_review={'REVIEW','review'},working={'WORKING','run'},active={'ACTIVE','ready'},ready={'READY','ready'},
  live={'LIVE','run'}}
local function pill(b,label,tone,cells)
  local pad = math.max(0,cells-#label)
  local left = math.floor(pad/2)
  return b.add(string.rep(' ',left)..label..string.rep(' ',pad-left),tone)
end
local function project_tone(name)
  local sum = 0
  for i=1,#name do sum=sum+name:byte(i) end
  return 'p'..(sum%6+1)
end
local STATUS = {idle='ready',empty='ready',missing='suspect',landed='run',forgotten='suspect',dangling='suspect',
  active='idle',clean='idle'}
-- The comparison column of the core: a badge, then a value with a bar or a
-- note. Here the badge takes the tone of the row and the bar grows in.
local COMPARE = 33
local LEGEND = {projects='Unread reports',tasks='Queue rank / min since progress',
  ['local-changes']='Unpushed commits',housekeeping='Status / cleanup review'}
local ALARM = {STALE=true,OFFLINE=true,UNKNOWN=true}
local function compare_tone(m,x,label)
  if m.view=='projects' then return label=='NEEDS YOU' and 'need' or 'ready' end
  if m.view=='local-changes' then return x.error~='' and 'fail' or x.ahead_count>0 and 'need' or 'idle' end
  if m.view=='housekeeping' then return x.protected and 'idle' or STATUS[x.status] or 'idle' end
  if x.coordinator_row then return 'run' end
  local spec = x.rank==4 and PILLS.needs_review or PILLS[x.attention]
  return spec and spec[2] or 'idle'
end
local function compare_cells(m,u,x,measure)
  local label,_,value,note = ui.comparison(m,x)
  local tone = compare_tone(m,x,label)
  local b = builder(COMPARE,measure)
  local text,cells = ui.clip(label,15,measure)
  -- Every badge has the same size, so the column reads as one edge.
  b.add(' '..text..string.rep(' ',15-cells)..' ',tone)
  if value then
    local number = tostring(value)..(m.view=='tasks' and 'm' or '')
    b.add(string.rep(' ',math.max(0,7-#number))..number..' ',tone..'_fg')
    if #number<=7 then
      local size = u.peak>0 and math.floor(8*value/u.peak+0.5) or 0
      -- Without a timer the bar is full at once. With one it grows in.
      local ease = u.ticking and math.min(1,1-(u.grow-u.tick)/4) or 1
      local grown = math.floor(size*ease+0.5)
      b.add(string.rep('█',grown),tone..'_fg').add(string.rep('·',8-grown),'faint')
    end
  elseif note then b.add(' '..note,ALARM[note] and 'fail_fg' or 'dim') end
  return b.done()
end
local function item_row(m,u,x,full,measure,selected)
  local compare = u.compare
  local width = compare and full-COMPARE or full
  local b = builder(width,measure)
  b.add(selected and '▌' or ' ','accent').add(ui.is_marked(m,x) and '✓' or ' ','need_fg')
  if m.view=='projects' then
    b.add(x.title or x.project,(x.needs_you or 0)>0 and 'bold' or 'text')
    if x.title and x.title~=x.project then b.add(' '..x.project,'faint') end
    if not u.name_cells then
      u.name_cells=0
      for _,p in ipairs(m.list) do
        local cells = measure(p.title or p.project)+(p.title and p.title~=p.project and measure(p.project)+1 or 0)
        u.name_cells=math.max(u.name_cells,cells)
      end
    end
    b.pad(2+math.min(math.floor(width*0.45),u.name_cells)).add(' ')
    if (x.needs_you or 0)>0 then b.add(' ! '..x.needs_you..' ','need').add(' ') end
    if (x.unread or 0)>0 and not compare then b.add(' ● '..x.unread..' ','ready').add(' ') end
    if (x.decisions or 0)>0 then b.add(' ◆ '..x.decisions..' ','review').add(' ') end
    b.add(' '..ui.prose(x.news or ''),'dim')
  elseif x.repo then
    b.add(ui.basename(x),'bold').add(' ')
    pill(b,x.vcs,'idle',#x.vcs+2).add(' ')
    if x.error~='' then b.add(' ERROR ','fail').add(' '..x.error,'blocked')
    else
      local n = x.ahead_count
      if not compare then
        b.add(string.rep('▮',math.min(n,8))..(n>8 and '+' or ''),n>0 and 'need_fg' or 'faint')
        b.add(' +'..n,n>0 and 'need_fg' or 'dim')
      end
      if not x.remote then b.add(' ').add(' no remote ','suspect') end
      b.add('  '..(x.commits[1] and x.commits[1].subject or ''),'dim')
    end
  elseif x.safe_actions then
    pill(b,x.kind:upper(),'idle',11).add(' ')
    local status = x.status=='forgotten' and 'dangling' or x.status
    if not compare then pill(b,ui.words(status),STATUS[x.status] or 'idle',10).add(' ') end
    b.add(x.kind=='workspace' and x.path~='' and ui.basename(x) or ui.label(x),'text')
    local action = not compare and ui.cleanup(x)
    if action then b.right('x '..ui.words(action)..' ','run_fg')
    elseif x.protected and not compare then b.right('protected ','faint') end
  elseif x.coordinator_row then
    if not compare then pill(b,'LIVE','run',11) end
    b.add(' ●',('pulse'..(math.floor(u.tick/4)%4+1))).add(' ')
    b.add(x.worker.role..'  ','dim').add(x.worker.name,'bold').add('  '..x.worker.agent,'dim')
    u.pulse=true
  elseif x.attention then
    local running = x.worker and x.worker.live=='running'
    local spec = x.rank==4 and PILLS.needs_review or PILLS[x.attention] or {ui.words(x.attention):upper(),'idle'}
    if not compare then pill(b,spec[1],spec[2],11) end
    if running then b.add(' ●','pulse'..(math.floor(u.tick/4)%4+1)); u.pulse=true else b.add('  ') end
    b.add(' ')
    if x.project then b.add(x.project,project_tone(x.project)).add('  ') end
    local chip = x.worker and '⚙ '..x.worker.name..' ' or ''
    if width-b.n-measure(chip)<18 then chip='' end
    local room = width-b.n-measure(chip)-1
    b.add(ui.clip(x.title,room,measure),x.rank==1 and 'bold' or 'text')
    if chip~='' then b.right(chip,running and 'run_fg' or 'dim') end
  else
    b.add(ui.title(m,x),'text')
  end
  local spans = b.done()
  if compare then for _,span in ipairs(compare_cells(m,u,x,measure)) do spans[#spans+1]=span end end
  if selected then
    local hot = u.tick<u.flash
    variant(spans,(m.reader and not hot) and '' or hot and '/hot' or '/sel')
    if m.reader then spans[1].style='accent' end
  end
  return spans
end

-- Work as columns of cards. The list order is already by priority, so
-- next and previous walk down one column and then into the next one.
local COLUMNS = {{'NEEDS YOU','need'},{'ATTENTION','fail'},{'IN REVIEW','review'},{'WORKING','run'},{'QUEUE','idle'}}
local function column_of(x)
  if x.coordinator_row then return 4 end
  if x.rank==1 then return 1 end
  if x.rank==2 or x.rank==3 then return 2 end
  if x.rank==4 then return 3 end
  if x.rank==5 or (x.worker and x.worker.live=='running') then return 4 end
  return 5
end
U.lane,U.lanes = column_of,#COLUMNS
local function board_pane(m,u,width,height,measure,y)
  local columns,used = {},{}
  for n,x in ipairs(m.list) do
    local c = column_of(x)
    if not columns[c] then columns[c]={}; used[#used+1]=c end
    table.insert(columns[c],n)
  end
  table.sort(used)
  local cell = math.floor(width/#used)
  local per = math.max(1,math.floor((height-1)/3))
  local rows = {}
  for n=1,height do rows[n]={} end
  local function put(n,spans) for _,span in ipairs(spans) do table.insert(rows[n],span) end end
  for i,c in ipairs(used) do
    local cards,spec = columns[c],COLUMNS[c]
    local w = i==#used and width-cell*(#used-1) or cell
    local at = 0
    for k,n in ipairs(cards) do if n==m.pos then at=k end end
    local first = math.max(0,math.min(#cards-per,at-per))
    local more = #cards>first+per and ' +'..(#cards-first-per)..' more' or ''
    put(1,builder(w,measure).add(' '..spec[1]..' '..#cards..' ',spec[2]).add(more,'dim').done())
    for slot=1,per do
      local n = cards[first+slot]
      local x = n and m.list[n]
      local line = 3*slot-1
      if line+2>height then break end
      local head,meta = builder(w-1,measure),builder(w-1,measure)
      if x then
        -- A card is two filled rows. Its left bar has the tone of the column.
        local selected = n==m.pos
        local running = x.worker and x.worker.live=='running'
        local bar = selected and 'accent' or spec[2]..'_fg'
        head.add('▌',bar).add(' ').add(x.coordinator_row and x.worker.name or x.title,'bold')
        meta.add('▌',bar).add(' ')
        if running then meta.add('● ','pulse'..(math.floor(u.tick/4)%4+1)); u.pulse=true end
        if x.project then meta.add(x.project,project_tone(x.project)).add(' ') end
        meta.add(x.worker and '⚙ '..x.worker.name or x.id or '','dim')
        local badge,_,minutes,note = ui.comparison(m,x)
        local rank = badge:match('^Q%d+') or ''
        meta.right(rank..(minutes and ' '..minutes..'m' or note and ALARM[note] and ' '..note or '')..' ',
          note and ALARM[note] and 'fail_fg' or 'dim')
        local suffix = selected and (u.tick<u.flash and '/hot' or '/sel') or '/card'
        put(line,variant(head.done(),suffix)); put(line+1,variant(meta.done(),suffix))
        for d=0,1 do u.hits[#u.hits+1]={y=y+line+d-1,x1=(i-1)*cell+1,x2=(i-1)*cell+w-1,row=n} end
      else put(line,head.done()); put(line+1,meta.done()) end
      put(line,{{text=' ',style='text'}}); put(line+1,{{text=' ',style='text'}})
      put(line+2,builder(w,measure).done())
    end
  end
  for n=1,height do if #rows[n]==0 then rows[n]=builder(width,measure).done() end end
  m.page=per
  return rows
end
local function scrollbar(rows,first,page,total,top)
  if total<=page or page<1 then return end
  local thumb = math.max(1,math.floor(page*page/total))
  local at = math.floor(top*(page-thumb)/(total-page)+0.5)
  for n=1,page do
    local row = rows[first+n-1]
    if row then
      local on = n>at and n<=at+thumb
      row[#row+1]={text=on and '┃' or '│',style=on and 'thumb' or 'track'}
    end
  end
end
local function pane_title(label,focused,width,measure,legend)
  local b = builder(width,measure)
  b.add(' '..label..' ',focused and 'pane_on' or 'pane_off')
  local rule = focused and 'rule_on' or 'rule_off'
  if legend and b.n+#legend+4<=width then
    b.add(string.rep('─',width-b.n-#legend-3),rule).add(' '..legend..' ','dim')
  end
  return b.add(string.rep('─',width),rule).done()
end
-- The keys that act on the details, at the right end of the pane title.
local function details_hint(m) return m.reader and 'n/p scroll  C copy' or 'C copy' end
local function list_pane(m,u,width,height,measure,y)
  local rows,display = {},m.display or {}
  m.top=ui.viewport(m.top or 0,(m.positions or {})[m.pos] or 1,#display,height)
  u.peak=0
  if u.compare then
    -- As in the core, bars compare only the rows on screen.
    for n=1,height do
      local x = display[m.top+n]
      if x and x.item then u.peak=math.max(u.peak,select(3,ui.comparison(m,x.item)) or 0) end
    end
  end
  for n=1,height do
    local x = display[m.top+n]
    if x and x.item then
      rows[n]=item_row(m,u,x.item,width-1,measure,x.index==m.pos)
      u.hits[#u.hits+1]={y=y+n-1,x1=u.left+1,x2=u.left+width,row=x.index}
    elseif x then rows[n]=builder(width-1,measure).add(x.label,x.style).done()
    else rows[n]=builder(width-1,measure).done() end
  end
  scrollbar(rows,1,height,#display,m.top)
  for _,row in ipairs(rows) do if #row==0 or row[#row].style~='thumb' and row[#row].style~='track' then
    row[#row+1]={text=' ',style='text'} end end
  return rows
end
local KEY_NAMES = {Enter=true,Tab=true,Esc=true,Space=true,Up=true,Down=true}
local function is_key(token) return #token<=2 or token:find('[/+]') or KEY_NAMES[token] or false end
-- Details of a Work row: the task name, then one line of state, then the
-- text of the core. The core still writes the hints and the sections.
local function task_detail(m,u,width,measure)
  local x = m.list[m.pos]
  if m.view~='tasks' or m.mode=='help' or m.technical or not x or not x.attention or x.coordinator_row then return end
  local prompt,rest = ui.screen(m):match('^[^\n]*\n?([^\n]*)\n?(.*)$')
  local rows = {}
  local b = builder(width,measure)
  if x.project then b.add(x.project,project_tone(x.project)).add(' · ','faint') end
  for word in (x.task and x.task.title or x.title):gmatch('%S+') do
    if b.n>0 and b.n+measure(word)+1>width then rows[#rows+1]=b.done(); b=builder(width,measure) end
    b.add(ui.clip(word,width,measure)..' ','bold')
  end
  rows[#rows+1]=b.done()
  local running = x.worker and x.worker.live=='running'
  local spec = x.rank==4 and PILLS.needs_review or PILLS[x.attention] or {ui.words(x.attention):upper(),'idle'}
  b = builder(width,measure).add(' '..spec[1]..' ',spec[2]).add(' '..x.id,'dim')
  if x.worker then b.add('  ⚙ '..x.worker.name,running and 'run_fg' or 'dim') end
  local badge,_,minutes,note = ui.comparison(m,x)
  local rank = badge:match('^Q%d+')
  if rank then b.add('  '..rank,'faint') end
  if minutes then b.add(' · '..minutes..'m since progress','faint')
  elseif note then b.add(' · '..note,ALARM[note] and 'fail_fg' or 'faint') end
  rows[#rows+1]=b.done()
  -- The hint line of the core, with each key in the key color.
  local hint = {}
  for part in (prompt..' · '):gmatch('(.-) · ') do
    local label,action = part:match('^(.-: )(.*)$')
    local token = (action or part):match('^%S+') or ''
    hint[#hint+1]=(label or '')..(is_key(token) and '`'..token..'`'..(action or part):sub(#token+1) or action or part)
  end
  for _,row in ipairs(ui.lines(table.concat(hint,' · '),width,measure)) do
    for _,span in ipairs(row) do span.style=span.style=='code' and 'key' or 'dim' end
    rows[#rows+1]=row
  end
  -- A blank row sets each section apart.
  local wrapped = false
  for _,row in ipairs(ui.lines(rest,width,measure)) do
    local heading = row[1] and row[1].style=='heading'
    if heading and not wrapped then rows[#rows+1]={} end
    rows[#rows+1],wrapped = row,heading
  end
  return rows
end
local function detail_pane(m,u,width,height,measure)
  local body = task_detail(m,u,math.max(1,width-2),measure) or ui.detail(m,math.max(1,width-2))
  m.has_links=false
  for _,row in ipairs(body) do
    for _,span in ipairs(row) do if span.style=='link' then m.has_links=true end end
  end
  m.scroll=math.min(m.scroll,math.max(0,#body-height))
  local rows = {}
  for n=1,height do
    local b = builder(width-1,measure).add(' ')
    for _,span in ipairs(body[n+m.scroll] or {}) do b.add(span.text,span.style) end
    rows[n]=b.done()
  end
  scrollbar(rows,1,height,#body,m.scroll)
  for _,row in ipairs(rows) do if row[#row].style~='thumb' and row[#row].style~='track' then
    row[#row+1]={text=' ',style='text'} end end
  return rows,#body
end
local function footer_row(m,u,width,measure,progress)
  local text,kind = ui.footer(m,width,progress)
  local b = builder(width,measure)
  if kind=='notice' then
    local style = u.tick<u.toast and 'toast_hot' or 'toast'
    return b.add(' ● ',style).add(text,style).done(style)
  end
  -- The core sized this row to the grid, so a key takes no extra cells.
  local pos = 1
  while pos<=#text do
    local from,to = text:find('  +',pos)
    local token = text:sub(pos,(from or #text+1)-1)
    local key,label = token:match('^(%S+) (.+)$')
    if key then b.add(key,'accent').add(' '..label,'dim')
    else b.add(token,token:find('^[%w/]+$') and 'accent' or 'dim') end
    if not from then break end
    b.add(text:sub(from,to),'text')
    pos=to+1
  end
  return b.done()
end

-- One sheet draws the command palette and the project picker of the core.
local function palette_rows(m,u,width,measure,max_rows)
  local picker = not u.palette and ui.picker(m)
  local p = u.palette or picker
  local inner = width-4
  local shown = math.max(1,math.min(max_rows-3,8))
  local first = math.max(0,math.min(#p.items-shown,p.choice-shown))
  local rows = {}
  local head = picker and '╭─ Filter by project ' or '╭─ Command palette '
  rows[1]=builder(width,measure).add(head,'box_title')
    .add(string.rep('─',width-measure(head)-1)..'╮','box').done()
  local caret = u.tick%8<4 and '▏' or ' '
  local input = builder(width-2,measure).add('│ ','box').add('› ','accent').add(p.query..caret,'bold')
    .right(p.message or (#p.items..(#p.items==1 and ' match' or ' matches')),'dim').done()
  local empty = picker and '  No project matches' or '  No command or row matches'
  input[#input+1]={text=' │',style='box'}
  rows[2]=input
  for n=1,shown do
    local hit = p.items[first+n]
    local b = builder(width,measure).add('│ ','box')
    if hit then
      local on = first+n==p.choice
      local suffix = on and '/sel' or ''
      b.add(on and '▸ ' or '  ','accent'..suffix)
      if hit.row then b.add('row  ','faint'..suffix) end
      local hint = picker and hit.count..(hit.count==1 and ' row' or ' rows') or hit.item and hit.item.hint or 'go'
      -- A long label stops before the key, so the key and the frame stay whole.
      local label,at = ui.clip(picker and hit.name or hit.label,math.max(1,width-b.n-#hint-6),measure),{}
      if picker then
        -- The typed text is a plain substring of the name.
        local from = p.query~='' and hit.key:find(p.query,1,true)
        if from then for i=from,from+#p.query-1 do at[#at+1]=i end end
      else at=hit.at or at end
      local shown_at = {}
      for _,i in ipairs(at) do if i<=#label then shown_at[#shown_at+1]=i end end
      highlight(b,label,shown_at,'match'..suffix,'text'..suffix)
      if b.n+#hint+4<=width-2 then b.pad(width-#hint-4,'text'..suffix).add(' '..hint..' ','keycap') end
      b.pad(width-2,'text'..suffix)
    elseif n==1 then b.add(empty,'dim') end
    rows[#rows+1]=b.pad(width-2).add(' │','box').done()
  end
  local hints = picker and ' type to narrow · ↑↓ Tab choose · Enter apply · Esc cancel ' or
    ' ↑↓ choose · Enter run · Esc close '
  rows[#rows+1]=builder(width,measure).add('╰─','box').add(hints,'dim')
    .add(string.rep('─',math.max(0,width-measure(hints)-3))..'╯','box').done()
  return rows,inner
end

-- The cells of a row from column from+1 to column to, in the faint style.
-- A wide character that crosses an edge becomes spaces.
local function dimmed(spans,from,to,measure)
  local out,n = {},0
  for _,span in ipairs(spans) do
    local cells = measure(span.text)
    if n<to and n+cells>from then
      local text = span.text
      if n<from or n+cells>to then
        local at,buf = n,{}
        for c in text:gmatch('[^\128-\191][\128-\191]*') do
          local w = measure(c)
          if at>=from and at+w<=to then buf[#buf+1]=c
          elseif at<to and at+w>from then buf[#buf+1]=string.rep(' ',math.min(to,at+w)-math.max(from,at)) end
          at=at+w
        end
        text=table.concat(buf)
      end
      out[#out+1]={text=text,style='faint'}
    end
    n=n+cells
  end
  return out
end
-- A sheet floats over the middle of the board. The board stays in place
-- and turns faint, so the sheet is the one bright part of the frame.
local function float(rows,sheet,width,height,measure)
  local cells = 0
  for _,span in ipairs(sheet[1]) do cells=cells+measure(span.text) end
  local left = math.floor((width-cells)/2)
  for y=2,height-1 do
    local over = sheet[y-1]
    local row = dimmed(rows[y],0,over and left or width,measure)
    if over then
      for _,span in ipairs(over) do row[#row+1]=span end
      for _,span in ipairs(dimmed(rows[y],left+cells,width,measure)) do row[#row+1]=span end
    end
    rows[y]=row
  end
end

-- Keys at the start of each part of a help line take the key color. A row
-- that continues a wrapped line has no key at its start.
local function help_row(spans,width,measure,continued)
  local text = ''
  for _,span in ipairs(spans) do
    -- The core reads "* a" at the start of a line as a list bullet.
    if span.style~='text' and span.style~='bullet' then return spans,false end
    text=text..span.text
  end
  local b = builder(width,measure)
  local first = true
  for part in (text..' | '):gmatch('(.-) | ') do
    if not first then b.add(' │ ','faint') end
    local keys = ''
    if not (first and continued) then
      local token = part:match('^%S+') or ''
      if is_key(token) then
        keys=token
        local more = part:match('^[*/] (%S+)')
        if more and (#more==1 or KEY_NAMES[more] or more=='Backspace') then keys=keys..' '..more end
      end
    end
    b.add(keys,'key').add(part:sub(#keys+1),'text')
    first=false
  end
  return b.spans,measure(text)
end

-- Modes that ask or confirm stay in core.rows, inside a frame. The core
-- computes whether the whole confirmation is visible from the inner size.
local function modal(m,u,width,height,measure,rows)
  local title = ({help='Help',confirm='Confirm',links='Links',copy='Copy',retry='Reply',edit='Reply',conflict='Conflict',
    discard='Discard reply',sending='Sending'})[m.mode] or 'Jeeves'
  local head = '╭─ '..title..' '
  rows[#rows+1]=builder(width,measure).add(head,'box_title')
    .add(string.rep('─',width-measure(head)-1)..'╮','box').done()
  local inner = core.rows(m,width-4,height-#rows-1)
  local used
  for n=1,height-#rows-1 do
    local b = builder(width,measure).add('│ ','box')
    local spans = inner[n] or {}
    if m.mode=='help' and n>1 and inner[n+1] then
      -- The core wraps a line only when the next word does not fit.
      local word = measure((spans[1] and spans[1].text or ''):match('^%S*'))
      spans,used = help_row(spans,width-4,measure,used and used+1+word>width-4)
    end
    for _,span in ipairs(spans) do b.add(span.text,span.style) end
    rows[#rows+1]=b.pad(width-2).add(' │','box').done()
  end
  local tail = m.mode=='help' and ' : command palette · z layout · click a tab or a row ' or ''
  rows[#rows+1]=builder(width,measure).add('╰─','box').add(tail,'dim')
    .add(string.rep('─',math.max(0,width-measure(tail)-3))..'╯','box').done()
end

function U.rows(m,width,height)
  -- A narrow or short split keeps the proven plain layout.
  local u,measure = state(m),ui.measure(m)
  u.plain,u.width,u.height = width<72 or height<12,width,height
  if u.plain then
    u.palette,m.lanes = nil,false
    return core.rows(m,width,height)
  end
  u.hits,u.pulse,u.left,u.name_cells,u.compare,u.peak = {},false,0,nil,false,0
  sample(m,u)
  local key = m.view..'\0'..m.pos
  if u.selected and u.selected~=key then u.flash=u.tick+3 end
  u.selected=key
  if m.notice~=u.notice then
    u.notice=m.notice
    if m.notice~='' then u.toast=u.tick+5 end
  end
  local rows = {tab_row(m,u,width,measure,1)}
  local browsing = m.mode=='list' or m.mode=='filter' or m.mode=='pick'
  if not browsing then
    modal(m,u,width,height,measure,rows)
    return rows
  end
  rows[2]=context_row(m,u,width,measure)
  if m.view=='tasks' and m.counts and m.data.health and height>=16 then telemetry(m,u,width,measure,rows) end
  local body = height-#rows-1
  local progress
  -- The core reads this flag for the key sheet and the footer.
  m.lanes=false
  if #m.list==0 then
    m.page=math.max(1,body)
    for n=1,body do
      local b = builder(width,measure)
      if n==math.max(1,math.floor(body/3)) then
        local label = ui.empty(m)
        b.pad(math.max(2,math.floor((width-measure(label))/2)-2))
        b.add(m.pending and SPIN[u.tick%#SPIN+1]..' ' or '○ ','accent').add(label,'heading')
      end
      rows[#rows+1]=b.done()
    end
  else
    local kind = layout_of(m,LAYOUTS[u.layout],width,height)
    local board,side = kind=='board',kind=='side'
    m.lanes=board
    u.compare=ui.scopes[m.view] and width>=101 and height>=17 and not board or false
    local legend = u.compare and LEGEND[m.view] or nil
    local stamp = m.view..'\0'..(m.at or '')..'\0'..tostring(u.compare)
    if u.stamp~=stamp then u.stamp,u.grow = stamp,u.tick+4 end
    local list_label = ui.view_name(m)=='work' and 'WORK' or 'LIST'
    if board then
      local available = body-1
      local board_rows = math.max(4,math.floor(available*0.6))
      local detail_rows = available-board_rows
      local page
      for _,row in ipairs(board_pane(m,u,width,board_rows,measure,#rows+1)) do rows[#rows+1]=row end
      page=m.page
      rows[#rows+1]=pane_title('DETAILS',m.reader,width,measure,details_hint(m))
      local details,total = detail_pane(m,u,width,detail_rows,measure)
      for _,row in ipairs(details) do rows[#rows+1]=row end
      m.page=math.max(1,m.reader and detail_rows or page)
      if m.reader and total>detail_rows then progress=(m.scroll+detail_rows)..'/'..total end
    elseif side then
      local left = u.compare and math.max(72,math.min(100,math.floor(width*0.56))) or
        math.max(38,math.min(72,math.floor(width*0.44)))
      local right = width-left-1
      local page = body-1
      local list = list_pane(m,u,left,page,measure,#rows+2)
      local details,total = detail_pane(m,u,right,page,measure)
      local head = pane_title(list_label,not m.reader,left,measure,legend)
      head[#head+1]={text='┬',style='rule_off'}
      for _,span in ipairs(pane_title('DETAILS',m.reader,right,measure,details_hint(m))) do head[#head+1]=span end
      u.hits[#u.hits+1]={y=#rows+1,x1=left+2,x2=width,keys={'Tab'}}
      rows[#rows+1]=head
      for n=1,page do
        local row = list[n]
        row[#row+1]={text='│',style='rule_off'}
        for _,span in ipairs(details[n]) do row[#row+1]=span end
        if not m.reader then u.hits[#u.hits+1]={y=#rows+1,x1=left+2,x2=width,keys={'Tab'}} end
        rows[#rows+1]=row
      end
      m.page=math.max(1,page)
      if m.reader and total>page then progress=(m.scroll+page)..'/'..total end
    else
      local available = body-2
      local list_rows = math.max(1,math.min(#(m.display or {}),math.floor(available*0.45+0.5)))
      local detail_rows = available-list_rows
      rows[#rows+1]=pane_title(list_label,not m.reader,width,measure,legend)
      for _,row in ipairs(list_pane(m,u,width,list_rows,measure,#rows+1)) do rows[#rows+1]=row end
      rows[#rows+1]=pane_title('DETAILS',m.reader,width,measure,details_hint(m))
      local details,total = detail_pane(m,u,width,detail_rows,measure)
      for _,row in ipairs(details) do rows[#rows+1]=row end
      m.page=math.max(1,m.reader and detail_rows or list_rows)
      if m.reader and total>detail_rows then progress=(m.scroll+detail_rows)..'/'..total end
    end
  end
  rows[#rows+1]=footer_row(m,u,width,measure,progress)
  if u.palette or m.mode=='pick' then
    float(rows,palette_rows(m,u,math.min(width-8,88),measure,height-2),width,height,measure)
  end
  return rows
end
return U
end
