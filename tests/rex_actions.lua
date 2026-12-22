-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2026 Unravel.tech, Vedang Manerikar
-- Exercise the exact include printed by setup. No Rex process or network.
local include,wrapper,exe,home = arg[1],arg[2],arg[3],arg[4]
local actions,choices,blocks,titles = {},{},{},{}
local ctx = {session_id='s',host_id='h'}
local rev,later = string.rep('abcdef01',8),string.rep('12345678',8)
local function exported(revision) return '/private/evidence/'..revision..'/paper.md' end
local count,window,focus,show,registered = 0,nil,nil,nil,false
local responses = {
  projects={index={text='Index'},projects={{project='demo',title='Demo',unread=0,decisions=1,needs_you=0}}},
  unread={entries={{project='demo',kind='decisions',section='unread',revision='rev',id='note',text='Read "this"'}}},
  overview={workers={},tasks={{id='t1',title='Example',project='demo',groups={'active'},owner='op',assignee='agent',status='open'}},warnings={},observed_at='now'},
  artifacts={items={{id='paper',source='research',project='demo',path='research/paper.md',bytes=20,revision=rev}}},
  artifact={item={id='paper',revision=rev},viewer_path=exported(rev)},
  report={document={},unread={},log={}},
}
local definition,writes = nil,{}
local failure,commands,timer = nil,{},nil
local extra,new_windows,split,opened = nil,0,nil,nil
local function snapshot()
  return {session_id='s',windows={{window_id='window:w',label='Cockpit',layers={{blocks=blocks}}},extra}}
end
local function preview()
  return {block_id='preview',host_id='h',flavor='com.superlogical.viewer.file',label='Jeeves preview'}
end
local function browser(block)
  return {block_id='browser:'..block.label,host_id='h',flavor=block.flavor,label=block.label}
end
local function board(id)
  return {block_id=id,creator_name='org.jeeves.cockpit',flavor='org.jeeves.cockpit.board',host_id='h'}
end
local function width(text)
  local _,cells=text:gsub('[^\128-\191]','')
  return cells
end
rex = {
  text={width=width},
  tui={style=function() return function(s) return s end end},
  block_type=function(spec) definition=spec end,
  json={decode=function(key)
    local obj=assert(responses[key]); obj.status='ok'; obj.schema=1; return obj
  end},
  action=function(x) actions[x.name]=x.run end,
  ui={pick=function(prompt)
    for _,item in ipairs(prompt.items) do
      assert(not item.title:find('block:') and not item.title:find('window:'))
      titles[item.id]=item.title
    end
    local answer=table.remove(choices,1)
    if not answer then return nil,'timeout' end
    for _,item in ipairs(prompt.items) do if item.id==answer then return answer end end
    error('Unexpected choice')
  end,input=function() return table.remove(choices,1) end},
  call=function(method,args)
    if method=='server.status' then return {host_id='h'} end
    if method=='block_creator.list' then return {creators=registered and {{name='org.jeeves.cockpit',host_id='h',flavors={{flavor='org.jeeves.cockpit.board'}}}} or {}} end
    assert(args.session_id=='s')
    if method=='session.attach' then return {view=snapshot()} end
    if method=='session.view' then return snapshot() end
    if method=='com.superlogical.viewer.open' then
      assert(args.block_id=='preview')
      opened=args.args.items[1].path
      return {}
    end
    if method=='session.new_split' then
      split=args
      blocks[#blocks+1]=args.layout.block.options.working_dir and browser(args.layout.block) or preview()
      return {block_ids={'preview'}}
    end
    if method=='session.new_window' then
      window=args
      new_windows=new_windows+1
      if window.window_label~='Jeeves Cockpit' then
        local panes={preview()}
        if window.layout.split then panes[2]=browser(window.layout.split.before.block) end
        extra={window_id='reader',label=window.window_label,layers={{blocks=panes}}}
      end
      if window.window_label=='Jeeves Cockpit' then blocks={board('new')} end
      return {block_ids={'new'}}
    end
    if method=='block.method' then assert(args.method=='show'); show=args; return true end
    if method=='block.close' then
      for n,b in ipairs(blocks) do
        if b.block_id==args.block_id then table.remove(blocks,n); return {} end
      end
      error('Unknown block')
    end
    assert(method=='session.focus_block'); focus=args.block_id; return true
  end,
  exec=function(argv,options)
    assert(argv[1]==exe and argv[#argv-1]=='--home' and argv[#argv]==home and argv[#argv-2]=='--json')
    count=count+1
    commands[#commands+1]=argv[2]
    if failure then return failure end
    if argv[3]=='reply' or argv[3]=='mark-read' then
      assert(options.timeout==5)
      writes[#writes+1]={cmd=table.concat(argv,' ',2,#argv-2),stdin=options.stdin}
      responses.report.result=options.stdin and 'saved' or 'moved'
      responses.report.notification=options.stdin and 'pending'
    else assert(not options.stdin) end
    return {ok=true,code=0,stdout=argv[2]}
  end,
}
assert((loadstring or load)(include))()
actions.jeeves_choose(ctx); actions.jeeves_filter(ctx); actions.jeeves_open(ctx)
assert(not window and count==0)
assert(not pcall(actions.jeeves_reader,{session_id='s',server='remote'}))
assert(not pcall(actions.jeeves_reader,{session_id='s',host_id='other'}))
assert(not window and count==0)
choices={'reader','demo','decisions'}; actions.jeeves_open(ctx)
assert(window.layout.split.after.block.options.path==home..'/projects/demo/decisions.md')
choices={'demo','progress'}; actions.jeeves_reader(ctx)
assert(new_windows==1 and opened==home..'/projects/demo/progress.md' and focus=='preview')
choices={'demo','paper'}; actions.jeeves_reader(ctx)
assert(new_windows==2 and window.layout.split.before.block.options.working_dir=='/private/evidence/'..rev)
assert(window.layout.split.before.block.label=='Jeeves evidence/abcdef01abcd')
extra=nil
registered=true; actions.jeeves_decisions(ctx)
assert(window.window_label=='Jeeves Cockpit' and show.args.view=='decisions' and focus=='new')
blocks={board('block:one'),board('block:two')}; choices={'block:two'}; actions.jeeves_open(ctx)
assert(focus=='block:two' and titles[focus]:find('Cockpit'))
choices={'bad input'}
local ok,err=pcall(actions.jeeves_filter,ctx)
assert(not ok and err:find('public ID'))
blocks={board('one')}; choices={'t','t1'}; actions.jeeves_filter(ctx)
assert(titles.t1=='t1: Example [active]' and titles.paper:find('20 B'))
assert(show.block_id=='one' and show.args.id=='t1' and focus=='one')
assert((loadstring or load)(wrapper))()
local self={id='one',options=window.layout.block.options,cache={},state={},after=function(_,_,callback) timer=callback end}
definition.create(self)
local summary=definition.methods.summary.run(self,{})
assert(not summary.stale and summary.view=='decisions' and summary.selected_id=='note')
local before=count
local rows={}
local frame={width=100,height=8,print=function(_,x,y,text)
  rows[y]=(x==1 and '' or rows[y])..text
  return x+width(text)
end}
definition.draw(self,frame)
assert(count==before and rows[2]:find('Read "this"'))
function self:input(prompt)
  return prompt.text..'details'
end
local function keys(...)
  for _,k in ipairs({...}) do definition.key(self,{key=k}) end
end
local notes=responses.unread.entries
responses.unread.entries={}
keys('1')
responses.unread.entries=notes
assert(definition.methods.show.run(self,{view='decisions',id='note'}).selected_id=='note')
keys('r','e','s','s','m','y','y')
assert(#writes==2 and not next(self.state))
assert(writes[1].cmd=='report reply demo decisions --entry note --if-revision rev --stdin --json')
assert(writes[1].stdin=='detailsdetails')
assert(writes[2].cmd=='report mark-read demo decisions --entry note --if-revision rev --json' and not writes[2].stdin)
keys('r')
blocks={}
keys('s')
assert(#writes==2 and definition.methods.summary.run(self,{}).stale)
blocks={board('one')}
commands={}
keys('esc','y','4')
definition.draw(self,frame)
assert(#commands==0 and rows[2]:find('Choose a project'))
keys('p','down','enter')
assert(#commands==1 and commands[1]=='artifacts')
assert(definition.methods.summary.run(self,{}).selected_id=='paper')
local prior=new_windows
opened=nil
keys('o','o')
assert(split.anchor_id=='one' and split.focus==false and new_windows==prior)
assert(opened==exported(rev))
keys('b','b')
assert(#blocks==3 and blocks[3].label=='Jeeves evidence/abcdef01abcd' and split.focus==false)
assert(focus=='one' and new_windows==prior)
-- Another revision replaces the packet browser. The cockpit keeps focus.
responses.artifacts.items[1].revision=later
responses.artifact={item={id='paper',revision=later},viewer_path=exported(later)}
keys('R','b')
assert(#blocks==3 and blocks[3].label=='Jeeves evidence/123456781234' and split.focus==false)
assert(focus=='one' and new_windows==prior)
blocks={board('one'),{block_id='shell',host_id='h',flavor='com.superlogical.terminal.shell'}}
opened,split=nil,nil
keys('o','o')
assert(not split and new_windows==prior+1 and window.window_label=='Jeeves evidence')
assert(not window.focus and opened==exported(later))
blocks={}
local previous=window
definition.key(self,{key='o'})
assert(window==previous and definition.methods.summary.run(self,{}).stale)
blocks={board('one')}
for n=2,20 do
  responses.overview.tasks[n]={id='t'..n,project='demo',title='Example '..n,groups={'active'},
    owner='team',assignee='worker',status='open'}
end
keys('3')
definition.draw(self,frame)
local function selected() return definition.methods.summary.run(self,{}).selected_id end
keys('pagedown'); assert(selected()=='t7')
keys('pageup'); assert(selected()=='t1')
definition.key(self,{key='shift+g',text='G'})
assert(selected()=='t20')
keys('g','tab','down'); assert(selected()=='t1')
keys('tab','down'); assert(selected()=='t2')
keys('/','z'); assert(not selected())
keys('backspace','enter'); assert(selected()=='t1')
commands={}
timer(self)
assert(#commands==1 and commands[1]=='overview')
failure={code=2,ok=false}
timer(self)
definition.draw(self,frame)
assert(rows[8]:find('overview failed'))
failure={timed_out=true}
keys('R')
definition.draw(self,frame)
assert(rows[8]:find('timed out'))
failure=nil
keys('R')
assert(not definition.methods.summary.run(self,{}).stale)
