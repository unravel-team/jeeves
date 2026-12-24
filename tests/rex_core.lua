-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2026 Unravel.tech, Vedang Manerikar
local core = dofile('src/assets/rex/cockpit_core.lua')
local question = {project='demo',id='a',revision='one',kind='decisions',section='unread',
  text='# Question\n> \27[31mred\27[0m\27]52;c;hidden\7\n'..string.rep('界',80)}
local function snapshot(x)
  return {projects={{project='demo',unread=1}},reports={},decisions={x},tasks={},workers={},research={}}
end
local opts = {launch={view='reports',command='unread',decisions=true},host='local',session='s',home='/home/demo',exe='/bin/jeeves'}
local m,load = core.init(opts)
local function result(fx,data)
  return core.reduce(m,{type='result',ok=data~=nil,seq=fx.seq,data=data,at='12:00'})
end
local function key(k) return core.reduce(m,{key=k}) end
local function cells(s)
  local _,count=s:gsub('[^\128-\191]','')
  local _,wide=s:gsub('界','')
  return count+wide
end
local function grid(width,height)
  local rows = core.rows(m,width,height or 10)
  local texts = {}
  for _,row in ipairs(rows) do
    local parts = {}
    for _,span in ipairs(row) do parts[#parts+1]=span.text end
    local line = table.concat(parts)
    assert(cells(line)<=width)
    texts[#texts+1] = line
  end
  return table.concat(texts,'\n'),rows
end
assert(grid(80):find('Loading...') and not grid(80):find('STALE'))
local realistic = snapshot()
local function note(n,project)
  return {project=project or 'demo',kind='progress',id=tostring(n),revision='rev',section='unread',
    text='- **2026-12-22** **Shipped X** (details) café '..n..'\n  ### What shipped\n  #2066 merged\n'..
      '  __See__ `notes` [here](url)\n  '..string.rep('alpha bravo ',26)..'\n  > A quote'}
end
local ask = note(1)
ask.needs_you=true
local other = note(2,'other')
other.kind='decisions'
realistic.decisions={ask,other,question}
result(load,realistic)
for _,width in ipairs({80,120}) do
  local screen = grid(width,40)
  assert(screen:find('Needs You %(1%)') < screen:find('Decision notes'))
  assert(screen:find('  other') and screen:find('  demo') and not screen:find('%*%*'))
end
for _,width in ipairs({60,80,100,120}) do
  local page=grid(width)
  assert(page:match('q quit%s*$') and page:find('m mark') and page:find('x read'))
end
local screen,spans = grid(120,30)
assert(screen:find('Shipped X %(details%) café') and screen:find('See notes here %(url%)'))
local function stacked()
  for _,width in ipairs({60,80,100,120}) do
    local _,rows=grid(width,24)
    local divider
    for i,row in ipairs(rows) do
      if row[1].text:match('^ List ─') then
        divider=i
        assert(cells(row[1].text)==width)
      end
    end
    assert(divider and divider>2 and divider<23 and rows[divider+1][1].style=='heading')
    key('Shift+Tab'); assert(grid(width,24):find(' Details ─'))
    key('Tab')
  end
end
stacked()
assert(screen:find('2026-12-22\nShipped X',1,true) and screen:find('What shipped\n#2066 merged'))
key('Enter')
local fresh=note(3,'other')
fresh.kind='decisions'
fresh.text='- **2026-12-23 Operator decision** **Shipped X**\n  __init__ src/**/*.lua `**literal**`\n'..
  '  foo__bar and baz__qux, x**2 + y**2 (**done**) __Next:__`go`\n    - nested\n      code'
key('Tab')
result(key('R'),{decisions={other,fresh}})
key('<')
local rendered,parts=grid(120,24)
assert(rendered:find('2026-12-23\nOperator decision Shipped X',1,true))
assert(rendered:find('__init__ src/**/*.lua **literal**',1,true))
assert(rendered:find('foo__bar and baz__qux, x**2 + y**2 (done) Next:go',1,true))
assert(rendered:find('    - nested\n    code',1,true))
m,load = core.init(opts)
result(load,snapshot(question))
local wide,rows = grid(90)
assert(wide:find('Decisions') and wide:find(' | ') and wide:find('red'))
assert(not wide:find('# Question'))
assert(rows[6][1].style=='heading' and rows[7][1].style=='quote' and not wide:find('\27') and not wide:find('hidden'))
assert(grid(89):find('red'))
key('Enter'); assert(grid(40):find('red')); key('Escape'); assert(grid(40):find('red'))
do
  local article=note(9)
  article.id,article.kind=question.id,question.kind
  article.text=[[## Read this
- **Strong** and *italic* with `literal`
* NEEDS YOU
1. NEEDS REVIEW or BLOCKED
---
> Operator: review [the report](https://example.org/report)
```lua
    **not bold** https://example.org/code
```
http://example.org/path. file:///work/a%20b.md https://example.org/report]]
  result(key('R'),snapshot(article))
  local rendered,styled=grid(60,40)
  local styles={}
  for _,row in ipairs(styled) do
    for _,span in ipairs(row) do styles[span.style]=(styles[span.style] or '')..span.text end
  end
  for style,word in pairs({heading='Read this',bold='Strong',italic='italic',code='literal',
      bullet='1.',attention='NEEDS REVIEW',blocked='BLOCKED',divider='---',quote='Operator:',link='the report'}) do
    assert(styles[style] and styles[style]:find(word,1,true),style..'\n'..rendered)
  end
  assert(styles.code:find('    **not bold**',1,true) and styles.attention:find('NEEDS YOU'))
  assert(styles.link:find('file:///work/a%20b.md',1,true) and rendered:find('L links'))
  key('L'); assert(grid(60):find('Link 1/3') and grid(60):find('https://example.org/report',1,true))
  key('Down'); assert(grid(60):find('http://example.org/path',1,true))
  key('Escape'); key('L'); key('G')
  local fx=key('Enter')
  assert(fx.type=='link' and fx.url=='file:///work/a%20b.md')
  result(fx,{})
  result(key('R'),snapshot(question))
  key('L'); assert(grid(60):find('No links'))
end
local function answer(fx,draft)
  assert(fx.type=='input')
  return core.reduce(m,{type='result',seq=fx.seq,ok=true,draft=draft})
end
assert(not answer(key('r'),nil))
assert(not answer(key('r'),'  \t '))
result(key('f'),{research={}}); assert(grid(80):find('Files')); result(key('q'),snapshot(question))
local move = key('x'); assert(move and move.argv[2]=='mark-read' and not key('m'))
local after = result(move,{}); result(after,snapshot())
assert(grid(80):find('All caught up') and grid(80):find('Marked read'))
assert(not core.rpc(m,'summary',{}).selected_id and not key('m'))
local a,b = key('2'),key('1')
result(b,snapshot()); result(a,snapshot())
result(key('D'),snapshot(question))
assert(core.rpc(m,'summary',{}).selected_id=='a')
for _,args in ipairs({{view='bogus'},{view='reports',id='a'},{view='tasks',project='other'},
  {view='decisions',send=true},{view='tasks',id=string.rep('a',257)}}) do assert(not core.rpc(m,'show',args)) end
assert(not core.rpc(m,'reply',{}) and not core.rpc(m,'refresh',{body='x'}))
result(key('R'),nil); assert(grid(60):find('STALE') and not key('m') and not key('y'))
assert(not core.rpc(m,'show',{view='decisions',id='a'}))
m,load = core.init(opts); result(load,snapshot(question))
local prompt = key('r')
assert(not core.rpc(m,'show',{view='reports'}) and not core.rpc(m,'refresh',{}))
local send = answer(prompt,'updated')
assert(send.stdin=='updated' and not key('s'))
core.reduce(m,{type='result',seq=send.seq,ok=false,conflict=true})
assert(grid(80):find('Report changed') and grid(80):find('updated') and not key('s'))
local newer = snapshot({project='demo',id='a',revision='two',kind='decisions',section='unread',text='Question'})
result(key('R'),newer); assert(grid(80):find('updated'))
local edit = key('r'); assert(edit.draft=='updated')
local retry = answer(edit,edit.draft); assert(retry.argv[8]=='two' and retry.stdin==send.stdin)
result(result(retry,{}),newer); assert(not key('s') and grid(80):find('Reply saved'))
result(answer(key('r'),'retain'),nil); result(key('R'),snapshot())
assert(grid(80):find('Entry missing') and grid(80):find('retain') and not key('s'))
key('Escape'); key('y')
local tasks = snapshot()
tasks.tasks={{id='issue',title='work',groups={'active'},owner='operator',assignee='worker',status='open'}}
result(key('2'),tasks)
for _,k in ipairs({'Enter','J'}) do
  assert(not key(k) and grid(80):find('No running worker'))
end
tasks.workers={{task_id='issue',name='alice',agent='agent',role='worker',live='running',backend='rex',host_id='wrong',session_id='s',window_id='w',block_id='b'}}
result(key('2'),tasks); key('w'); assert(not key('J'))
assert(grid(80):find('not on this Rex host'))
tasks.workers[1].host_id='local'
tasks.workers[1].session_id='other'
result(key('R'),tasks)
local cross=key('Enter'); assert(cross.worker.session_id=='other'); result(cross,{})
tasks.workers[1].session_id='s'
tasks.workers[1].live='gone'
result(key('R'),tasks); key('J'); assert(grid(80):find('not running'))
tasks.workers[1].live='running'
result(key('R'),tasks); key('w'); key('o')
core.reduce(m,{type='result',ok=true,seq=core.reduce(m,{type='poll'}).seq,data=tasks,at='12:01'})
assert(grid(120,40):find('Live tab ready') and not grid(120,40):find('Rex:'))
key('i')
local workers = grid(120,40)
assert(workers:find('No project') and workers:find('%[running%]') and workers:find('alice, agent, worker, running, this session'))
assert(workers:find('Rex: s / w / b',1,true))
local jump=key('J'); assert(jump.worker.block_id=='b'); result(jump,{})
result(key('D'),newer); result(key('2'),tasks); key('w'); result(key('R'),nil); key('w'); assert(not key('J'))
assert(grid(80):find('Refresh with R'))
local active = snapshot()
for i=1,100 do
  active.tasks[i]={id='row-'..i,title='Task '..i,groups={'active'},status='open',owner='',assignee='helper'}
end
result(key('2'),active)
local function first_row()
  local _,rows=grid(120,24)
  return rows[2][1].text
end
first_row()
for i=1,40 do key('Down'); first_row() end
for i=1,6 do key('Up'); first_row() end
assert(not grid(120):find('Owner:') and not grid(120):find('Labels:'))
local before=first_row()
result(core.reduce(m,{type='poll'}),active)
assert(first_row()==before)
result(key('R'),active)
assert(first_row()==before)
local many = snapshot()
for i=1,100 do many.reports[i]=note(i) end
many.reports[1].id=string.rep('ab',32)
many.projects={}
for i=1,47 do
  many.projects[i]={project=i==1 and 'demo' or 'p'..i,title='Sample '..i,unread=i,decisions=2,needs_you=3}
end
many.decisions=many.reports
result(key('D'),many)
grid(80,24)
key('G'); assert(grid(80,24):find('100/100'))
key('<'); assert(grid(80,24):find('1/100'))
key('PageDown'); assert(grid(80,24):find('9/100'))
key('PageUp'); key('Enter'); key('G'); assert(grid(80,8):find('A quote'))
key('<'); assert(grid(80,8):find('2026-12-22',1,true))
key('Tab')
result(answer(key('r'),'review this'),nil)
key('G'); assert(grid(80,8):find('A quote'))
key('<'); assert(grid(80,8):find('Your reply'))
key('Escape'); key('y'); result(key('g'),many)
key('/'); key('k'); key('a'); key('b')
assert(grid(80):find('No rows match ab') and grid(80):match('^[^\n]+keyword: ab'))
key('Backspace'); key('Escape')
key('?'); assert(grid(80,8):find('m mark'))
key('G'); assert(grid(80):find('4 Housekeeping'))
key('<'); assert(grid(80):find('Jeeves cockpit'))
key('Escape'); result(key('i'),many)
stacked()
assert(grid(80,24):match('> Sample 1 %(demo%)%s+3%s+1%s+2'))
key('j'); assert(grid(80):find('> Sample 2 '))
key('k')
key('PageDown'); assert(grid(80):find('> Sample 3 '))
key('G'); assert(grid(80):find('> Sample 47 '))
key('<'); key('/'); key('p'); key('P'); key('4'); key('6')
assert(grid(80):find('Project: p46_  (1 match)',1,true) and grid(80):find('> p46 (1)',1,true))
key('Escape'); assert(#m.filters==0 and m.mode=='list'); key('?')
local response,fx=core.rpc(m,'show',{view='reports',command='unread',needs_you=true,project='demo'})
assert(response and fx.project=='demo' and fx.needs_you); result(fx,many)
key('/'); response,fx=core.rpc(m,'show',{view='reports',command='unread',project=''})
assert(response and not fx.project and not fx.needs_you)
for i=100,6,-1 do many.reports[i]=nil end
result(fx,many)
key('n'); key('n'); key('p'); key('n')
local reload=result(key('x'),{})
table.remove(many.reports,3); result(reload,many)
assert(grid(80):find('3/4') and core.rpc(m,'summary',{}).selected_id=='4')
many.reports[1].section='log'
result(key('1'),many)
many.reports[4].needs_you=true
result(key('Enter'),many)
local selected=grid(100)
assert(selected:find('> Needs You') and not selected:find('Read  '))
response,fx=core.rpc(m,'show',{view='reports',command='projects',project='demo'})
result(fx,many)
assert(grid(100)==selected:gsub('q back','q quit'))
key('v'); assert(grid(80):find('Read  ') and not grid(80):find('Unread  '))
key('m'); assert(grid(80):find('Already read'))
key('v'); assert(grid(80,24):find('Read  ') and grid(80,24):find('Unread  '))
key('?'); assert(grid(80,24):find('Unread / Read') and not grid(80,24):find('Log'))
key('?'); key('Tab'); key('q')
local browse=key('f')
many.research={}
for _,name in ipairs({'design.md','diagram.pdf'}) do
  table.insert(many.research,{project='demo',id=name,path='architecture/'..name,bytes=2411725,
    source='architecture',revision=string.rep('a',64)})
end
result(browse,many)
stacked()
local files=grid(120,40)
assert(files:find('2.3 MB  design.md') and files:find('diagram.pdf'))
assert(files:find('Revision aaaaaaaaaaaa') and not files:find(string.rep('a',13)))

-- Project and file selection survive a round trip, including a literal filter.
m,load=core.init({host='local',session='s'})
result(load,many)
key('n'); assert(grid(120):find('> Sample 2 '))
key('p'); key('/'); key('p'); key('D'); key('Enter')
key('Tab'); assert(grid(80):find('Reader')); key('q')
local entries={note(1),note(2)}
local files_data={research={{id='progress',project='demo',source='report',bytes=12,path='progress.md',revision='rev'}}}
result(key('l'),{reports=entries})
result(key('f'),files_data)
assert(grid(80):find('progress.md'))
result(key('q'),{reports=entries})
key('Tab')
local first_mark=key('x')
assert(first_mark.argv[5]=='--entry' and first_mark.argv[6]=='1')
result(result(first_mark,{}),{reports={entries[2]}})
assert(grid(80):find('Reader') and core.rpc(m,'summary',{}).selected_id=='2')
result(result(key('x'),{}),{reports={}})
assert(grid(120):find('All caught up') and grid(120):find('v for Read or f for Files'))
result(key('q'),many)
assert(grid(80):find('project: demo') and grid(80):find('> Sample 1 '))
assert(key('q').type=='close')

-- A project filter is the whole name. The picker lists the projects of the
-- board with row counts, narrows as you type and applies only what you choose.
do
  local tasks={workers={},tasks={}}
  local names={'demo','demo','demo-tools','other','trestle','trestle-int','rem','rem-zig'}
  for i,name in ipairs(names) do
    tasks.tasks[i]={id='job-'..i,project=name,title=i==2 and 'Docs' or 'Demo fix',status='open',groups={'active'}}
  end
  result(key('2'),tasks)
  key('/'); assert(grid(60):find('p project')); key('Escape')
  local function picked() local t={}; for _,c in ipairs(m.picker.items) do t[#t+1]=c.name..':'..c.count end; return table.concat(t,' ') end
  local function kept() local t={}; for _,x in ipairs(m.list) do t[#t+1]=x.project end; return table.concat(t,' ') end
  key('/'); key('p')
  assert(m.mode=='pick' and picked()=='demo:2 demo-tools:1 other:1 rem:1 rem-zig:1 trestle:1 trestle-int:1')
  local sheet=grid(80,12)
  assert(sheet:find('Project: _  (7 matches)',1,true) and sheet:find('> demo (2)',1,true) and
    sheet:find('  trestle-int (1)',1,true) and sheet:find('Enter apply',1,true) and #m.list==8)
  -- Typing narrows the sheet, not the board. A prefix sorts before a substring.
  key('E'); assert(picked()=='demo:2 demo-tools:1 other:1 rem:1 rem-zig:1 trestle:1 trestle-int:1')
  key('m'); assert(picked()=='demo:2 demo-tools:1 rem:1 rem-zig:1' and m.picker.choice==1 and #m.list==8)
  key('Backspace'); key('Backspace'); key('r'); key('e')
  assert(picked()=='rem:1 rem-zig:1 trestle:1 trestle-int:1')
  key('Down'); key('Tab'); assert(m.picker.items[m.picker.choice].name=='trestle')
  key('Tab'); key('Tab'); key('Shift+Tab'); key('Up'); assert(m.picker.items[m.picker.choice].name=='rem-zig')
  assert(grid(80,12):find('> rem-zig (1)',1,true))
  -- Esc changes nothing.
  key('Escape'); assert(m.mode=='list' and #m.filters==0 and #m.list==8 and not m.picker)
  -- Enter keeps the chosen project only, never a longer name.
  for _,case in ipairs({{'demo',2},{'trestle',1},{'rem',1}}) do
    key('/'); key('p')
    for c in case[1]:gmatch('.') do key(c) end
    key('Enter')
    assert(m.mode=='list' and #m.list==case[2] and #m.filters==1,case[1])
    for _,x in ipairs(m.list) do assert(x.project==case[1]) end
    assert(grid(80):find(case[2]..'/8 [project: '..case[1]..']',1,true))
  end
  -- A second pick replaces the first and still offers every project.
  key('/'); key('p'); assert(#m.picker.items==7)
  for c in ('trestle-'):gmatch('.') do key(c) end
  key('Enter'); assert(kept()=='trestle-int' and #m.filters==1)
  key('/'); key('p'); key('z'); key('z'); key('Enter')
  assert(m.mode=='pick' and grid(80):find('No matching project') and kept()=='trestle-int')
  key('Escape'); assert(kept()=='trestle-int')
  -- The palette command applies an exact name too.
  core.reduce(m,{key='/'}); core.reduce(m,{key='p',project='demo'})
  assert(kept()=='demo demo' and #m.filters==1)
  -- A keyword stacks on the exact project. A refresh keeps both.
  key('/'); key('k'); key('F'); key('i'); key('x'); key('Enter')
  assert(kept()=='demo' and m.list[1].id=='job-1')
  tasks.tasks[9]={id='job-9',project='demo-tools',title='Demo fix',status='open',groups={'active'}}
  tasks.tasks[10]={id='job-10',project='demo',title='Second fix',status='open',groups={'active'}}
  result(key('g'),tasks)
  assert(grid(80):find('2/10 [project: demo] [keyword: fix]',1,true) and kept()=='demo demo')
  -- The sheet counts rows under the keyword and ignores the project filter.
  key('/'); key('p'); assert(picked()=='demo:2 demo-tools:2 other:1 rem:1 rem-zig:1 trestle:1 trestle-int:1')
  key('Escape')
  key('/'); key('Backspace'); assert(#m.list==3 and m.filters[1].kind=='project')
  key('/'); key('u'); assert(#m.list==10)
  tasks.tasks[9],tasks.tasks[10]=nil,nil
  for i=5,8 do tasks.tasks[i]=nil end
  result(key('g'),tasks)
end

-- A decision launch opens Work on one task or one project and nothing else.
do
  local saved=m
  local board={workers={},tasks={
    {id='demo-3qm.33',project='demo',title='Short',status='open',groups={'needs-you'}},
    {id='demo-3qm.331',project='demo',title='Long',status='deferred',groups={'inventory'}},
    {id='demo-9zz.1',project='demo-harness',title='Other',status='open',groups={'needs-you'}},
    {id='demo-9zz.2',project='demo',title='Active',status='in_progress',groups={'active'}}}}
  local function open(args)
    local fx
    m,fx=core.init({host='local',session='s',launch=args})
    result(fx,board)
    local ids={}
    for _,x in ipairs(m.list) do ids[#ids+1]=x.id end
    return table.concat(ids,' '),fx
  end
  local ids,fx=open({view='work',command='tasks',task='demo-3qm.331',target='Jeeves: Tasks · demo-3qm.331'})
  assert(ids=='demo-3qm.331' and fx.label=='Jeeves: Tasks · demo-3qm.331')
  assert(grid(100):find('1/4 [task: demo-3qm.331]',1,true))
  assert(core.rpc(m,'summary',{}).target=='Jeeves: Tasks · demo-3qm.331')
  assert(open({view='work',command='tasks',task='demo-3qm.33'})=='demo-3qm.33')
  assert(open({view='work',command='tasks',task='3qm.33'})=='demo-3qm.33')
  assert(open({view='work',command='tasks',task='qm.33'})=='')
  assert(open({view='work',command='tasks',project='demo'})=='demo-3qm.33 demo-9zz.2')
  assert(grid(100):find('2/3 [project: demo]',1,true))
  assert(open({view='work',command='tasks',project='demo',needs_you=true})=='demo-3qm.33' and m.group==2)
  assert(grid(100):find('1/2 [project: demo] [group: needs you]',1,true))
  assert(open({view='work',command='tasks',needs_you=true})=='demo-3qm.33 demo-9zz.1')
  assert(not core.rpc(m,'summary',{}).target)
  -- Widen the board, or leave it: the tab is no longer that decision.
  ids,fx=open({view='work',command='tasks',project='demo',task='demo-9zz.2',target='Jeeves: Tasks · demo-9zz.2'})
  assert(ids=='demo-9zz.2')
  key('/'); key('/'); assert(#m.list==4)
  assert(result(key('g'),board)==nil and core.rpc(m,'summary',{}).target)
  fx=key('3'); assert(not fx.label and not core.rpc(m,'summary',{}).target)
  m=saved
end

-- Rows follow attention, not worker order. A jump selects that worker directly.
local work={tasks={},workers={},health={manager='running',deputies=2,running=1,unknown=0}}
for i,state in ipairs({'dormant','working','needs_review','suspect','failed','trust_blocked'}) do
  local id='issue-'..i
  work.tasks[i]={id=id,project='demo',title='Check '..i,status='in_progress',groups={'active'}}
  work.workers[i]={name='agent'..i,agent='pi',role='worker',task_id=id,attention_state=state,
    progress_age=i*30,suspect='',live='running',backend='rex',host_id='local',session_id='s',block_id='b'..i}
end
table.insert(work.workers,{name='old',task_id='closed',attention_state='failed',live='gone'})
table.insert(work.tasks,{id='closed',title='Done',status='closed',groups={'needs-you'}})
result(key('2'),work)
assert(#m.list==6)
local board=grid(120,20)
assert(board:find('Manager running | Deputies 1/2') and board:find('1 needs you | 1 failed | 1 suspect | 1 working'))
assert(board:find('%[needs you%] %[running%] demo') and not board:find('last progress'))
key('i')
assert(grid(120,40):find('last progress 3m ago') and grid(120,40):find('agent6, pi, worker'))
key('i')
key('v'); assert(#m.list==1 and m.list[1].id=='issue-6')
key('v'); assert(#m.list==6)
key('v'); assert(#m.list==1 and m.list[1].id=='issue-3')
key('v')
for _,i in ipairs({6,3,5,4,2,1}) do
  assert(core.rpc(m,'summary',{}).selected_id=='issue-'..i)
  key('Down')
end
key('<')
local focus=key('J'); assert(focus.worker.block_id=='b6'); result(focus,{})

key('a'); key('G')
local last=grid(101,17)
assert(last:find('Done[^\n]+OFFLINE') and last:find('Check 2[^\n]+1m ████····'))
result(key('g'),nil)
local stale=grid(101,17)
assert(stale:find('Check 2[^\n]+STALE') and not stale:find('█'))

local catalog={projects={{project='empty',unread=0},{project='single',unread=1},{project='urgent',decisions=2,needs_you=1}}}
result(key('1'),catalog)
assert(m.list[1].project=='urgent' and #m.list==2)
local projects,project_spans=grid(101,17)
assert(projects:find('urgent[^\n]+NEEDS YOU%s+0 ········') and projects:find('single[^\n]+UNREAD%s+1 ████████'))
assert(project_spans[3][2].style=='hot' and project_spans[4][2].style~='hot')
local open_files=key('f'); assert(open_files and open_files.view=='research' and open_files.project=='urgent')
result(open_files,{research={}}); result(key('q'),catalog)
key('a'); assert(#m.list==3)
key('G'); local zero=key('M'); assert(zero and zero.type=='archive' and zero.argv[2]=='empty')
result(core.reduce(m,{type='result',ok=true,seq=zero.seq,archived=0}),catalog)
assert(grid(100):find('No unread entries'))
key('a'); key('<')
key('M'); assert(grid(100):find('Mark all urgent reports read%? %[y/N%]') and grid(100):find('read urgent %-%-all'))
key('n'); assert(not key('y'))
key('M'); grid(100)
local bulk=key('y')
assert(bulk.type=='archive' and bulk.argv[2]=='urgent')
result(core.reduce(m,{type='result',ok=true,seq=bulk.seq,archived=2}),catalog)
assert(grid(100):find('Archived 2 entries'))
key('n'); local one=key('M')
assert(one.argv[2]=='single')
result(core.reduce(m,{type='result',ok=true,seq=one.seq,archived=1}),catalog)
local closed=key('c')
assert(closed.argv[2]=='--closed')
result(core.reduce(m,{type='result',ok=true,seq=closed.seq,archived=14,closed=true}),catalog)
assert(grid(100):find('Archived 14 closed%-task entries'))

local path='/tmp/one repo; echo test'
local repo={repo=path,path=path,vcs='jj',remote=true,ahead_count=3,
  error='',commits={{id='bbbbbbbb',subject='Local change'}},
  push={remote='origin',url='/remotes/demo.git',bookmark='main',ref='refs/heads/main',commit=('c'):rep(40),local_commit=('b'):rep(40),remote_commit=('a'):rep(40),head='@-',move=true,count=1,reason=''}}
local git_push={remote='origin',url='/remotes/demo.git',bookmark='main',ref='refs/heads/main',commit=('c'):rep(40),local_commit=('c'):rep(40),remote_commit=('a'):rep(40),head='HEAD',move=false,count=3,reason=''}
local diff=result(key('3'),{['local-changes']={repo}})
assert(diff.type=='diff' and diff.path==path)
core.reduce(m,{type='result',seq=diff.seq,ok=true,summary='sample | 2 ++'})
assert(grid(120,30):find('sample | 2 ++',1,true))
-- The details show the plan: the bookmark to move, the remote and what stays local.
local plan='jj bookmark set main -r cccccccc && jj --at-op=CHECKED git push --remote origin --bookmark main'
-- The whole approved scope, with full commit IDs.
local scope={'repository: '..path..' (jj)','remote: origin -> /remotes/demo.git','destination: refs/heads/main',
  'commit to push: '..('c'):rep(40)..' (1 commit after the remote ref)',
  'local bookmark main: '..('b'):rep(40)..' (moves to the commit to push)','remote ref now: '..('a'):rep(40)}
local function shows(text,lines)
  for _,line in ipairs(lines) do assert(text:find(line,1,true),line) end
  return true
end
assert(grid(160,30):find('Push (P): 1 commit to main@origin',1,true) and grid(160,30):find(plan,1,true) and
  grid(160,30):find('2 other local commits stay local.',1,true) and shows(grid(160,30),scope))
key('/'); key('p'); key('o'); key('Enter')
assert(grid(100):find('[project: one repo; echo test]',1,true))
key('/'); key('/')
key('p'); assert(grid(80):find('P push') and not key('y'))
key('P'); assert(grid(30,3):find('Enlarge')); assert(not key('y'))
key('P'); assert(grid(160,20):find(path..': 1 commit to main@origin',1,true) and
  grid(160,20):find('after the same checks: '..plan,1,true) and shows(grid(160,20),scope) and
  grid(160,20):find('Push 1 commit to main@origin in one repo; echo test? [y/N]',1,true))
-- A short pane hides part of the scope. y waits until the operator scrolls to its end.
key('n'); key('P'); assert(grid(160,5):find('Down to review',1,true) and not key('y'))
key('P'); grid(160,20)
assert(not core.rpc(m,'show',{view='work'}))
assert(not key('4') and not key('y'))
key('P'); grid(160,20)
local push=key('y')
assert(push.type=='terminal' and push.target==path and not key('y'))
local job=push.pushes[1]
assert(job.action=='jj' and job.remote=='origin' and job.url=='/remotes/demo.git' and job.bookmark=='main' and
  job.ref=='refs/heads/main' and job.commit==('c'):rep(40) and job.local_commit==('b'):rep(40) and
  job.remote_commit==('a'):rep(40) and job.head=='@-' and job.move==true)
local op=push.op
assert(math.type(op)=='integer' and op>0)
local function report(done,code,extra)
  local args={op=op,done=done,current=0,code=code,stage=code==0 and 0 or 2,moved=0}
  for k,v in pairs(extra or {}) do args[k]=v end
  return args
end
-- An open split is not a push. Only the report of the split says that it worked.
assert(not core.rpc(m,'pushed',report(1,0)))
assert(not result(push,{}) and grid(100):find('Push running in the split. Nothing is pushed until it finishes.',1,true))
for _,bad in ipairs({report(0,0),report(1,1),report(2,0),report(1,0,{stage=1,moved=0}),report(0,1,{stage=0,moved=0}),report(0,1,{stage=7}),report(0,1,{moved=4}),report(1,0,{moved=1}),report(0,0,{stage=4}),report(0,0,{stage=1}),
    {op=op,done=1,current=0,code=0,stage=0},
    report(1,0,{current=2}),{op=op,done=1,code=0},{done=1,current=0,code=0,stage=0,moved=0},report('1',0),report(0.5,1),
    report(1,0,{extra=1}),report(1,0,{op=op+1}),report(1,0,{op=op-1}),report(1,0,{op=0})}) do
  local ack,why=core.rpc(m,'pushed',bad)
  assert(not ack and m.pushed and m.pushed.op==op,why)
end
assert(select(2,core.rpc(m,'pushed',report(1,0,{op=op+1})))=='stale push result')
local ack,reload=core.rpc(m,'pushed',report(1,0))
-- A second copy of the same report arrives after the batch closed. It changes nothing.
assert(ack.accepted and reload.type=='load' and select(2,core.rpc(m,'pushed',report(1,0)))=='stale push result')
result(reload,{['local-changes']={repo}})
assert(grid(140):find('Pushed 1 commit to main@origin in one repo; echo test. refs/heads/main on origin holds cccccccc.',1,true))
key('P'); grid(160,20); push=key('y')
core.reduce(m,{type='result',ok=false,seq=push.seq,reason='No split.'})
assert(grid(100):find('Nothing pushed. No split.',1,true) and not m.pushed)
local function batch()
  key('P'); grid(160,20)
  local fx=key('y')
  assert(fx.op~=op)
  op=fx.op
  result(fx,{})
  return fx
end
local function outcome(args,text)
  local _,again=core.rpc(m,'pushed',args)
  result(again,{['local-changes']={repo}})
  assert(grid(300):find(text,1,true),grid(300))
end
batch()
outcome(report(0,1),'Push failed in one repo; echo test (exit 1) before the push command ran. Nothing pushed there. Read the split.')
-- A refusal changes nothing. A failure after the bookmark moved says that the bookmark stays moved.
batch()
outcome(report(0,1,{stage=1,moved=0}),'Push refused in one repo; echo test: the repository or the remote changed after the review. Nothing pushed there. Read the split.')
batch()
outcome(report(0,1,{stage=1,moved=2}),'Nothing pushed there. A fetch changed bookmark main there. Read the split.')
batch()
outcome(report(0,1,{stage=2,moved=1}),'(exit 1) before the push command ran. Nothing pushed there. Bookmark main moved to cccccccc there and stays. Read the split.')
-- After the push command, the board says what the remote holds. The exit status alone never denies a push.
local function after(code,extra,text)
  batch()
  outcome(report(0,code,extra),text)
  local shown=grid(260)
  assert(not shown:find('Nothing pushed',1,true) and not shown:find('Nothing reached',1,true),shown)
end
after(9,{stage=3,moved=1},'Not pushed in one repo; echo test (exit 9): refs/heads/main on origin is still at aaaaaaaa. The remote did not change. Bookmark main moved to cccccccc there and stays. Read the split.')
after(0,{stage=3},'Not pushed in one repo; echo test (exit 0): refs/heads/main on origin is still at aaaaaaaa. The remote did not change. Read the split.')
after(75,{stage=4,moved=1},'Push landed in one repo; echo test: the push command failed (exit 75), but refs/heads/main on origin holds cccccccc. Read the split.')
after(1,{stage=5,moved=3},'Push not verified in one repo; echo test (exit 1): refs/heads/main on origin holds neither cccccccc nor the reviewed aaaaaaaa. Bookmark main moved to cccccccc there and stays. A fetch changed bookmark main there. Read the split.')
after(75,{stage=6},'Push outcome unknown in one repo; echo test (exit 75): the split cannot read refs/heads/main on origin. Inspect the remote before you retry. Read the split.')
-- The remote already holds the commit. The board does not claim a push.
batch()
outcome(report(1,0,{current=1}),'Nothing pushed in one repo; echo test: refs/heads/main on origin already holds cccccccc.')
assert(not grid(200):find('Pushed',1,true))
-- A report of an earlier split arrives late, after a newer batch started. The newer batch keeps its state.
local earlier=op
batch()
for _,late in ipairs({{op=earlier,done=1,current=0,code=0,stage=0,moved=0},{op=earlier,done=0,current=0,code=1,stage=3,moved=0}}) do
  local refused,why=core.rpc(m,'pushed',late)
  assert(not refused and why=='stale push result' and m.pushed.op==op and
    grid(100):find('Push running in the split. Nothing is pushed until it finishes.',1,true))
end
outcome(report(1,0),'Pushed 1 commit to main@origin in one repo; echo test.')
assert(not core.rpc(m,'pushed',{op=earlier,done=1,current=0,code=0,stage=0,moved=0}) and not m.pushed)
-- A second batch starts before the first split reports. Only the second can report.
key('P'); grid(160,20); local first=key('y'); result(first,{})
key('P'); grid(160,20); local second=key('y'); result(second,{})
assert(first.op~=second.op and m.pushed.op==second.op)
assert(select(2,core.rpc(m,'pushed',{op=first.op,done=1,current=0,code=0,stage=0,moved=0}))=='stale push result' and m.pushed.op==second.op)
op=second.op
outcome(report(0,1),'Push failed in one repo; echo test (exit 1) before the push command ran. Nothing pushed there. Read the split.')
result(key('o'),{}); assert(grid(100):find('Shell opened. Press g after you finish.',1,true))
-- A repository that has no safe plan says why, in the details and on P, x and m.
repo.push={remote='',bookmark='',commit='',move=false,count=0,reason='Several bookmarks are nearest to @-: a, b.'}
result(key('g'),{['local-changes']={repo}})
assert(grid(160,20):find('Cannot push: Several bookmarks are nearest to @-: a, b.',1,true) and not grid(80):find('P push'))
for _,k in ipairs({'P','x','m'}) do
  assert(not key(k) and m.mode=='list' and grid(160):find('Cannot push: Several bookmarks are nearest',1,true))
end
-- A plan that lacks one fact of the scope is no plan. An older jeeves sends such a plan.
for _,missing in ipairs({'url','ref','commit','local_commit','remote_commit'}) do
  repo.push={}
  for k,v in pairs(git_push) do repo.push[k]=v end
  repo.push[missing]=missing=='commit' and '' or nil
  result(key('g'),{['local-changes']={repo}})
  assert(not key('P') and grid(160):find('Cannot push: the push plan is not complete. Press g to refresh.',1,true),missing)
end
repo.vcs,repo.push='git',git_push
result(key('g'),{['local-changes']={repo}})
local command='git push --no-follow-tags --recurse-submodules=no --force-with-lease=refs/heads/main:aaaaaaaa -- /remotes/demo.git cccccccc:refs/heads/main'
key('P'); assert(grid(160,20):find('3 commits from main to origin/main',1,true) and grid(200,20):find(command,1,true) and
  grid(160,20):find('local branch main: '..('c'):rep(40),1,true) and not grid(160,20):find('moves to',1,true) and
  not grid(160,20):find('jj --at-op',1,true))
push=key('y')
job=push.pushes[1]
-- A Git job keeps the commit, although no bookmark moves.
assert(job.action=='git' and job.commit==('c'):rep(40) and job.local_commit==job.commit and job.head=='HEAD' and job.move==false)
result(push,{})
op=push.op
outcome(report(1,0),'Pushed 3 commits from main to origin/main in one repo; echo test.')
key('n')
result(key('r'),{['local-changes']={}})
local _,empty=grid(100)
assert(#empty[2]==1 and empty[2][1].text:find('No local%-only commits'))
for _,v in ipairs({'2','3','4'}) do
  local data=v=='2' and active or v=='3' and {['local-changes']={repo,repo}} or
    {housekeeping={{kind='tab',summary=string.rep('first ',90),safe_actions={},path='',status='idle'},
      {kind='tab',summary='second',safe_actions={},path='',status='idle'}}}
  result(key(v),data)
  stacked()
  key('n'); assert(grid(80):find(' 2/'))
  key('p'); assert(grid(80):find(' 1/'))
  key('Right')
  if v=='2' then key('i') end
  local height=4
  local top=grid(80,height)
  key('n'); assert(grid(80,height)~=top,v)
  key('p'); assert(grid(80,height)==top)
  key('?'); assert(grid(80):find('Jeeves cockpit'))
  key('q'); assert(grid(80):find('Reader'))
  key('q'); assert(grid(80):find('List'))
  key('/'); key('n'); key('q'); key('n'); key('p'); assert(grid(80):find('keyword: qnp'))
  key('Escape')
  local close=key('q'); assert(close.type=='close'); result(close,{})
end

local row={kind='workspace',status='dirty',path=path,id=path,summary='one',repository='/tmp/demo.root',
  open_beads=2,reason='uncommitted edits',safe_actions={}}
result(key('4'),{housekeeping={row}})
local details=grid(160)
assert(details:find('[workspace · dirty]',1,true) and details:find('Open Beads: 2') and details:find('/tmp/demo.root',1,true))
key('x'); assert(grid(100):find('Protected: uncommitted edits — press o',1,true) and not key('y'))
local shell=key('o'); assert(shell.type=='terminal' and shell.target==path and not shell.argv)
result(shell,{})
for _,status in ipairs({'landed','forgotten'}) do
  row.status,row.reason,row.open_beads=status,'',0
  row.safe_actions={'trash-workspace'}
  result(key('r'),{housekeeping={row}})
  local name=path:match('[^/]+$')
  local question=status=='landed' and 'Forget '..name..' and move to Trash?' or 'Move forgotten '..name..' to Trash?'
  key('x'); assert(grid(160):find(question..' [y/N]',1,true))
  local fx=key('y')
  assert(fx.argv[6]==path and fx.argv[9]==status and fx.argv[10]=='--json')
  result(result(fx,{}),{housekeeping={}})
  assert(grid(120):find('Moved '..name..' to Trash',1,true))
end
for _,action in ipairs({'close-tab','kill-session'}) do
  row.kind=action=='close-tab' and 'tab' or 'session'
  row.status=action=='close-tab' and 'idle' or 'empty'
  row.safe_actions={action}
  result(key('R'),{housekeeping={row}})
  key('x'); assert(grid(160):find(action,1,true)); key('q'); assert(not key('y'))
  key('x'); grid(160)
  local fx=key('y')
  assert(fx.argv[4]==action and fx.argv[6]==path)
  result(result(fx,{}),{housekeeping={}})
  assert(grid(100):find('Done: '..action:gsub('-',' '),1,true) and grid(100):find('No cleanup candidates'))
end

-- Missing workspaces open the parent repository; untitled tabs fall back to cwd/session/id;
-- stale artifacts warn on Enter; and 60-col banners and footers never clip mid-word.
local missing_ws={kind='workspace',status='missing',path='/tmp/gone.work',id='/tmp/gone.work',summary='work',
  repository='/tmp/demo.root',open_beads=0,reason='folder missing',safe_actions={}}
local untitled_tab={kind='tab',status='idle',path='/tmp/my-shell',id='window:9',summary='',session='main',
  program='fish',reason='',safe_actions={'close-tab'}}
result(key('R'),{housekeeping={untitled_tab,missing_ws}})
for _,name in ipairs({'demo','main'}) do
  key('/'); key('p'); key(name:sub(1,1)); key('Enter')
  assert(grid(80):find('1/2 [project: '..name..']',1,true))
  key('/'); key('/')
end
assert(grid(120):find('%[tab · idle%] my%-shell') and grid(120):find('Session: main'))
assert(not key('o') and grid(80):find('Select an existing workspace to open a shell'))
key('x'); assert(grid(100):find('Close this tab: my%-shell%? %[y/N%]')); key('q')
key('n')
assert(grid(120,20):find('press o to open shell'))
key('?'); assert(grid(80,20):find('open shell in workspace')); key('q')
key('x'); assert(grid(100):find('Protected: folder missing'))
local inspect=key('o'); assert(inspect.target==missing_ws.repository); result(inspect,{})

result(key('1'),catalog); result(key('f'),{research={{project='urgent',id='doc',path='docs/a.md',bytes=12,revision=string.rep('c',64),source='docs'}}})
result(key('R'),nil)
assert(not key('Enter') and not m.reader and grid(80):find('Stale data%. Refresh with R'))

do
  local todo={tasks={},workers={}}
  for n,group in ipairs({'needs-you','needs-review'}) do
    todo.tasks[n]={id='case'..n,title='Fix '..n,coordinator='Lead',project='demo',groups={group},status='open'}
  end
  local function checked(fx,n)
    assert(fx.type=='task' and fx.id=='case'..n)
    return core.reduce(m,{type='result',seq=fx.seq,ok=true,coordinator='Lead',revision='rev'..n,
      task={id=fx.id,title='Fix '..n,description='Check the change',comments={{text='Launch intent: wait'}}}})
  end
  checked(result(key('2'),todo),1)
  local task=grid(100,24)
  assert(task:find('Waiting on you') and task:find('Check the change') and not task:find('Launch intent'))
  local write=answer(key('r'),'Check again')
  core.reduce(m,{type='result',seq=write.seq,ok=false,conflict=true})
  assert(grid(100,24):find('Task changed') and not key('r'))
  checked(result(key('g'),todo),1)
  local reopen=key('r')
  assert(reopen.draft=='Check again' and not answer(reopen,nil))
  key('*'); key('a'); assert(grid(100):find('2 marked'))
  key('/'); key('k'); key('1'); key('Escape')
  assert(grid(100):find('2 marked'))
  key('t'); assert(not grid(100):find('marked'))
  key('t'); checked(key('x'),2)
  assert(grid(100,15):find('close tasks: 2'))
  key('n'); key('U')
  checked(key('m'),2)
  assert(grid(100,24):find('Ready for review'))
  key('u'); key('m'); key('x')
  assert(grid(100,15):find('close tasks: 2'))
  local first=key('y')
  assert(first.target=='case1' and first.revision=='rev1')
  local second=result(first,{})
  assert(second.target=='case2' and second.revision=='rev2')
  local reload=core.reduce(m,{type='result',seq=second.seq,ok=false,reason='stale'})
  checked(result(reload,{tasks={todo.tasks[2]},workers={}}),2)
  assert(grid(120,24):find('1 succeeded, 1 failed') and grid(120,24):find('1 marked'))
end
do
  -- S stops the worker of the current row, or every worker of the marked rows.
  local fleet={tasks={},workers={}}
  for n,group in ipairs({'needs-you','needs-review','active','active','active'}) do
    fleet.tasks[n]={id='job'..n,title='Job '..n,coordinator='Lead',project='demo',groups={group},status='open'}
  end
  fleet.coordinators={{name='Lead',role='manager',agent='pi',model='example',live='running',phase='running',pid=1,cwd='/tmp'}}
  local function worker(n,host)
    return {task_id='job'..n,name='wk'..n,agent='pi',role='worker',live='running',backend='rex',host_id=host or 'local',
      attention_state='working',session_id='s',window_id='w',block_id='b'..n,generation=n,agent_session_id='a'..n}
  end
  local function settle(fx)
    while fx and fx.type=='task' do
      fx=core.reduce(m,{type='result',seq=fx.seq,ok=true,coordinator='Lead',revision='rev',
        task={id=fx.id,title='Job '..fx.id:sub(-1),comments={}}})
    end
    return fx
  end
  local function pick(field,value)
    for n,x in ipairs(m.list) do
      if x[field]==value then return settle(core.select(m,n)) end
    end
    error('no row '..value)
  end
  local function load_fleet(fx,...)
    fleet.workers={...}
    return settle(result(fx,fleet))
  end
  load_fleet(key('2'),worker(1),worker(2),worker(3,'far'),worker(4))
  assert(m.list[1].id=='job1' and grid(140,30):find('S to stop worker, then x to close') and grid(140,12):find('S stop'))
  key('?'); assert(grid(140,40):find('S stop worker and close its tab: marked rows or current row')); key('?')
  -- The sheet names the worker, the task and the state. Only y stops it.
  assert(not key('S'))
  local sheet=grid(100,12)
  assert(sheet:find('Stop worker wk1 and close its tab? [y/N]',1,true) and sheet:find('1 worker selected: worker · task · status',1,true) and
    sheet:find('wk1 · job1 · needs you',1,true) and sheet:find('Each task stays open') and sheet:find('y confirm'))
  assert(not key('Enter') and m.mode=='list')
  key('S'); grid(100,12)
  local one=key('y')
  assert(one.type=='stop' and one.name=='wk1' and one.target=='job1' and grid(100,12):find('Working 1/1: Stopping wk1'))
  -- The job holds the worker that the sheet showed: task, generation, agent session and pane.
  assert(one.expect.task=='job1' and one.expect.generation=='1' and one.expect.agent_session=='a1' and one.expect.block=='b1')
  assert(not key('S') and not key('y'))
  load_fleet(result(one,{}),worker(2),worker(3,'far'),worker(4))
  assert(grid(120,12):find('Stopped wk1. Press x to close job1.',1,true) and m.list[m.pos].id=='job1' and not m.list[m.pos].worker)
  assert(not key('S') and grid(100,12):find('No worker on this row'))
  pick('key','coordinator:Lead')
  assert(not key('S') and grid(100,12):find('Stop a coordinator with jeeves stop'))
  pick('id','job3')
  assert(not key('S') and grid(120,12):find('Skipped wk3 · job3 · working: not on this Rex host',1,true))
  -- Marked rows: two workers stop, two rows have none, and another host keeps its worker.
  key('*'); settle(key('a'))
  assert(grid(100,12):find('5 marked') and not key('S'))
  sheet=grid(110,14)
  assert(sheet:find('Stop 2 workers and close their tabs? [y/N]',1,true) and sheet:find('2 workers selected (2 rows have no worker)',1,true) and
    sheet:find('wk2 · job2 · needs review',1,true) and sheet:find('wk4 · job4 · working',1,true) and
    sheet:find('Skipped wk3 · job3 · working: not on this Rex host',1,true) and not sheet:find('wk1'))
  local first=key('y')
  assert(first.name=='wk2' and first.expect.generation=='2' and first.expect.block=='b2' and grid(100,12):find('Working 1/2: Stopping wk2'))
  local second=core.reduce(m,{type='result',seq=first.seq,ok=false,reason='worker foreground changed; refusing signal'})
  assert(second.name=='wk4' and second.expect.task=='job4' and second.expect.agent_session=='a4' and grid(100,12):find('Working 2/2: Stopping wk4'))
  load_fleet(result(second,{}),worker(2),worker(3,'far'))
  assert(grid(140,12):find('Stopped 1 of 2 workers: wk2: worker foreground changed; refusing signal',1,true) and grid(140,12):find('5 marked'))
  pick('id','job2')
  assert(grid(140,30):find('Stop failed: worker foreground changed; refusing signal',1,true))
  -- A second S stops the worker that remained. The marks stay, so x then closes the tasks.
  key('S'); assert(grid(110,14):find('Stop worker wk2 and close its tab'))
  load_fleet(result(key('y'),{}),worker(3,'far'))
  assert(grid(140,30):find('Stopped wk2. Press x to close job2.',1,true) and not grid(140,30):find('Stop failed') and grid(140,12):find('5 marked'))
  assert(not key('S') and grid(140,12):find('Skipped wk3',1,true))
  assert(not settle(key('x')))
  sheet=grid(140,16)
  assert(sheet:find('close tasks: 5') and sheet:find('job3 · demo · Job 3 · live worker: x skips this task, S stops the worker',1,true) and
    not sheet:find('job2 · demo · Job 2 · live',1,true))
  key('n')
  -- Two stops that both pass. The notice names the next key.
  load_fleet(key('g'),worker(1),worker(2),worker(3,'far'))
  key('S'); grid(110,14)
  load_fleet(result(result(key('y'),{}),{}),worker(3,'far'))
  assert(grid(140,12):find('Stopped 2 workers. The marks stay: press x to close the tasks.',1,true))
  -- A filter drops the marks of the rows that it hides. S never acts on a hidden row.
  key('/'); key('k'); key('3'); settle(key('Enter'))
  assert(grid(140,12):find('1 marked') and not key('S') and grid(140,12):find('Skipped wk3',1,true))
  key('/'); settle(key('/')); key('U')
  -- Stale rows and unverified workers are never stopped.
  load_fleet(key('g'),worker(1))
  fleet.workers[1].live='unknown'
  load_fleet(key('g'),fleet.workers[1])
  assert(not key('S') and grid(140,12):find('Skipped wk1 · job1 · needs you: cannot verify its tab',1,true))
  fleet.workers[1].live,fleet.workers[1].name='pane-gone','--keep-tab'
  load_fleet(key('g'),fleet.workers[1])
  assert(grid(140,30):find('S to stop worker · i for technical details',1,true))
  assert(not key('S') and grid(140,12):find('unsafe worker name'))
  fleet.workers[1].name='wk1'
  -- A row that cannot name its exact worker never reaches jeeves worker stop.
  for field,bad in pairs({generation={false,-1,1.5,'1'},agent_session_id={false,'','-x'},block_id={false,'','b\n1'}}) do
    for _,value in ipairs(bad) do
      local w=worker(1)
      w.live='pane-gone'
      w[field]=value or nil
      load_fleet(key('g'),w)
      assert(not key('S') and m.mode=='list' and
        grid(140,12):find('Skipped wk1 · job1 · needs you: worker identity incomplete, refresh with g',1,true),field)
    end
  end
  load_fleet(key('g'),worker(1))
  key('S'); assert(grid(110,14):find('wk1 · job1 · needs you',1,true)); key('n')
  -- The sheet keeps the worker that it showed. A newer generation cannot replace it before y.
  key('S'); grid(110,14)
  fleet.workers[1].generation=9
  local kept=key('y')
  assert(kept.expect.generation=='1')
  load_fleet(core.reduce(m,{type='result',seq=kept.seq,ok=false,
    reason='worker wk1 changed after it was confirmed (generation is now 9, not 1); nothing stopped'}),fleet.workers[1])
  assert(grid(160,12):find('wk1: worker wk1 changed after it was confirmed (generation is now 9, not 1); nothing stopped',1,true) and
    grid(160,30):find('Stop failed: worker wk1 changed after it was confirmed',1,true) and m.list[m.pos].worker.generation==9)
  result(key('g'),nil)
  assert(not key('S') and grid(140,12):find('Refresh with g first'))
  fleet.coordinators={}
  load_fleet(key('g'))
end
local crowded={tasks={},workers={},health={manager='running',deputies=1,running=1,unknown=0}}
for n=1,12 do
  local id='t-'..n
  table.insert(crowded.tasks,{id=id,title='Task '..n,status='open',groups={n<=2 and 'needs-you' or 'needs-review'}})
end
for n=1,10 do
  table.insert(crowded.tasks,{id='w-'..n,title='Work '..n,status='in_progress',groups={'active'}})
  table.insert(crowded.workers,{name='wk'..n,agent='pi',role='worker',task_id='w-'..n,attention_state='working',live='running'})
end
result(key('2'),crowded)
assert(grid(60,12):find('2 need you | 0 failed | 0 suspect | 10 working | 10 review'))
result(key('1'),catalog); key('a'); key('Tab')
assert(grid(60,4):find('Enter reports') and grid(60,4):match('q back%s*$'))

local function inventory(k,data,mode,ids,total)
  result(key(k),data)
  for i,id in ipairs(ids) do assert(m.list[i].id==id) end
  for _,width in ipairs({60,80,100,120}) do
    assert(grid(width):find(mode..' ('..#ids..' of '..total..') · [a] all',1,true))
  end
  key('a')
  for _,width in ipairs({60,80,100,120}) do
    assert(grid(width):find('All ('..total..') · [a] '..mode:lower(),1,true))
  end
  assert(#m.list==total)
  key('a'); assert(#m.list==#ids)
end
local queue={tasks={},workers={}}
for i,group in ipairs({'ready','active','needs-review','needs-you','inbox','inventory','inventory'}) do
  queue.tasks[i]={id='t'..i,project='p'..i,title='Task '..i,groups={group},
    status=i==6 and 'deferred' or i==7 and 'closed' or 'open'}
end
queue.workers={{task_id='missing',name='helper',live='running',agent='pi',role='worker',attention_state='working'}}
inventory('2',queue,'Active',{'t4','t3','missing','t2','t1'},8)
inventory('1',{tasks=queue.tasks,projects={{project='p2'},{project='p1'},{project='p4'},{project='p5',unread=1}}},
  'Active',{'p5'},4)
key('a')
assert(grid(120,40):match('p4%s+0%s+0%s+0'),grid(120,40))
key('a')
inventory('4',{housekeeping={
  {id='busy',kind='tab',status='busy',path='',safe_actions={}},
  {id='dirty',kind='workspace',status='dirty',path='/tmp/d',safe_actions={}},
  {id='keep',kind='workspace',status='landed',reason='Jeeves configuration',path='/tmp/k',safe_actions={}},
  {id='idle',kind='tab',status='idle',path='',safe_actions={'close-tab'}},
  {id='empty',kind='session',status='empty',path='',safe_actions={'kill-session'}},
}},'Actionable',{'idle','empty','dirty'},5)
local repos={}
for _,n in ipairs({0,1,5}) do
  local dir='/tmp/r'..n
  table.insert(repos,{path=dir,repo=dir,vcs='git',ahead_count=n,commits={},error='',diff='done',
    push={remote='origin',url='/remotes/demo.git',bookmark='main',ref='refs/heads/main',commit=('c'):rep(40),local_commit=('c'):rep(40),remote_commit=('a'):rep(40),head='HEAD',move=false,count=n,reason=''}})
end
inventory('3',{['local-changes']=repos},'Ahead',{'/tmp/r5','/tmp/r1'},3)

do
  local function item(kind,status,id,action)
    return {kind=kind,status=status,id=id,path=id,summary=id,safe_actions={action}}
  end
  local session=item('session','empty','old','kill-session')
  local tab=item('tab','idle','idle','close-tab')
  local landed=item('workspace','landed','/demo/work','trash-workspace')
  local missing=item('workspace','missing','/demo/lost','forget-workspace')
  local dangling=item('workspace','forgotten','/demo/old','trash-workspace')
  local default=item('workspace','missing','/demo/root','forget-workspace')
  default.summary='default'
  local dirty=item('workspace','dirty','/demo/dirty','trash-workspace')
  local pending=item('workspace','unlanded','/demo/pending','trash-workspace')
  local data={housekeeping={session,tab,landed,missing,dangling,default,dirty,pending}}
  result(key('4'),data)
  key('m'); assert(grid(100):find('2/8 | 1 marked') and grid(100):find('%*%[session'))
  key('p'); key('u'); assert(grid(100):find('2/8') and not grid(100):find('marked'))
  key('t'); assert(grid(100):find('5 marked'))
  key('U'); key('*'); key('Escape'); key('*'); key('q'); assert(not grid(100):find('marked'))
  for i,k in ipairs({'s','t','w'}) do
    key('*'); key(k); assert(grid(100):find((i==3 and 5 or i)..' marked'))
  end
  key('*'); key('!'); assert(not grid(100):find('marked'))
  key('>'); key('p'); key('p')
  for _,reason in ipairs({'default','dirty','unlanded'}) do
    key('m'); assert(grid(100):find('Protected: '..reason) and not grid(100):find('marked'))
    key('n')
  end
  key('*'); key('a')
  for _,cancel in ipairs({'n','Escape'}) do
    key('x'); local review=grid(100,20)
    assert(review:find('5 marked items') and review:find('end empty sessions: 1') and review:find('close idle tabs: 1'))
    assert(review:find('forget missing workspaces: 1') and review:find('trash dangling folders: 1') and review:find('[y/N]',1,true))
    key(cancel); assert(not key('y') and grid(100):find('5 marked'))
  end
  key('x'); grid(100,20)
  local fx=key('y')
  for i,x in ipairs({session,tab,landed,missing,dangling}) do
    assert(grid(80):find('Working '..i..'/5:',1,true))
    assert(not key('x') and not key('g') and not key('1'))
    assert(fx.type=='act' and fx.argv[4]==x.safe_actions[1] and fx.argv[6]==x.id)
    fx=result(fx,x~=tab and {} or nil)
  end
  assert(fx.type=='load' and grid(80):find('Refreshing housekeeping',1,true))
  result(fx,data)
  assert(grid(100):find('4 succeeded, 1 failed, 0 skipped') and grid(100):find('1 marked'))
  key('<'); key('n'); key('n')
  fx=key('g')
  assert(grid(80):find('Refreshing housekeeping',1,true) and not key('x'))
  result(fx,{housekeeping={landed,session}})
  assert(grid(100):find('1/2') and not grid(100):find('marked'))
end

-- Seven forgotten folders and one landed workspace, marked together.
do
  local rows,names={},{'fix-empty-view','mailbox','probes','remove-track-drive','rex-cockpit','rex-links','rex-status'}
  for _,name in ipairs(names) do
    local path='/demo/jeeves/jeeves.v3-'..name
    rows[#rows+1]={kind='workspace',status='forgotten',id=path,path=path,summary='jeeves.v3-'..name,
      repository='/demo/jeeves/jeeves.root',reason='',open_beads=0,safe_actions={'trash-workspace'}}
  end
  rows[#rows+1]={kind='workspace',status='landed',id='/demo/mana/mana.setup',path='/demo/mana/mana.setup',summary='mana.setup',
    repository='/demo/mana/mana.root',reason='',open_beads=0,safe_actions={'trash-workspace'}}
  local data={housekeeping=rows}
  local function review()
    key('x')
    local text=grid(120,24)
    assert(text:find('Execute on 8 marked items: trash dangling folders: 7, forget + trash landed workspaces: 1? [y/N]',1,true))
    return key('y')
  end
  result(key('4'),data)
  key('*'); key('w'); assert(grid(100):find('8 marked'))
  -- Every move fails. Each row keeps its mark and its own reason.
  local fx=review()
  for i,x in ipairs(rows) do
    assert(grid(100):find('Working '..i..'/8: trash workspace '..x.summary,1,true))
    assert(fx.type=='act' and fx.action=='trash-workspace' and fx.target==x.id and fx.forget==(x.status=='landed'))
    assert(table.concat(fx.argv,' ')=='housekeeping act --kind trash-workspace --target '..x.id..' --yes --expect '..x.status..' --json')
    fx=core.reduce(m,{type='result',seq=fx.seq,ok=false,reason='cannot move [path] to [path] (permission denied) '..i})
  end
  result(fx,data)
  local notice=grid(200)
  assert(notice:find('0 succeeded, 8 failed, 0 skipped: jeeves.v3-fix-empty-view: cannot move [path] to [path] (permission denied) 1 | 7 more failed: select a row to read its error',1,true))
  assert(notice:find('8 marked'))
  key('<')
  for i in ipairs(rows) do
    assert(grid(200,24):find('Last attempt failed: cannot move [path] to [path] (permission denied) '..i,1,true))
    key('n')
  end
  -- The retry succeeds for each row and clears the marks and the reasons.
  fx=review()
  for _,x in ipairs(rows) do
    assert(fx.target==x.id)
    fx=result(fx,{})
  end
  result(fx,{housekeeping={}})
  assert(grid(120):find('8 succeeded, 0 failed, 0 skipped',1,true) and not grid(120):find('marked'))
  result(key('g'),data)
  assert(not grid(200,24):find('Last attempt failed',1,true))
end

do
  result(key('1'),catalog)
  key('m'); key('m'); key('x')
  assert(grid(100):find('read projects: 2'))
  local fx=key('y')
  for i,name in ipairs({'urgent','single'}) do
    assert(grid(80):find('Working '..i..'/2: mark all read: '..name,1,true))
    assert(table.concat(fx.argv,' ')=='read '..name..' --all --json')
    fx=result(fx,{})
  end
  result(fx,catalog)
  key('<'); result(key('Enter'),{reports={note(1,'urgent'),note(2,'urgent'),note(3,'urgent')}})
  key('*'); key('a'); key('x')
  assert(grid(100,18):find('read entries: 3'))
  fx=key('y')
  assert(fx.argv[6]=='1' and fx.argv[8]=='rev')
  fx=core.reduce(m,{type='result',seq=fx.seq,ok=true,revision='next'})
  assert(fx.argv[6]=='2' and fx.argv[8]=='next')
  result(result(fx,nil),{reports={note(2,'urgent'),note(3,'urgent')}})
  assert(grid(100):find('1 succeeded, 1 failed, 1 skipped') and grid(100):find('2 marked'))
  result(key('D'),{decisions={note(1,'urgent'),note(2,'urgent')}})
  key('*'); key('a'); key('x')
  assert(grid(100,18):find('read entries: 2'))
  key('n'); key('U')
  for _,r in ipairs(repos) do r.remote=true end
  result(key('3'),{['local-changes']=repos})
  key('m'); key('m'); key('x')
  local review=grid(100,40)
  assert(review:find('/tmp/r5') and review:find('/tmp/r1') and not review:find('/tmp/r0'))
  fx=key('y')
  assert(fx.type=='terminal' and #fx.pushes==2)
  assert(not result(fx,{}) and not grid(100):find('marked'))
  -- The second repository failed. The board names it and counts the first.
  local _,again=core.rpc(m,'pushed',{op=fx.op,done=1,current=0,code=128,stage=2,moved=0})
  result(again,{['local-changes']=repos})
  assert(grid(160):find('Push failed in r1 (exit 128) before the push command ran. Nothing pushed there. Read the split. 1 of 2 pushed.',1,true))
  -- One of two repositories was already current. The board counts only the real push.
  key('*'); key('a'); key('x'); grid(100,40); fx=key('y'); result(fx,{})
  _,again=core.rpc(m,'pushed',{op=fx.op,done=2,current=1,code=0,stage=0,moved=0})
  result(again,{['local-changes']=repos})
  assert(grid(160):find('Pushed 1 repository. 1 was already current.',1,true))
  key('*'); key('a'); key('x'); grid(100,40); fx=key('y'); result(fx,{})
  _,again=core.rpc(m,'pushed',{op=fx.op,done=2,current=0,code=0,stage=0,moved=0})
  result(again,{['local-changes']={}})
  assert(grid(100):find('Pushed 2 repositories.',1,true) and grid(100):find('No local%-only commits'))
end

-- Every board keeps only the chosen project. A name that starts the same,
-- such as jeeves-harness for jeeves, is another project.
do
  local pairs_of={{'jeeves','jeeves-harness'},{'trestle','trestle-int'},{'rem','rem-zig'}}
  local names={}
  for _,pair in ipairs(pairs_of) do names[#names+1]=pair[2]; names[#names+1]=pair[1] end
  local boards={
    {key='1',view='projects',field='project',row=function(n,name) return {project=name,unread=1} end},
    {key='D',view='decisions',field='project',row=function(n,name) return note(n,name) end},
    {key='2',view='tasks',field='project',row=function(n,name)
      return {id='job-'..n,project=name,title='Fix '..name,status='open',groups={'active'}} end},
    {key='3',view='local-changes',field='repo',row=function(n,name)
      local dir='/src/org/'..name..'/'..name..'.root'
      return {path=dir,repo=dir,vcs='git',remote=true,ahead_count=1,commits={},error='',
    push={remote='origin',url='/remotes/demo.git',bookmark='main',ref='refs/heads/main',commit=('c'):rep(40),local_commit=('c'):rep(40),remote_commit=('a'):rep(40),head='HEAD',move=false,count=1,reason=''}} end},
    {key='4',view='housekeeping',field='session',row=function(n,name)
      return {kind='tab',status='idle',path='/tmp/'..name,id='window:'..n,summary='',session=name,
        program='fish',reason='',safe_actions={'close-tab'}} end},
  }
  m,load=core.init({host='local',session='s'})
  result(load,{projects={}})
  -- Local Changes loads a diff preview for the selected row. Answer it.
  local function settle(fx)
    while fx and fx.type=='diff' do fx=core.reduce(m,{type='result',ok=true,seq=fx.seq,summary='none'}) end
  end
  for _,board in ipairs(boards) do
    local data={workers={},projects={}}
    data[board.view]={}
    for n,name in ipairs(names) do
      data[board.view][n]=board.row(n,name)
      data[board.view][#names+n]=board.row(#names+n,name)
    end
    if board.view=='projects' then for n=#names+1,2*#names do data.projects[n]=nil end end
    local per=board.view=='projects' and 1 or 2
    settle(result(key(board.key),data))
    assert(m.view==board.view and #m.list==per*#names,board.view)
    for _,pair in ipairs(pairs_of) do
      for _,name in ipairs(pair) do
        key('/'); key('p')
        assert(#m.picker.items==#names,board.view)
        for c in name:gmatch('.') do key(c) end
        -- The short name sorts first, so Enter never takes the longer one.
        assert(m.picker.items[1].name==name and m.picker.items[1].count==per,board.view..' '..name)
        settle(key('Enter'))
        assert(#m.list==per and #m.filters==1,board.view..' '..name)
        for _,x in ipairs(m.list) do
          local value=x[board.field]
          assert(value==name or value=='/src/org/'..name..'/'..name..'.root',board.view..' kept '..tostring(value))
        end
      end
    end
    key('/'); settle(key('/')); assert(#m.list==per*#names)
    if board.view=='decisions' then result(key('q'),{projects={}}) end
  end
  -- A decision launch with a project uses the same whole-name rule.
  local fx
  m,fx=core.init({host='local',session='s',launch={view='work',command='tasks',project='jeeves'}})
  local data={workers={},tasks={}}
  for n,name in ipairs(names) do data.tasks[n]=boards[3].row(n,name) end
  result(fx,data)
  assert(#m.list==1 and m.list[1].project=='jeeves' and grid(100):find('1/6 [project: jeeves]',1,true))
  -- The reports launch keeps its entries by exact folder name too.
  m,fx=core.init({host='local',session='s',launch={view='reports',command='unread',project='rem',
    task='rem-1.2',target='Jeeves: rem · rem-1.2',needs_you=true}})
  assert(fx.view=='decisions' and fx.project=='rem' and fx.task=='rem-1.2' and fx.needs_you and
    fx.label=='Jeeves: rem · rem-1.2')
  result(fx,{projects={},decisions={note(1,'rem'),note(2,'rem-zig')}})
  assert(#m.list==1 and m.list[1].project=='rem' and grid(100):find('Needs you · rem-1.2',1,true))
  local again=key('g'); assert(again.task=='rem-1.2' and again.label==fx.label)
  result(again,{projects={},decisions={note(1,'rem')}})
  -- D from another board is the plain unread view, without the launch filter.
  result(key('2'),data)
  local plain=key('D'); assert(plain.view=='decisions' and not plain.task and not plain.label)
end
-- One entry in its own tab: a progress update or a decision, found by ID.
-- A reply marks it read, so the tab ends in a confirmation, not an error.
do
  local id=string.rep('ab',32)
  local function open(kind)
    local label='Jeeves: demo · '..(kind=='decisions' and 'decision' or 'progress')..' abababab'
    local fx
    m,fx=core.init({host='local',session='s',launch={view='reports',command='unread',project='demo',
      decisions=true,entry=id,target=label}})
    assert(fx.view=='decisions' and fx.project=='demo' and fx.entry==id and fx.decisions and fx.label==label)
    local x=note(7)
    x.id,x.kind=id,kind
    result(fx,{projects={},decisions={x}})
    assert(#m.list==1 and core.rpc(m,'summary',{}).target==label and core.rpc(m,'summary',{}).selected_id==id)
    return x
  end
  local x=open('progress')
  local page=grid(120,30)
  assert(page:find('One progress update',1,true) and not page:find('Unread & Decisions',1,true))
  assert(page:find('Shipped X') and page:find('r reply (Enter sends)',1,true))
  open('decisions')
  assert(grid(120,30):find('One decision',1,true))
  -- r and Enter send the reply to that entry at once. No row has to be chosen first.
  local send=answer(key('r'),'Use port 8080.')
  assert(send.type=='write' and send.stdin=='Use port 8080.' and
    table.concat(send.argv,' ')=='report reply demo decisions --entry '..id..' --if-revision rev --stdin --json')
  local reload=core.reduce(m,{type='result',seq=send.seq,ok=true,result='saved',notification='pending',
    marked_read=true,remaining=0,entry_id=string.rep('cd',32),revision='next'})
  assert(reload.type=='load' and reload.entry==id and reload.label)
  result(reload,{projects={},decisions={}})
  page=grid(120,30)
  assert(#m.list==0 and not m.stale and m.mode=='list')
  -- A saved receipt is not a delivered one. The board must not claim that the manager has the reply.
  assert(page:find('Reply saved and marked read. Manager review pending.',1,true))
  assert(not page:find('notified') and not page:find('delivered'))
  assert(page:find('Reply saved and marked read. Press q to close this tab.',1,true))
  assert(page:find('One entry',1,true) and not page:find('All caught up') and not page:find('STALE') and
    not page:find('Selection disappeared') and not page:find('Entry missing'))
  -- The tab keeps its title. A second r has nothing to answer, so it only refreshes.
  assert(core.rpc(m,'summary',{}).target and core.rpc(m,'summary',{}).count==0)
  local again=key('r'); assert(again.type=='load' and again.entry==id)
  result(again,{projects={},decisions={}})
  local poll=core.reduce(m,{type='poll'})
  if poll then result(poll,{projects={},decisions={}}) end
  assert(grid(120,30):find('Press q to close this tab',1,true))
  assert(key('q').type=='close')
  -- An entry that another tab or the manager marked read gets a plain statement.
  open('progress')
  result(key('g'),{projects={},decisions={}})
  page=grid(120,30)
  assert(page:find('This entry is read or changed. Press q to close this tab.',1,true) and not page:find('Reply saved'))
  -- A stale revision saves nothing and keeps the draft in the same tab.
  x=open('progress')
  send=answer(key('r'),'keep me')
  core.reduce(m,{type='result',seq=send.seq,ok=false,conflict=true})
  page=grid(120,30)
  assert(page:find('Report changed. Nothing saved.',1,true) and page:find('keep me') and not m.only.replied)
  local newer=note(7)
  newer.id,newer.revision=id,'two'
  result(key('R'),{projects={},decisions={newer}})
  local retry=answer(key('r'),'keep me')
  assert(retry.argv[8]=='two' and retry.stdin=='keep me')
  -- The plain unread board keeps the entry out of Unread and keeps its other rows.
  m,load=core.init(opts)
  local a,b=note(1),note(2)
  result(load,{projects={},decisions={a,b}})
  send=answer(key('r'),'done')
  reload=core.reduce(m,{type='result',seq=send.seq,ok=true,result='saved',notification='pending',marked_read=true,
    entry_id='moved',revision='next'})
  result(reload,{projects={},decisions={b}})
  page=grid(120,30)
  assert(#m.list==1 and m.list[1].id=='2' and not m.only)
  assert(page:find('Reply saved and marked read. Manager review pending.',1,true) and not page:find('Press q to close') and not page:find('notified'))
  -- A reply to an entry in Log moves nothing. The older notice stays.
  send=answer(key('r'),'again')
  reload=core.reduce(m,{type='result',seq=send.seq,ok=true,result='saved',notification='pending',marked_read=false,
    entry_id='2',revision='next'})
  result(reload,{projects={},decisions={b}})
  assert(grid(120,30):find('Reply saved. Manager review pending.',1,true))
end
-- Tab reuse goes by the exact target, not by the short title. Two entries can share a title.
do
  local label='Jeeves: demo · progress abababab'
  local function open(id)
    local key='unread|demo||'..id..'||decisions'
    local fx
    m,fx=core.init({host='local',session='s',launch={view='reports',command='unread',project='demo',
      decisions=true,entry=id,target=label,key=key}})
    local x=note(7)
    x.id=id
    result(fx,{projects={},decisions={x}})
    return key
  end
  local one,two='abababab'..string.rep('1',56),'abababab'..string.rep('2',56)
  local first=open(one)
  local a=core.rpc(m,'summary',{})
  local second=open(two)
  local b=core.rpc(m,'summary',{})
  assert(a.target==b.target and a.key==first and b.key==second and a.key~=b.key)
  -- A reply draft keeps the key and refuses another target, so the draft is safe.
  local prompt=key('r')
  assert(core.rpc(m,'summary',{}).key==second)
  local shown,why=core.rpc(m,'show',{view='reports',command='unread',project='demo',decisions=true,entry=one,target=label,key=first})
  assert(not shown and why:find('Finish the current action') and m.only.entry==two and m.target.id==two)
  local send=answer(prompt,'for the second entry')
  assert(send.argv[6]==two and send.stdin=='for the second entry')
  core.reduce(m,{type='result',seq=send.seq,ok=false,conflict=true})
  assert(core.rpc(m,'summary',{}).key==second and not core.rpc(m,'show',{view='reports',command='unread',entry=one,key=first}))
  key('Escape'); key('y')
  -- An idle board takes the new target and reports its key.
  local ok,fx=core.rpc(m,'show',{view='reports',command='unread',project='demo',decisions=true,entry=one,target=label,key=first})
  assert(ok and fx.entry==one and core.rpc(m,'summary',{}).key==first)
  for _,bad in ipairs({'a b','x;y','unread|demo|\27[31m',string.rep('a',401)}) do
    assert(not core.rpc(m,'show',{view='reports',command='unread',project='demo',key=bad}),bad)
  end
  assert(core.rpc(m,'summary',{}).key==first)
  -- A board that left its launch view is no longer that target.
  result(fx,{projects={},decisions={}})
  result(key('2'),{workers={},tasks={}})
  assert(not core.rpc(m,'summary',{}).key and not core.rpc(m,'summary',{}).target)
end
-- The presentation layer sets m.lanes while it draws Work as the Kanban
-- board. The key sheet and the footer then name the lane keys. The core
-- itself keeps Right and Left for the details, so a plain grid is unchanged.
do
  m,load=core.init({launch={view='work'},host='local',session='s'})
  result(load,{workers={},tasks={{id='a',title='First',groups={'needs-you'},status='open'},
    {id='b',title='Second',groups={'active'},status='open'}}})
  local function footer() return select(2,grid(120,12))[12][1].text end
  assert(not m.lanes and footer():find('n/p  Tab detail') and not footer():find('lane'))
  key('?')
  assert(grid(120,40):find('l/Right forward | h/Left/Backspace back',1,true) and not grid(120,40):find('lane'))
  key('q')
  key('Right'); assert(m.reader and m.pos==1 and footer():find('Tab list'))
  key('Left'); assert(not m.reader and m.pos==1)
  key('l'); assert(m.reader); key('h'); assert(not m.reader)
  m.lanes=true
  assert(footer():find('n/p  h/l lane  Tab detail'))
  key('Tab'); assert(m.reader and footer():find('n/p  Tab board') and not footer():find('h/l lane'))
  key('Shift+Tab'); assert(not m.reader)
  key('?')
  local sheet=grid(120,40)
  assert(sheet:find('Tab/Shift+Tab board/details | h/Left previous lane | l/Right next lane | Backspace back',1,true) and
    not sheet:find('l/Right forward'))
  key('q')
  -- A row chosen by the board keeps the focus on the board.
  key('Tab'); core.select(m,2)
  assert(m.pos==2 and not m.reader)
end
-- C offers what a reader can copy from the details: commands and code, links,
-- the fields of the row, then the whole text. The effect carries only text.
do
  local entry={project='demo',id='c',revision='one',kind='progress',section='unread',text=[[# Run the import
Use `jeeves read demo --all`, then check `status`.
```sh
  make format
    make test

```
~~~
zig build
~~~
See https://example.org/guide and `status` again.]]}
  m,load=core.init(opts); result(load,snapshot(entry))
  assert(grid(100,12):find('C copy'))
  assert(not key('C') and m.mode=='copy')
  local sheet=grid(100,12)
  for _,row in ipairs({'Copy 1/6  Enter or 1-9 copy  C all details  Esc cancel','> 1 command: jeeves read demo --all',
      '  2 code: status','  3 command: make format  (+1 line)','  4 command: zig build',
      '  5 link: https://example.org/guide','  6 details: # Run the import  (+10 lines)'}) do
    assert(sheet:find(row,1,true),row..'\n'..sheet)
  end
  assert(grid(100,12):find('Copy | refreshed') and m.copies[7]==nil and m.copies[6].kind=='details')
  -- A block keeps its lines and its relative indent. A code span in two places is one choice.
  assert(m.copies[3].text=='make format\n  make test' and m.copies[6].text:find('~~~\nzig build\n~~~',1,true))
  -- n and p move the choice, as in every other sheet.
  key('n'); key('n'); key('p'); assert(m.choice==2)
  key('G'); assert(m.choice==6); key('<'); assert(m.choice==1); key('j'); key('Down'); key('k')
  local fx=key('Enter')
  assert(fx.type=='copy' and fx.text=='status' and m.mode=='list' and not m.copies and m.pending=='copy')
  assert(not key('C') and m.mode=='list')
  result(fx,{}); assert(grid(100,12):find('Copied code to clipboard.',1,true) and not m.stale)
  -- A digit copies that choice at once. A digit with no choice keeps the sheet.
  key('C'); assert(not key('9') and m.mode=='copy')
  fx=key('3'); assert(fx.text=='make format\n  make test')
  result(fx,{}); assert(m.notice=='Copied command to clipboard.')
  key('C'); fx=key('5'); assert(fx.text=='https://example.org/guide'); result(fx,{})
  assert(m.notice=='Copied link to clipboard.')
  -- C twice copies the whole text of the details.
  key('C'); fx=key('C')
  assert(fx.text:find('^# Run the import\nUse `jeeves read demo') and fx.text:find('again%.$'))
  result(fx,{}); assert(m.notice=='Copied details to clipboard.')
  -- Esc and q leave the sheet. The keys of the board do not act inside it.
  for _,leave in ipairs({'Escape','q'}) do
    key('C')
    for _,k in ipairs({'x','m','r','L','g','/','?','y','P'}) do assert(not key(k) and m.mode=='copy',k) end
    assert(not key(leave) and m.mode=='list' and not m.copies and m.view=='decisions')
  end
  -- A refusal is a notice. The data stays current.
  key('C'); fx=key('Enter')
  core.reduce(m,{type='result',ok=false,seq=fx.seq,reason='Rex refused the text.'})
  assert(m.notice=='Copy failed: Rex refused the text.' and not m.stale and m.mode=='list')
  -- Control bytes never reach the clipboard.
  result(key('R'),snapshot(question))
  fx=key('C'); assert(fx.type=='copy' and not fx.text:find('[%z\1-\9\11-\31\127]') and fx.text:find('red'))
  result(fx,{}); assert(m.notice=='Copied details to clipboard.')
  -- Stale data can still be copied. No row means nothing to copy.
  m.stale=true; fx=key('C'); assert(fx.type=='copy'); result(fx,{}); m.stale=false
  result(key('R'),{projects={},reports={},decisions={},tasks={},workers={},research={}})
  assert(not key('C') and m.mode=='list' and not grid(100,12):find('C copy'))
end
-- Each board offers the fields of its row.
do
  local function kinds()
    local out={}
    for _,c in ipairs(m.copies) do out[#out+1]=c.kind..'='..c.text:match('^[^\n]*') end
    return table.concat(out,'|')
  end
  m,load=core.init({launch={view='local-changes'},host='local',session='s'})
  result(load,{['local-changes']={{repo='/tmp/demo path',path='/tmp/demo path',vcs='jj',ahead_count=2,
    commits={{id='abcdef01',subject='Ship it'},{id='abcdef02',subject='Fix it'}},error='',remote=true,
    push={remote='origin',url='/remotes/demo.git',bookmark='main',ref='refs/heads/main',commit=('c'):rep(40),local_commit=('b'):rep(40),
      remote_commit=('a'):rep(40),head='@-',move=true,count=2,reason=''}}}})
  core.reduce(m,{type='result',ok=true,seq=m.seq,summary='file | 1 +'})
  key('C')
  -- The copied command runs as pasted: it holds no CHECKED placeholder. The details keep the reviewed plan.
  assert(kinds()=='command=jj bookmark set main -r cccccccc && jj git push --remote origin --bookmark main|'..
    'path=/tmp/demo path|commit=abcdef01|commit=abcdef02|details=# demo path / 2 local commits',kinds())
  assert(m.copies[#m.copies].text:find('jj --at-op=CHECKED git push --remote origin --bookmark main',1,true))
  local fx=key('1'); assert(fx.text=='jj bookmark set main -r cccccccc && jj git push --remote origin --bookmark main'); result(fx,{})
  assert(m.notice=='Copied command to clipboard.')
  key('C'); fx=key('2'); assert(fx.text=='/tmp/demo path'); result(fx,{}); assert(m.notice=='Copied path to clipboard.')
  m,load=core.init({launch={view='housekeeping'},host='local',session='s'})
  result(load,{housekeeping={{kind='workspace',summary='demo.old',status='missing',path='/tmp/demo.old',id='ws:1',
    repository='/tmp/demo',open_beads=0,safe_actions={'forget-workspace'}}}})
  key('C'); assert(kinds():find('^path=/tmp/demo.old|path=/tmp/demo|ID=ws:1|details='),kinds())
  key('Escape')
  m,load=core.init({launch={view='work'},host='local',session='s'})
  result(load,{workers={},tasks={{id='t-1',title='First',groups={'needs-you'},status='open'}}})
  key('C'); assert(kinds():find('^ID=t%-1|details=# First'),kinds())
  local fx=key('Enter'); assert(fx.text=='t-1'); result(fx,{}); assert(m.notice=='Copied ID to clipboard.')
  -- A row with nothing but its text copies that text at once.
  m,load=core.init({launch={view='reports'},host='local',session='s'})
  result(load,{projects={{project='demo',unread=1}}})
  fx=key('C'); assert(fx.type=='copy' and fx.text:find('^# demo\nUnread 1') and m.mode=='list')
end
-- n and p scroll the details in every focus where the list cannot move: in
-- the details pane, and on a list at its first or last row.
do
  local long={}
  for n=1,40 do long[n]='line '..n end
  local function entry(id) return {project='demo',id=id,revision='one',kind='progress',section='unread',text=table.concat(long,'\n')} end
  -- The list row shows the first line as its title. The next match is the top of the details.
  local function top() return grid(60,12):match('line %d+.-line (%d+)') end
  -- One row, as on a decision board: the focus stays on the list and the details scroll.
  m,load=core.init(opts); result(load,snapshot(entry('a')))
  assert(#m.list==1 and not m.reader and top()=='1')
  for _,pair in ipairs({{'n','p'},{'j','k'},{'Down','Up'}}) do
    key(pair[1]); key(pair[1]); assert(top()=='3' and not m.reader and m.pos==1,pair[1])
    key(pair[2]); assert(top()=='2'); key(pair[2]); key(pair[2]); assert(top()=='1' and m.scroll==0,pair[2])
  end
  key('>'); assert(tonumber(top())>30); key('<'); assert(top()=='1')
  key(' '); assert(tonumber(top())>1); key('b'); assert(top()=='1')
  -- Two rows: n moves to the last row first, then scrolls its details. p returns to the first row.
  local two=snapshot(entry('a')); two.decisions[2]=entry('b')
  result(key('R'),two)
  assert(#m.list==2 and m.pos==1)
  key('p'); assert(m.pos==1 and m.scroll==0)
  key('n'); assert(m.pos==2 and m.scroll==0)
  key('n'); key('n'); assert(m.pos==2 and m.scroll==2 and not m.reader)
  key('p'); assert(m.pos==1 and m.scroll==0)
  -- In the details pane the same keys scroll and the row stays.
  key('Tab'); assert(m.reader)
  key('n'); key('n'); key('n'); key('p'); grid(60,12); assert(m.pos==1 and m.scroll==2)
  -- The keys keep their other meanings: a filter keyword, a project filter, a sheet.
  key('Tab'); key('/'); key('n'); assert(m.mode=='filter' and m.editing and m.scroll==0)
  key('Escape'); key('?'); key('n'); assert(m.mode=='help' and m.scroll==1); key('q')
end
-- Every board scrolls its details with n and p.
do
  local text={}
  for n=1,40 do text[n]='row '..n end
  text=table.concat(text,'\n')
  local boards={
    {{view='local-changes'},{['local-changes']={{repo='/tmp/demo',path='/tmp/demo',vcs='git',ahead_count=1,remote=true,error='',
      commits={{id='abcdef01',subject='Ship it'}},push={remote='origin',bookmark='main',count=1,reason=''},diff=text}}}},
    {{view='housekeeping'},{housekeeping={{kind='tab',summary='Done',status='idle',path='',id='tab:1',session='s',
      program='zsh',reason=text,safe_actions={'close-tab'}}}}},
    {{view='work'},{workers={},tasks={{id='t-1',title='First',groups={'needs-you'},status='open',
      task={id='t-1',title='First',description=text,comments={}}}}}},
    {{view='reports',command='unread',decisions=true},{projects={{project='demo',unread=1}},
      decisions={{project='demo',id='a',revision='one',kind='progress',section='unread',text=text}}}},
  }
  for _,board in ipairs(boards) do
    m,load=core.init({launch=board[1],host='local',session='s'})
    result(load,board[2])
    if m.pending then core.reduce(m,{type='result',ok=false,seq=m.seq}) end
    m.notice=''
    for _,focus in ipairs({'list','details'}) do
      if focus=='details' then key('Tab'); assert(m.reader) end
      grid(60,12)
      key('n'); key('n'); key('n'); grid(60,12); assert(m.scroll==3 and m.pos==1,board[1].view..' '..focus)
      key('p'); grid(60,12); assert(m.scroll==2,board[1].view..' '..focus)
      key('<')
    end
  end
end
-- A new home holds no project and no task. Reports and Work say what fills the board.
do
  local none={projects={},reports={},decisions={},tasks={},workers={},research={}}
  m,load=core.init({launch={view='reports'},host='local',session='s'}); result(load,none)
  assert(grid(100):find('No projects yet. Reports appear here when the manager starts work.',1,true),grid(100))
  key('a'); assert(grid(100):find('No projects yet.',1,true))
  m,load=core.init({launch={view='work'},host='local',session='s'}); result(load,none)
  assert(grid(100):find('No tasks yet. File one with jeeves intake, or ask the manager.',1,true),grid(100))
  -- Another group, or a home that has projects, keeps the short labels.
  key('v'); assert(grid(100):find('No work in this group. Press v to switch groups.',1,true))
  m,load=core.init({launch={view='reports'},host='local',session='s'})
  result(load,{projects={{project='demo',unread=0}},reports={},decisions={},tasks={},workers={},research={}})
  assert(grid(100):find('No unread projects. Press a for all.',1,true),grid(100))
end
