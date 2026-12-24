-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2026 Unravel.tech, Vedang Manerikar
-- Contracts of the presentation layer. No Rex process: the model comes from
-- core.reduce, as in the plugin, and the grid is checked span by span.
local core = dofile('src/assets/rex/cockpit_core.lua')
local ux = dofile('src/assets/rex/cockpit_ux.lua')(core)
local styles = ux.styles()
local function cells(s)
  local _,count = s:gsub('[^\128-\191]','')
  return count
end
local m,load
local function start(view)
  m,load = core.init({launch={view=view},host='local',session='s',width=cells})
end
local function result(fx,data,extra)
  local e = {type='result',ok=data~=nil,seq=fx.seq,data=data,at='12:00'}
  for k,v in pairs(extra or {}) do e[k]=v end
  return core.reduce(m,e)
end
-- Every frame must fill the grid exactly and use only declared styles.
local function grid(width,height)
  local rows = ux.rows(m,width,height)
  assert(#rows==height,'rows '..#rows..' for height '..height)
  local texts = {}
  for y,row in ipairs(rows) do
    local parts,n = {},0
    for _,span in ipairs(row) do
      assert(width<72 or height<12 or styles[span.style],'unknown style '..tostring(span.style))
      parts[#parts+1]=span.text
      n=n+cells(span.text)
    end
    assert(n<=width,'row '..y..' has '..n..' cells for width '..width)
    texts[y]=table.concat(parts)
  end
  return table.concat(texts,'\n'),rows,texts
end
local function styled(rows,name)
  for _,row in ipairs(rows) do
    for _,span in ipairs(row) do if span.style==name then return span.text end end
  end
end
local function key(k,text)
  local handled,replay,row = ux.key(m,k,text)
  if not handled then return core.reduce(m,{key=k,text=text}) end
  local fx
  for _,name in ipairs(replay or {}) do fx=core.reduce(m,type(name)=='table' and name or {key=name}) end
  if row then fx=core.select(m,row) end
  return fx,true
end

local function worker(name,task,state,age)
  return {name=name,task_id=task,role='worker',agent='pi',backend='rex',live='running',progress_age=age,
    attention_state=state,host_id='local',session_id='s',window_id='w',block_id=name,suspect=''}
end
local function overview(failed)
  local tasks = {}
  for n=1,14 do
    tasks[n]={id='t'..n,title='Task '..n..(n==3 and ' \27[31mred\27[0m' or ''),project=n%2==0 and 'atlas' or 'quill',
      groups={n<=2 and 'needs-you' or n<=4 and 'needs-review' or n<=9 and 'active' or 'ready'},status='open'}
  end
  return {tasks=tasks,workers={worker('alpha','t5','working',120),
      worker('beta','t6',failed and 'failed' or 'working',600),worker('gamma','t1','needs_you',30)},
    health={manager='running',running=3,deputies=4,unknown=0},coordinators={},
    projects={{project='atlas',title='Atlas',unread=2,decisions=1,needs_you=1}}}
end

-- Work: tabs, group control, telemetry cards, pills and the live pulse.
start('work')
assert(grid(120,30):find('Loading...'))
result(load,overview())
-- A wide Work pane opens as the Kanban board. No key or setting selects it.
local screen,rows,texts = grid(140,30)
assert(m.ux.layout==1 and m.lanes and texts[2]:find('z auto') and texts[5]:find('NEEDS YOU 2') and
  texts[5]:find('IN REVIEW 2') and texts[5]:find('WORKING 2') and texts[5]:find('QUEUE 8') and
  not texts[5]:find('ATTENTION') and not screen:find(' WORK ') and screen:find(' DETAILS '))
assert(texts[6]:find('^▌ Task 1') and styled({rows[6]},'bold/hot') and texts[30]:find('h/l lane  Tab detail'))
-- The board needs 120 columns and 24 rows. A smaller pane keeps the list.
for _,size in ipairs({{120,24,true},{119,30,false},{140,23,false},{100,30,false}}) do
  local small = grid(size[1],size[2])
  assert(m.lanes==size[3] and (small:find(' WORK ')==nil)==size[3] and (small:find('h/l lane')~=nil)==size[3])
end
grid(140,30)
-- Left and Right select a card in the next lane that has cards. The empty
-- Attention lane is skipped. The row in the lane stays, or the last card.
local function at(id) return m.list[m.pos].id==id and not m.reader and m.mode=='list' end
assert(select(2,key('Right')) and at('t3'),'Right skips the empty lane')
key('j'); assert(at('t4'))
key('Right'); assert(at('t6'))
key('l'); assert(at('t8'))
key('Right'); assert(at('t8'),'Right stays at the last lane')
key('l'); assert(at('t8'))
key('>'); assert(at('t14'))
key('Left'); assert(at('t6'),'a shorter lane selects its last card')
key('h'); assert(at('t4'))
key('Left'); assert(at('t2'),'Left skips the empty lane')
key('Left'); assert(at('t2'),'Left stays at the first lane')
key('h'); assert(at('t2') and m.view=='tasks')
screen = grid(140,30)
assert(screen:find(' DETAILS ') and screen:find('atlas · Task 2') and styled(select(2,grid(140,30)),'pane_off')==' DETAILS ')
-- Tab still moves focus to the details and back. In the details, Left
-- returns to the board and selects no other card.
key('Tab')
screen,rows,texts = grid(140,30)
assert(m.reader and styled(rows,'pane_on')==' DETAILS ' and texts[30]:find('Tab board') and not texts[30]:find('h/l lane'))
key('Shift+Tab'); assert(at('t2'))
key('Tab'); key('Left'); assert(at('t2'))
key('Tab'); key('Right'); assert(m.reader and m.list[m.pos].id=='t2')
key('Tab'); assert(at('t2'))
-- The up and down keys work as before.
key('k'); assert(at('t1'))
-- The key sheet names the lane keys while the board shows.
key('?')
screen = grid(140,30)
assert(screen:find('Tab/Shift%+Tab board/details │ h/Left previous lane │ l/Right next lane │ Backspace back') and
  not screen:find('l/Right forward'))
key('q')
-- A filter keeps the lanes of the rows that match.
key('/'); key('k'); key('8','8'); key('Enter')
grid(140,30)
assert(at('t8') and m.lanes)
key('Left'); key('Right'); assert(at('t8'),'one lane has no neighbor')
key('/'); key('/')
grid(140,30)
assert(at('t1'))
-- z shows the list beside the details, then above them, then the board
-- again. No press leaves the frame as it is.
local function frame() return (grid(140,30)) end
local kanban = frame()
assert(select(2,key('z')) and m.ux.layout==3)
local side = frame()
assert(not m.lanes and side~=kanban and side:find(' WORK ─') and side:find('┬ DETAILS ') and side:find('z side'))
-- Away from the board, Left and Right keep their list meaning.
key('Right'); assert(m.reader and m.pos==1)
key('Left'); assert(at('t1'))
key('l'); assert(m.reader); key('h'); assert(at('t1'))
key('?')
assert(frame():find('l/Right forward │ h/Left/Backspace back') and not frame():find('lane'))
key('q')
key('z')
local stacked = frame()
assert(m.ux.layout==4 and not m.lanes and stacked~=side and stacked~=kanban and stacked:find('z stacked') and
  not stacked:find('┬'))
key('Right'); assert(m.reader); key('Left'); assert(at('t1'))
key('z')
-- The lane keys follow the layout at once, before the next frame.
assert(m.ux.layout==1 and select(2,key('Right')) and at('t3'))
key('Left')
assert(frame()==kanban and m.lanes)
-- A pane too small for auto can still pin the board with z.
grid(100,30)
key('z')
assert(m.ux.layout==2 and grid(100,30):find('z board') and m.lanes)
key('Right'); assert(at('t3'))
key('<')
key('z'); assert(m.ux.layout==3 and grid(100,30):find('┬ DETAILS ') and not m.lanes)
key('z'); assert(m.ux.layout==1 and not grid(100,30):find('┬') and not m.lanes)
-- The rest of this section reads the list, so it pins the side layout.
grid(140,30)
key('z')
screen,rows,texts = grid(140,30)
assert(m.ux.layout==3 and texts[1]:find('JEEVES') and texts[1]:find('2 Work  2 ') and texts[1]:find('live 12:00'))
assert(styled(rows,'tab_on')=='Work ' and styled(rows,'badge')==' 1 ' and texts[1]:find('1 Reports  1 '))
assert(texts[2]:find('All 14') and texts[2]:find('Needs you 2') and texts[2]:find('Running 3') and
  texts[2]:find('In review 2') and styled(rows,'chip_on')==' All 14 ')
assert(texts[3]:find('▌ MANAGER RUNNING') and texts[3]:find('▌ NEEDS YOU') and texts[3]:find('IN REVIEW'))
assert(texts[4]:find('3/4 ▰') and styled(rows,'card_need'):find('NEEDS YOU'))
assert(texts[5]:find(' WORK ') and texts[5]:find(' DETAILS ') and styled(rows,'pane_on')==' WORK ')
-- The comparison column of the core stays. The badge takes the row's tone.
assert(texts[5]:find('Queue rank / min since progress') and texts[6]:find('●') and texts[6]:find('⚙ gamma') and
  texts[6]:find('Q0 NEEDS YOU%s+0m ········') and texts[6]:find('│') and styled(rows,'need/hot')==' Q0 NEEDS YOU    ')
assert(screen:find('Task 6[^\n]+Q5 WORKING%s+10m ████████') and screen:find('Task 5[^\n]+Q5 WORKING%s+2m ██······') and
  screen:find('Task 2[^\n]+Q1 NEEDS YOU%s+no worker') and styled(rows,'run')==' Q5 WORKING      ')
-- Below the comparison size, the state is a pill at the start of the row.
local narrow = grid(100,30)
assert(narrow:find(' NEEDS YOU  ● quill  Task 1') and not narrow:find('Q0 NEEDS YOU') and narrow:find('  REVIEW  '))
screen,rows,texts = grid(140,30)
assert(screen:find('Task 3 red') and not screen:find('\27'),'control sequences reach the grid')
-- A new selection flashes, including the first one after a load.
assert(styled(rows,'need/hot') and styled(rows,'run') and styled(rows,'review') and styled(rows,'ready'))
assert(texts[30]:find('q quit%s*$') and styled({rows[30]},'accent')=='n/p')
-- Each poll adds one sample. The failed card lights up when a worker fails.
assert(#m.ux.history[2]==1 and styled(rows,'card_idle'):find('FAILED'))
result(core.reduce(m,{type='poll'}),overview(true))
_,rows = grid(140,30)
assert(#m.ux.history[2]==2 and m.ux.history[2][2]==1 and styled(rows,'card_fail'):find('FAILED'))
assert(styled(rows,'fail')==' Q3 FAILED       ')
-- A narrow grid uses one telemetry strip. A tiny grid is the plain core view.
_,_,texts = grid(90,24)
assert(texts[3]:find('Manager') and texts[3]:find('Deputies') and texts[3]:find('needs you') and
  texts[1]:find('3 Local ') and not texts[1]:find('Local Changes'))
local plain = core.rows(m,60,10)
local small = ux.rows(m,60,10)
assert(#small==#plain and small[1][1].text==plain[1][1].text and small[1][1].style=='heading')
-- The plain view has no palette, so its keys must reach the core.
assert(not ux.key(m,':') and not ux.key(m,'z'))

-- Motion: the timer redraws for a selection flash, then only for the pulse.
grid(140,30)
key('j')
_,rows = grid(140,30)
assert(styled(rows,'need/hot') and m.pos==2)
for _=1,3 do assert(ux.tick(m)) end
local quiet = 0
for _=1,8 do if not ux.tick(m) then quiet=quiet+1 end end
assert(quiet==6,'a live worker pulses on every fourth tick')
screen,rows = grid(140,30)
assert(styled(rows,'need/sel') and not styled(rows,'need/hot'))
-- With a timer, bars grow in after each refresh and then stay full.
result(core.reduce(m,{type='poll'}),overview(true))
m.at='12:01'
assert(grid(140,30):find('Task 6[^\n]+10m ········'))
ux.tick(m); ux.tick(m)
assert(grid(140,30):find('Task 6[^\n]+10m ████····'))
ux.tick(m); ux.tick(m); ux.tick(m)
assert(grid(140,30):find('Task 6[^\n]+10m ████████'))
m.pending,m.progress = 'load','Refreshing work...'
_,rows,texts = grid(140,30)
assert(ux.tick(m) and texts[1]:find('syncing') and texts[2]:find('Refreshing work...') and styled(rows,'busy'))
m.pending,m.progress = nil,nil

-- Layouts: stacked puts details below, the board groups by state.
assert(m.ux.layout==3 and select(2,key('z')) and m.ux.layout==4)
_,rows,texts = grid(140,30)
assert(texts[5]:find(' WORK ') and not texts[5]:find('DETAILS') and screen:find('DETAILS'))
key('z')
screen,rows,texts = grid(150,34)
assert(m.ux.layout==1 and texts[2]:find('z auto') and texts[5]:find('NEEDS YOU 2') and texts[5]:find('ATTENTION 1') and
  texts[5]:find('IN REVIEW 2') and texts[5]:find('WORKING 1') and texts[5]:find('QUEUE 8  %+3 more'))
assert(texts[6]:find('Task 1') and texts[7]:find('⚙ gamma') and screen:find(' DETAILS '))
-- The board has no mouse handling, so Rex keeps a drag for its own text selection.
assert(not ux.click and not m.ux.hits)
for n,x in ipairs(m.list) do if x.id=='t6' then core.select(m,n) end end
assert(m.list[m.pos].id=='t6')
-- The palette command and z share one cycle.
key(':'); for _,c in ipairs({'l','a','y','o','u','t'}) do key(c,c) end
assert(grid(150,34):find('Layout: cycle auto / board / side by side / stacked'))
key('Enter')
assert(m.ux.layout==3 and not m.ux.palette)
key('z'); key('z')
assert(m.ux.layout==1)

-- Command palette: fuzzy commands and rows, replayed as ordinary keys.
local score,at = ux.fuzzy('gw','Go to Work')
assert(score and at[1]==1 and at[2]==7 and not ux.fuzzy('xyz','Go to Work'))
assert(ux.fuzzy('ref','Refresh')>ux.fuzzy('ref','Reply to the fresh entry'))
assert(select(2,key(':')) and m.ux.palette)
screen,rows,texts = grid(120,30)
assert(texts[2]:find('Command palette') and texts[3]:find('›') and texts[3]:find('matches'))
for _,c in ipairs({'g','o','h','o'}) do key(c,c) end
assert(m.view=='tasks' and m.ux.palette.query=='goho','typing must not reach the board')
_,rows,texts = grid(120,30)
assert(texts[4]:find('▸ Go to Housekeeping') and styled(rows,'match/sel')=='Go' and texts[3]:find('1 match ') and styled(rows,'keycap')==' 4 ')
key('Backspace'); key('Backspace'); key('Backspace'); key('Backspace')
for _,c in ipairs({'t','a','s','k',' ','1','2'}) do key(c,c) end
assert(m.ux.palette.items[1].row and texts[4])
local fx = key('Enter')
assert(not m.ux.palette and m.list[m.pos].id=='t12' and fx==nil)
key('ctrl+k')
for _,c in ipairs({'l','o','c','a','l'}) do key(c,c) end
m.pending='task'
key('Enter')
assert(m.ux.palette and m.ux.palette.message:find('Busy') and m.view=='tasks')
m.pending=nil
fx = key('Enter')
assert(not m.ux.palette and m.view=='local-changes' and fx.type=='load' and fx.view=='local-changes')
key(':'); key('Escape')
assert(not m.ux.palette)

-- Project picker: / p opens a sheet over the board. Typing narrows the sheet,
-- Tab and the arrows choose, Enter applies the exact name, Esc cancels.
do
  local back = m
  start('work'); result(load,overview())
  local total = #m.list
  key('/'); key('p','p')
  screen,rows,texts = grid(120,30)
  assert(m.mode=='pick' and texts[2]:find('Filter by project') and texts[3]:find('2 matches'))
  assert(texts[4]:find('▸ atlas') and texts[4]:find('7 rows') and texts[5]:find('quill'))
  assert(screen:find('type to narrow') and screen:find('Enter apply') and #m.list==total)
  key('q','q')
  _,rows,texts = grid(120,30)
  assert(m.mode=='pick' and texts[3]:find('› q') and texts[3]:find('1 match ') and texts[4]:find('▸ quill') and
    styled(rows,'match/sel')=='q' and #m.list==total,'typing must narrow the sheet only')
  key('Backspace'); key('Down'); key('Tab')
  assert(m.picker.items[m.picker.choice].name=='quill')
  key('Shift+Tab'); assert(m.picker.items[m.picker.choice].name=='atlas')
  key('Down'); key('Up'); assert(m.picker.items[m.picker.choice].name=='atlas')
  key('Escape'); assert(m.mode=='list' and #m.filters==0 and #m.list==total)
  key('/'); key('p','p'); key('Down'); key('Enter')
  screen = grid(120,30)
  assert(m.mode=='list' and screen:find('[project: quill]',1,true))
  for _,x in ipairs(m.list) do assert(x.project=='quill') end
  -- The palette offers every project, also under an active project filter.
  key(':'); for _,c in ipairs({'a','t','l','a','s'}) do key(c,c) end
  assert(m.ux.palette.items[1].label=='Filter project: atlas')
  key('Enter')
  for _,x in ipairs(m.list) do assert(x.project=='atlas') end
  assert(#m.filters==1 and #m.list>0)
  -- A narrow split draws the same sheet as plain rows.
  key('/'); key('p','p')
  screen = grid(60,10)
  assert(screen:find('Project: _  (2 matches)',1,true) and screen:find('> atlas (',1,true))
  key('Escape')
  m = back
end

-- Local changes and housekeeping rows. Confirmation stays in the core.
result(fx,{['local-changes']={
  {repo='/r/atlas',path='/r/atlas',vcs='jj',ahead_count=3,commits={{id='a1',subject='Ship it'}},error='',remote=true,
    push={remote='origin',url='/remotes/demo.git',bookmark='main',ref='refs/heads/main',commit=('c'):rep(40),local_commit=('b'):rep(40),remote_commit=('a'):rep(40),head='@-',move=true,count=3,reason=''}},
  {repo='/r/quill',path='/r/quill',vcs='git',ahead_count=1,commits={{id='b1',subject='Fix it'}},error='',remote=false,
    push={remote='',bookmark='',commit='',move=false,count=0,reason='No remote. Press o to add one.'}}}})
if m.pending then result({seq=m.seq},{},{summary='file | 1 +'}) end
screen,rows,texts = grid(100,20)
assert(texts[4]:find('atlas') and texts[4]:find('▮▮▮ %+3') and texts[4]:find('Ship it') and
  texts[5]:find('no remote') and texts[1]:find('3 Local Changes  2 '))
grid(120,20)
for _=1,5 do ux.tick(m) end
screen,rows,texts = grid(120,20)
assert(texts[3]:find('Unpushed commits') and texts[4]:find('Ship it[^\n]+UNPUSHED%s+3 ████████') and
  texts[5]:find('no remote[^\n]+UNPUSHED%s+1 ███·····') and not screen:find('▮') and styled(rows,'need/sel')==' UNPUSHED        ')
fx = key('4')
result(fx,{housekeeping={
  {kind='tab',summary='Done',status='idle',path='',id='tab:1',safe_actions={'close-tab'},reason=''},
  {kind='workspace',summary='x',status='dirty',path='/w/x',id='/w/x',repository='/r',safe_actions={},
    reason='uncommitted edits'}}})
core.reduce(m,{key='a'})
screen,rows,texts = grid(100,20)
assert(texts[4]:find('TAB') and texts[4]:find('idle') and texts[4]:find('x close tab') and
  texts[5]:find('WORKSPACE') and texts[5]:find('dirty'))
screen,rows,texts = grid(120,20)
assert(texts[3]:find('Status / cleanup review') and texts[4]:find('TAB%s+Done%s+IDLE%s+x review') and
  texts[5]:find('WORKSPACE%s+x%s+DIRTY%s+no safe action') and not screen:find('x close tab'))
key('x')
screen,rows,texts = grid(120,20)
assert(m.mode=='confirm' and texts[2]:find('Confirm') and screen:find('Close this tab: Done%?') and
  screen:find('y confirm') and m.visible)
grid(72,12)
assert(m.visible)
key('n')
assert(m.mode=='list')
-- A notice is the last row, verbatim, as a toast.
key('j'); key('m')
screen,rows,texts = grid(120,20)
assert(texts[20]:find('Protected: uncommitted edits') and styled({rows[20]},'toast_hot'))
for _=1,6 do ux.tick(m) end
_,rows = grid(120,20)
assert(styled({rows[20]},'toast') and not styled({rows[20]},'toast_hot'))

-- Projects: aligned pills, an empty state, and help inside a frame.
start('reports')
result(load,{projects={{project='atlas',title='Atlas search',unread=4,decisions=1,needs_you=2,news='Index **done**'},
  {project='quill',unread=1,decisions=0,needs_you=0}}})
screen,rows,texts = grid(120,20)
assert(texts[3]:find('Unread reports') and texts[4]:find('Atlas search atlas%s+! 2%s+◆ 1%s+Index done%s+NEEDS YOU%s+4 ████████') and
  texts[5]:find('quill%s+UNREAD%s+1 ██······') and not screen:find('● 4'))
screen,rows,texts = grid(100,20)
assert(texts[4]:find('Atlas search atlas%s+! 2%s+● 4%s+◆ 1%s+Index done') and texts[5]:find('quill%s+● 1 '))
assert(cells(texts[4]:sub(1,texts[4]:find('! 2')))==cells(texts[5]:sub(1,texts[5]:find('● 1'))),'pills start in one column')
assert(texts[1]:find('1 Reports  2 ') and styled(rows,'badge')==' 2 ')
key(':'); key('q','quill'); key('Enter')
assert(grid(100,20):find('1/2 [project: quill]',1,true))
key('/'); key('k'); key('z','z'); key('z','z')
screen,rows,texts = grid(100,20)
assert(screen:find('No rows match zz') and texts[2]:find('0/2 [project: quill] [keyword: zz_',1,true) and m.ux.layout==1)
key('Escape')
assert(grid(48,10):find('[project: quill]',1,true))
key('/'); key('/')
key('?')
screen,rows,texts = grid(120,20)
assert(texts[2]:find('╭─ Help') and screen:find('Jeeves cockpit / Projects') and texts[20]:find('╰─ : command palette'))
key('q')
assert(m.mode=='list')
for _,size in ipairs({{72,12},{80,24},{100,20},{120,30},{160,50},{220,60}}) do
  for _,k in ipairs({'z','z','z','z',':','Escape'}) do key(k); grid(size[1],size[2]) end
end

-- Palette: every color is a light and dark pair, and a fixed theme is one
-- plain color. A filled label keeps readable contrast in both themes.
do
  local function luminance(hex)
    local sum,weights = 0,{0.2126,0.7152,0.0722}
    local n = 0
    for part in hex:gmatch('%x%x') do
      n=n+1
      local c = tonumber(part,16)/255
      sum=sum+weights[n]*(c<=0.03928 and c/12.92 or ((c+0.055)/1.055)^2.4)
    end
    return sum
  end
  local function contrast(a,b)
    local x,y = luminance(a),luminance(b)
    return (math.max(x,y)+0.05)/(math.min(x,y)+0.05)
  end
  local light,dark = ux.styles('light'),ux.styles('dark')
  local decoration = {tab_key=true,tab_key_on=true,card_faint=true,faint=true,track=true,rule_off=true,
    box=true,divider=true,pulse2=true,pulse3=true,pulse4=true}
  local paper = {light='#ffffff',dark='#0a0f1b'}
  local count = 0
  for name,spec in pairs(styles) do
    count=count+1
    for _,field in ipairs({'fg','bg'}) do
      local pair = spec[field]
      if pair then
        assert(pair.light:match('^#%x%x%x%x%x%x$') and pair.dark:match('^#%x%x%x%x%x%x$'),name)
        assert(light[name][field]==pair.light and dark[name][field]==pair.dark,name)
      else assert(light[name][field]==nil and dark[name][field]==nil,name) end
    end
    assert(spec.bold==light[name].bold and spec.underline==dark[name].underline)
    -- A label is body text. A row fill is a short highlight, so it needs
    -- the lower contrast of a large mark. The flash lasts three frames.
    local base,fill = name:match('^([^/]+)(.*)$')
    if spec.fg and not decoration[base] and fill~='/hot' then
      for _,theme in ipairs({'light','dark'}) do
        local ratio = contrast(spec.fg[theme],spec.bg and spec.bg[theme] or paper[theme])
        assert(ratio>=(fill=='' and 4.5 or 3),theme..' contrast of '..name..' is '..ratio)
      end
    end
  end
  assert(count>300 and styles.text.fg==nil and styles['text/card'].bg and styles['need_fg/card'].bg)
end

-- Cards, the Details header, the floating sheet and the key sheet.
do
  start('work')
  local data = overview()
  data.tasks[1].title='A long task title that must wrap inside the details pane without any clipped word at all'
  result(load,data)
  m.data.tasks[1].task={title=data.tasks[1].title,description='Body',comments={
    {text='NEEDS YOU: pick one'},{text='Launch receipt (attempt 2, Pi): worker=gamma'}}}
  screen,rows,texts = grid(140,30)
  -- Each card starts with a bar in its tone. A zero sample is a faint baseline.
  assert(texts[3]:find('▌ MANAGER RUNNING') and texts[4]:find('▌ 2 ▁') and styled({rows[4]},'card_faint'):find('▁') and
    styled({rows[4]},'card_need')=='▌' and styled({rows[4]},'pulse1/card')==' ●')
  assert(grid(220,30):find('▌ FLEET · manager running'))
  -- The details sit beside the list in the side layout.
  key('z')
  screen,rows,texts = grid(140,30)
  -- The header names the project and the task, then the state on one line.
  local detail = {}
  for y=6,12 do detail[#detail+1]=texts[y]:match('│(.*)$') end
  assert(detail[1]:find('^ quill · A long task title') and detail[2]:find('^ %S') and not detail[1]:find('t1'))
  assert(detail[3]:find('^  NEEDS YOU  t1  ⚙ gamma  Q0 · 0m since progress'))
  assert(detail[4]:find('Live tab ready: Enter to jump · r to reply · S to stop') and styled({rows[9]},'key')==' Enter')
  local stop = ux.search(m,'Stop worker')[1]
  assert(stop.label=='Stop worker: marked rows or current row' and stop.item.keys[1]=='S')
  assert(detail[6]:find('^%s*$') and detail[7]:find('^ What is needed') and screen:find('NEEDS YOU: pick one') and
    not screen:find('Launch receipt'))
  key('i')
  assert(grid(140,30):find('Technical details · i to return'))
  key('i')
  -- The board draws a card as two filled rows.
  key('z'); key('z')
  _,rows,texts = grid(150,34)
  assert(texts[6]:find('^▌ A long task') and texts[7]:find('^▌ ● quill ⚙ gamma') and styled({rows[6]},'bold/sel') and
    styled({rows[9]},'need_fg/card')=='▌' and styled({rows[9]},'bold/card'))
  key('z')
  -- A sheet floats over a faint board. The frame keeps its right edge.
  key(':'); for _,c in ipairs({'t','a','s','k'}) do key(c,c) end
  screen,rows,texts = grid(140,30)
  assert(texts[2]:find('^ Work  1/14') and texts[2]:find('╭─ Command palette ──',1,true) and texts[2]:find('─╮  ',1,true) and rows[2][1].style=='faint' and
    texts[6]:find('quill.*│ .*│'))
  for _,span in ipairs(rows[20]) do assert(span.style=='faint') end
  for y=3,10 do
    local inside = texts[y]:match('│ (.*) │')
    assert(inside and cells(inside)==84,'sheet row '..y)
  end
  assert(texts[4]:find('A long task title.* go  │') and rows[1][1].style=='brand' and styled({rows[30]},'accent'))
  key('Escape')
  key('?')
  _,rows,texts = grid(120,34)
  local line
  for y,text in ipairs(texts) do if text:find('a mark eligible') then line=y end end
  assert(texts[line]:find('%* a mark eligible │ %* ! clear │ Esc cancel prefix') and styled({rows[line]},'key')=='* a')
  key('q')
end
-- C opens the Copy sheet in a frame. The pane title and the footer name the key.
do
  local long = {'Run `jeeves read atlas --all` first.','```','make test','```','See https://example.org/guide'}
  for n=1,40 do long[#long+1]='line '..n end
  local one = overview()
  one.tasks = {{id='t1',title='Task 1',project='atlas',groups={'needs-you'},status='open',
    task={id='t1',title='Task 1',description=table.concat(long,'\n'),comments={}}}}
  one.workers = {}
  -- Board, side by side and stacked: each layout names the keys and frames the sheet.
  -- The side layout is a choice: z selects it after the board on this short pane.
  for _,size in ipairs({{140,30,'board',0},{132,20,'side',2},{132,20,'stacked',0},{100,20,'stacked',0}}) do
    start('work'); result(load,one)
    if m.pending then core.reduce(m,{type='result',ok=false,seq=m.seq}); m.notice='' end
    local screen,rows,texts = grid(size[1],size[2])
    for _=1,size[4] do key('z') end
    screen,rows,texts = grid(size[1],size[2])
    assert(m.lanes==(size[3]=='board') and (screen:find('┬ DETAILS ',1,true)~=nil)==(size[3]=='side'),size[3])
    assert(screen:find(' DETAILS ─[^\n]- C copy ─') and texts[size[2]]:find('C copy') and not screen:find('n/p scroll'),size[3])
    -- One row: n and p scroll the details and the focus stays on the list.
    local function top() grid(size[1],size[2]); return m.scroll end
    key('n'); key('n'); key('n'); assert(top()==3 and not m.reader and m.pos==1,size[3])
    key('p'); assert(top()==2 and not m.reader,size[3])
    key('<'); assert(top()==0)
    key('Tab')
    screen = grid(size[1],size[2])
    assert(m.reader and screen:find(' DETAILS ─[^\n]- n/p scroll  C copy ─'),size[3])
    key('n'); key('n'); key('p'); assert(top()==1 and m.reader,size[3])
    -- The sheet is the one thing in the frame. Every row of it fits the box.
    assert(not key('C') and m.mode=='copy')
    screen,rows,texts = grid(size[1],size[2])
    assert(texts[2]:find('^╭─ Copy ─') and texts[size[2]]:find('^╰─') and styled(rows,'box_title')=='╭─ Copy ',size[3])
    assert(screen:find('│ Copy 1/5  Enter or 1-9 copy  C all details  Esc cancel',1,true) and
      screen:find('│ > 1 command: jeeves read atlas --all',1,true) and styled(rows,'selected'):find('^> 1 command') and
      screen:find('│   2 command: make test',1,true) and screen:find('│   3 link: https://example.org/guide',1,true) and
      screen:find('│   4 ID: t1',1,true) and screen:find('│   5 details: # Task 1',1,true),screen)
    -- The palette and the layout key wait for the sheet to close.
    assert(not ux.key(m,':') and not ux.key(m,'z') and m.mode=='copy')
    key('n')
    local fx = key('Enter')
    assert(fx.type=='copy' and fx.text=='make test' and m.mode=='list' and m.reader and m.scroll==1,size[3])
    result(fx,{})
    screen,rows,texts = grid(size[1],size[2])
    assert(texts[size[2]]:find('● Copied command to clipboard.',1,true) and styled({rows[size[2]]},'toast_hot') or
      styled({rows[size[2]]},'toast'),size[3])
    key('Shift+Tab')
  end
  -- The command palette lists the copy command with its key and replays it.
  key(':'); for _,c in ipairs({'c','o','p','y'}) do key(c,c) end
  local screen = grid(100,20)
  assert(screen:find('Copy a command, a link or the details',1,true) and screen:find(' C ',1,true))
  local fx,handled = key('Enter')
  assert(handled and m.mode=='copy' and not m.ux.palette)
  key('Escape'); assert(m.mode=='list')
  -- A narrow or short split keeps the plain layout of the core, with the same sheet.
  key('C')
  local plain = core.rows(m,60,10)
  assert(plain[2][1].text:find('^Copy 1/5') and plain[3][1].text:find('^> 1 command: jeeves read atlas') and
    plain[3][1].style=='selected')
  for y,row in ipairs(ux.rows(m,60,10)) do assert(row[1].text==plain[y][1].text) end
  fx = key('C'); assert(fx.type=='copy' and fx.text:find('^# Task 1')); result(fx,{})
end
-- Every board opens with the list above the details, also on a wide pane.
-- The details then take the full width, so a drag over them selects no list
-- text. z offers side by side, and no press leaves the frame as it is.
do
  local entry = {project='atlas',id='a',revision='one',kind='progress',section='unread',text='# Note\nBody text'}
  local boards = {
    {'reports',{projects={{project='atlas',title='Atlas',unread=1,decisions=0,needs_you=0}}},'LIST'},
    {'unread',{projects={{project='atlas',title='Atlas',unread=1}},decisions={entry}},'LIST'},
    {'local-changes',{['local-changes']={{repo='/tmp/demo',path='/tmp/demo',vcs='git',ahead_count=1,remote=true,error='',
      commits={{id='abcdef01',subject='Ship it'}},push={remote='origin',bookmark='main',count=1,reason=''}}}},'LIST'},
    {'housekeeping',{housekeeping={{kind='tab',summary='Done',status='idle',path='',id='tab:1',session='s',
      program='zsh',safe_actions={'close-tab'}}}},'LIST'},
    {'work',overview(),'WORK'},
  }
  local function settle()
    if m.pending then core.reduce(m,{type='result',ok=false,seq=m.seq}) end
    m.notice=''
  end
  for _,board in ipairs(boards) do
    if board[1]=='unread' then
      m,load = core.init({launch={view='reports',command='unread',decisions=true},host='local',session='s',width=cells})
    else start(board[1]) end
    result(load,board[2]); settle()
    -- Work needs 24 rows for the Kanban board. A shorter pane shows the list on every board.
    for _,size in ipairs({{100,20},{140,20},{240,20},{240,23}}) do
      local screen,_,texts = grid(size[1],size[2])
      local list,details
      for y,text in ipairs(texts) do
        if text:find('^ '..board[3]..' ─') then list=y end
        if text:find('^ DETAILS ─') then details=y end
      end
      assert(m.ux.layout==1 and screen:find('z auto') and not screen:find('┬') and not m.lanes and
        list and details and list<details,board[1]..' '..size[1]..'x'..size[2]..'\n'..screen)
      -- Each details row starts at the left edge and has no list column beside it.
      assert(not texts[details+1]:find('│ ') and cells(texts[details])==size[1],board[1])
    end
    -- z: side by side, then auto again. Work also offers its board first.
    local seen = {[grid(240,20)]='auto'}
    local names = {}
    for press=1,4 do
      local _,handled = key('z')
      local screen = grid(240,20)
      local name = screen:match('z (%a+) ')
      if m.ux.layout==1 then
        assert(seen[screen]=='auto' and press==(board[1]=='work' and 3 or 2),board[1]..' returns to auto')
        break
      end
      assert(handled and not seen[screen],board[1]..' press '..press..' changes the frame')
      seen[screen],names[#names+1] = name,name
      assert((screen:find('┬ DETAILS ',1,true)~=nil)==(name=='side') and m.lanes==(name=='board'),board[1]..' '..name)
    end
    assert(table.concat(names,' ')==(board[1]=='work' and 'board side' or 'side'),board[1]..': '..table.concat(names,' '))
  end
  -- A tall and wide Work pane opens as the Kanban board, which also sits above the full-width details.
  start('work'); result(load,overview()); settle()
  local screen,_,texts = grid(240,40)
  local details
  for y,text in ipairs(texts) do if text:find('^ DETAILS ─') then details=y end end
  assert(m.lanes and m.ux.layout==1 and not screen:find('┬') and details and cells(texts[details])==240)
  local names = {}
  for _=1,3 do key('z'); names[#names+1]=grid(240,40):match('z (%a+) ') end
  assert(table.concat(names,' ')=='side stacked auto' and m.lanes)
end
