-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2026 Unravel.tech, Vedang Manerikar
-- Exercise the exact include printed by setup. No Rex process or network.
local include,wrapper,exe,home = arg[1],arg[2],arg[3],arg[4]
local unread_argv
local actions,blocks = {},{}
local titles={
  jeeves_open='Jeeves: Open Projects',
  jeeves_tasks_board='Jeeves: Open Tasks',
  jeeves_cockpit='Jeeves: Open Cockpit',
}
local ctx = {session_id='s',host_id='h'}
local rev,later = string.rep('abcdef01',8),string.rep('12345678',8)
local function exported(revision) return '/private/evidence/'..revision..'/paper.md' end
local count,window,focus,registered = 0,nil,nil,false
local responses = {
  projects={index={text='| Demo | [progress](demo/progress.md) (1) | New note |'},projects={{documents={'progress','decisions'},project='demo',title='Demo',unread=0,decisions=1,needs_you=0}}},
  unread={entries={{project='demo',kind='decisions',section='unread',revision='rev',id='note',text='Read "this"'}}},
  overview={workers={},tasks={{id='t1',title='Example',project='demo',groups={'active'},owner='op',assignee='agent',status='open'}},warnings={},observed_at='now'},
  artifacts={items={{id='paper',source='research',project='demo',path='research/paper.md',bytes=20,revision=rev},
    {id='progress',project='demo',source='report',path='progress.md',bytes=12,revision=rev},
    {id='decisions',project='demo',source='report',path='decisions.md',bytes=12,revision=rev}}},
  artifact={item={id='paper',revision=rev},viewer_path=exported(rev)},
  read={archived=1},
  report={document={},unread={},log={}},
  ['local-changes']={repositories={{repo='/tmp/demo path',path='/tmp/demo path',vcs='jj',ahead_count=1,
    commits={{id='abcdef01',subject='Ship it'}},error='',remote=true,
    push={remote='origin',url='/remotes/demo.git',bookmark='main',ref='refs/heads/main',commit=('c'):rep(40),local_commit=('b'):rep(40),remote_commit=('a'):rep(40),head='@-',move=true,count=1,reason=''}}}},
  diff={path='/tmp/demo path',summary='file | 1 +'},
  housekeeping={errors={},items={{kind='tab',summary='Done',status='idle',path='',id='tab:1',safe_actions={'close-tab'}}}},
  act={action='close-tab',target='tab:1'},
}
local definition,writes = nil,{}
local failure,commands,timer = nil,{},nil
local batch,denied,moved = nil,false,{}
local extra,new_windows,split = nil,0,nil
local external,open_error={},nil
local has_rex,platform=true,'Darwin'
local tab_label,block_label='Jeeves: Projects',nil
local capture,files,active={},{}
local other,selected_session,board_view,refusal
local shortcut={session_id='s',client_id='desk',block_id='shell',origin='key'}
local queued
local marks_read
local attempts,decline={},{}
local stops,stop_refused={},false
local clients={{client_id='app'}}
local agent={name='reader',role='worker',task_id='job.1',agent='pi',backend='rex',
  live='running',attention_state='needs_you',progress_age=187,phase='attached',pid=42,model='example',
  coordinator='Operator',cwd='/tmp/demo path',host_id='h',session_id='other',window_id='work',block_id='agent',generation=2,agent_session_id='sid-1'}
local function snapshot()
  if not blocks then return {session_id='s'} end
  return {session_id='s',active_window_id='window:w',windows={{window_id='window:w',focused_block_id=active,label=tab_label,layers={{blocks=blocks}}},extra}}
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
  client={queue=function(action,args)
    assert(action=='session.select' and not queued)
    queued=args
  end},
  text={width=width},
  tui={style=function() return function(s) return s end end},
  block_type=function(spec) definition=spec end,
  json={decode=function(key)
    local obj=assert(responses[key]); obj.status=obj.status or 'ok'; obj.schema=obj.schema or 1; return obj
  end},
  action=function(x)
    assert(titles[x.name] and x.title==titles[x.name] and not actions[x.name],x.name)
    actions[x.name]=x.run
  end,
  ui={pick=function() error('No prompt client') end,input=function() error('No prompt client') end},
  call=function(method,args)
    if method=='server.status' then return {host_id='h'} end
    if method=='block_creator.list' then return {creators=registered and {{name='org.jeeves.cockpit',host_id='h',flavors={{flavor='org.jeeves.cockpit.board'}}}} or {}} end
    if method=='session.list' then return {sessions={{session_id='other'},{session_id='s'}}} end
    if method=='client.list' then
      assert(args.kinds[1]=='app' and args.session_id=='s')
      return {clients=clients}
    end
    if method=='client.inspect' then
      if args.client_id=='gone' then return nil,'client_unavailable' end
      if args.client_id=='unsupported' then return {actions={}} end
      return {actions={{name='session.select'}}}
    end
    if method=='client.perform' then
      assert(args.action=='session.select')
      attempts[#attempts+1]=args.client_id
      if refusal or decline[args.client_id] then return nil,refusal or decline[args.client_id] end
      selected_session=args.args
      return {performed_by=args.client_id}
    end
    if method=='block.method' and args.method=='summary' then
      if args.block_id=='local-tasks' then return {view='work'} end
      return {view=args.session_id=='s' and 'reports' or board_view}
    end
    if args.session_id=='other' then
      if method=='session.attach' then return other and {view=other},'session_not_found' end
      assert(method=='session.focus_block')
      focus=args.block_id
      return true
    end
    assert(args.session_id=='s')
    if method=='com.superlogical.terminal.format' then
      local a=args.args
      assert(args.block_id=='live' and a.format=='vt' and a.unwrap and a.trim and a.max_bytes==65536)
      assert(a.area.from.tag=='active' and a.area.from.x==0 and a.area.from.y==0)
      return capture
    end
    if method=='com.superlogical.terminal.pwd' then assert(args.block_id=='live'); return {pwd='file:///project'} end
    if method=='session.attach' then return {view=snapshot()} end
    if method=='session.view' then return snapshot() end
    if method=='session.set_block_label' then
      assert(args.block_id=='one')
      block_label=args.label
      return {}
    end
    if method=='session.set_window_label' then
      assert(args.window_id=='window:w' and #blocks==1)
      tab_label=args.label
      return {}
    end
    if method=='session.new_split' then
      split=args
      local block=args.layout.block
      assert(block.label and block.label~='')
      if block.options.cwd then
        assert(args.direction=='horizontal' and args.side=='after' and args.ratio==nil)
        return {block_ids={'terminal'}}
      end
      if block.flavor=='com.superlogical.viewer.file' or block.options.command then
        assert(args.direction=='vertical' and args.side=='after' and args.ratio==0.25,
          'file viewer must take the bottom 75% of the board')
      end
      if block.flavor=='com.superlogical.viewer.file' then return {block_ids={'image'}} end
      if block.options.command then return {block_ids={'pager'}} end
      blocks[#blocks+1]=browser(block)
      return {block_ids={blocks[#blocks].block_id}}
    end
    if method=='session.new_window' then
      window=args
      new_windows=new_windows+1
      assert(window.window_label and window.layout.block.label)
      if window.window_label=='Jeeves evidence' then
        local panes={browser(window.layout.block)}
        extra={window_id='reader',label=window.window_label,layers={{blocks=panes}}}
      end
      if window.layout.block.flavor=='org.jeeves.cockpit.board' then blocks={board('new')} end
      return {window_id='new-tab',block_ids={'new'}}
    end
    if method=='block.close' then
      for n,b in ipairs(blocks) do
        if b.block_id==args.block_id then table.remove(blocks,n); return {} end
      end
      error('Unknown block')
    end
    assert(method=='session.focus_block'); focus=args.block_id; return true
  end,
  exec=function(argv,options)
    if argv[1]=='/bin/test' then
      assert(#argv==3 and argv[2]=='-f')
      return {ok=files[argv[3]]~=nil,code=0}
    end
    if argv[1]=='/bin/realpath' then
      return {ok=true,code=0,stdout=(argv[2]=='/link' and '/other' or argv[2])..'\n'}
    end
    if argv[1]=='/usr/bin/file' then return {ok=true,code=0,stdout=assert(files[argv[4]])} end
    if argv[1]=='uname' then return {ok=true,code=0,stdout=platform..'\n'} end
    if argv[1]=='/bin/sh' then
      assert(argv[2]=='-c' and (argv[3]=='command -v glow' or argv[3]=='command -v bat' or argv[3]=='command -v rex') and not argv[4])
      local present=argv[3]=='command -v rex' and has_rex
      return {ok=present,code=present and 0 or 1}
    end
    if argv[1]=='rex' or argv[1]=='open' or argv[1]=='xdg-open' then
      external[#external+1]=argv
      if argv[1]=='rex' and open_error then return {ok=false,code=1,stderr=open_error} end
      return {ok=true,code=0}
    end
    assert(argv[1]==exe and argv[#argv-1]=='--home' and argv[#argv]==home and (argv[#argv-2]=='--json' or argv[#argv-2]=='--yes'))
    count=count+1
    commands[#commands+1]=argv[2]
    if failure then return failure end
    if argv[2]=='unread' then unread_argv=table.concat(argv,' ',2,#argv-2) end
    if argv[2]=='worker' then
      -- Every board stop names the worker that the sheet showed, never the name alone.
      assert(#argv==15 and table.concat(argv,' ',3,13)=='stop reader --expect-task job.1 --expect-generation 2 '..
        '--expect-agent-session sid-1 --expect-block agent --json' and options.timeout==60 and not options.stdin)
      stops[#stops+1]=argv[4]
      if stop_refused then
        responses.refused={status='runtime_error',message=stop_refused}
        return {ok=false,code=1,stdout='refused'}
      end
      responses.stopped={name=argv[4],phase='stopped',tab_closed=true}
      responses.overview.workers={}
      return {ok=true,code=0,stdout='stopped'}
    end
    if argv[2]=='tasks' then
      assert(argv[4]=='job.1')
      if argv[3]=='close' then
        assert(argv[5]=='--if-revision' and argv[6]==rev and argv[7]=='--json' and not options.stdin)
        writes[#writes+1]=argv[4]
        return {ok=true,code=0,stdout='skipped'}
      end
      if argv[3]=='reply' then
        assert(argv[5]=='--if-revision' and argv[6]==rev and argv[7]=='--stdin' and options.stdin=='details')
        writes[#writes+1]=options.stdin
        return {ok=true,code=0,stdout='saved'}
      end
      assert(argv[3]=='detail')
      return {ok=true,code=0,stdout='detail'}
    end
    if argv[3]=='reply' or argv[3]=='mark-read' then
      assert(options.timeout==5)
      writes[#writes+1]={cmd=table.concat(argv,' ',2,#argv-2),stdin=options.stdin}
      responses.report.result=options.stdin and 'saved' or 'moved'
      responses.report.notification=options.stdin and 'pending'
      responses.report.marked_read=options.stdin and marks_read or nil
      if options.stdin and marks_read then responses.unread.entries={} end
    else assert(not options.stdin) end
    local key=argv[2]
    if key=='report' and argv[3]=='demo' then responses.report.unread=argv[4]=='decisions' and responses.unread.entries or {} end
    if argv[3]=='diff' then
      assert(argv[4]=='/tmp/demo path'); key='diff'
    elseif argv[3]=='act' then
      if argv[5]=='trash-workspace' and batch then
        local status=assert(batch[argv[7]])
        assert(#argv==13 and table.concat(argv,' ',8,11)=='--yes --expect '..status..' --json')
        if denied then
          responses.denied={status='runtime_error',message='cannot move '..argv[7]..
            ' to /home/demo/.Trash (permission denied); folder left in place, jj forget ran: false'}
          return {ok=false,code=1,stdout='denied'}
        end
        moved[#moved+1]=argv[7]
        responses.act={action='trash-workspace',target=argv[7],forgot=status=='landed',destination='/home/demo/.Trash/item'}
        local left={}
        for _,x in ipairs(responses.housekeeping.items) do
          if x.id~=argv[7] then left[#left+1]=x end
        end
        responses.housekeeping.items=left
        return {ok=true,code=0,stdout='act\n'}
      elseif argv[5]=='trash-workspace' then
        assert(#argv==13 and argv[7]=='/tmp/demo path' and table.concat(argv,' ',8,11)=='--yes --expect landed --json')
        responses.act={action='trash-workspace',target=argv[7],forgot=true,destination='/tmp/.Trash/demo path'}
      else
        assert(#argv==11 and table.concat(argv,' ',2,9)=='housekeeping act --kind close-tab --target tab:1 --yes --json')
      end
      key='act'; responses.housekeeping.items={}
    end
    return {ok=true,code=0,stdout=key..'\n'}
  end,
}
assert((loadstring or load)(include))()
local ok,err=pcall(actions.jeeves_open,ctx)
assert(not ok and err:find('unavailable') and not window)
assert(not pcall(actions.jeeves_open,{session_id='s',server='remote'}))
assert(not pcall(actions.jeeves_open,{session_id='s',host_id='other'}))
registered=true
for name in pairs(titles) do
  local tasks=name=='jeeves_tasks_board'
  local title=tasks and 'Tasks' or 'Projects'
  blocks={board('one'),board('two')}
  local before=new_windows
  focus,selected_session=nil,nil
  assert(actions[name](ctx))
  assert(selected_session.window_id=='new-tab')
  assert(new_windows==before+1 and window.focus and focus=='new')
  assert(window.window_label=='Jeeves: '..title and window.layout.block.label==window.window_label)
  local options=window.layout.block.options
  assert(options.dedicated and options.command==(tasks and 'tasks' or 'projects'))
  assert(options.view==(tasks and 'work' or 'reports') and not options.decisions)
end
local caller={block_id='shell',host_id='h',creator_name='com.superlogical.terminal',flavor='com.superlogical.terminal.shell'}
blocks={caller}
local before_shortcut=new_windows
attempts={}
assert(actions.jeeves_tasks_board(shortcut))
assert(queued and queued.session_id=='s' and queued.window_id=='new-tab' and #attempts==0)
assert(new_windows==before_shortcut+1 and focus=='new' and window.layout.block.options.source_block_id=='shell')
queued=nil
-- Rex can report a session with no windows and no focused block.
blocks=nil
assert(actions.jeeves_tasks_board({session_id='s',origin='key'}))
assert(queued and queued.session_id=='s' and queued.window_id=='new-tab' and #attempts==0)
assert(new_windows==before_shortcut+2 and focus=='new' and not window.layout.block.options.source_block_id)
queued=nil
blocks={caller}
assert(actions.jeeves_cockpit({session_id='s',client_id='desk',block_id='shell'},{}))
assert(window.layout.block.options.command=='projects' and attempts[#attempts]=='desk')
blocks={board('one')}
assert((loadstring or load)(wrapper))()
local paints,hold,step=0
local self={id='one',redraw=function() paints=paints+1 end,options=window.layout.block.options,cache={},state={},after=function(block,delay,callback)
  if delay>=0.05 then timer=callback
  elseif hold then assert(not step); step=callback
  else callback(block) end
end}
extra={window_id='window:w',layers={{blocks={caller}}}}
definition.create(self)
definition.key(self,{key='q'})
assert(focus=='shell' and selected_session.window_id=='window:w' and attempts[#attempts]=='desk')
assert(#blocks==0 and extra.layers[1].blocks[1].block_id=='shell')
extra.window_id='moved'
blocks={board('one')}
self.cache={}
definition.create(self)
focus,selected_session=nil,nil
definition.key(self,{key='q'})
assert(#blocks==0 and not focus and not selected_session)
extra=nil
blocks={board('one')}
self.cache={}
definition.create(self)
local summary=definition.methods.summary.run(self,{})
assert(not summary.stale and summary.view=='reports' and paints>0)
local before=count
local rows={}
local frame={width=100,height=20,print=function(_,x,y,text)
  rows[y]=(x==1 and '' or rows[y])..text
  return x+width(text)
end}
definition.draw(self,frame)
assert(count==before and rows[4]:find('Demo') and rows[4]:find('New note'))
function self:input(prompt)
  return prompt.text..'details'
end
local function keys(...)
  for _,k in ipairs({...}) do definition.key(self,{key=k}) end
end
local function draw()
  definition.draw(self,frame)
  return table.concat(rows,'\n')
end
local function dispatch(view,cmd,project)
  return definition.methods.show.run(self,{session_id='s',host_id='h',command=cmd,view=view,
    decisions=cmd=='unread',needs_you=false,commits=false,project=project or ''})
end
frame.width,frame.height=101,17
assert(draw():find('Demo[^\n]+UNREAD%s+0 '))
frame.width,frame.height=100,20
dispatch('reports','projects','missing')
assert(draw():find('Project not found') and not draw():find('All caught up'))
keys('backspace','shift+m'); assert(draw():find('Archived 1 entry'))
keys('c'); assert(draw():find('Archived 1 closed%-task entry'))
keys('enter')
assert(tab_label=='Jeeves: demo' and block_label==tab_label)
local drilled=draw()
assert(drilled:find('Read "this"'))
dispatch('reports','projects','demo')
drilled=drilled:gsub('q back','q quit')
assert(draw()==drilled)
keys('f'); assert(tab_label=='Jeeves: demo / Files' and block_label==tab_label)
assert(draw():find('progress.md') and draw():find('decisions.md') and draw():find('paper.md'))
keys('backspace'); assert(draw()==drilled)
keys('backspace'); assert(draw():find('Demo'))
assert(dispatch('reports','unread').view=='reports' and paints>1 and draw():find('Read "this"'))
assert(block_label=='Jeeves: Unread' and tab_label==block_label)
-- A decision launch passes its filter to the CLI and keeps its own tab title.
-- Leaving the launch view returns the tab to the ordinary names.
do
  local target='Jeeves: demo · demo-3qm.331'
  local shown=definition.methods.show.run(self,{session_id='s',host_id='h',command='unread',view='reports',
    decisions=true,needs_you=true,commits=false,project='demo',task='demo-3qm.331',
    entry=string.rep('a',64),target=target})
  assert(shown.view=='reports' and block_label==target and tab_label==target)
  assert(unread_argv=='unread demo --decisions --needs-you --task demo-3qm.331 --entry '..string.rep('a',64)..' --json')
  assert(definition.methods.summary.run(self,{}).target==target)
  keys('R'); assert(block_label==target and unread_argv:find('--task demo-3qm.331',1,true))
  for _,bad in ipairs({{task='a b'},{task='-x'},{entry='zz'},{target='Tasks'},{target='Jeeves: a\27[31m'}}) do
    local args={session_id='s',host_id='h',command='unread',view='reports',project='demo'}
    for k,v in pairs(bad) do args[k]=v end
    assert(not pcall(definition.methods.show.run,self,args))
  end
  assert(block_label==target)
  keys('backspace'); assert(block_label=='Jeeves: Projects' and tab_label==block_label)
  assert(not definition.methods.summary.run(self,{}).target)
  dispatch('reports','unread')
  assert(block_label=='Jeeves: Unread' and unread_argv=='unread --decisions --json')
end
do
  local entry=responses.unread.entries[1]
  local original=entry.text
  entry.text='[website](https://example.org/a?q=1&b=2)'
  keys('R','shift+l')
  assert(external[1][1]=='rex' and external[1][2]=='open' and external[1][4]=='https://example.org/a?q=1&b=2')
  files['/sample.png']='image/png'
  files['/page.html']='text/html'
  entry.text='file:///sample.png file:///page.html'
  keys('R','shift+l','enter')
  assert(focus=='image' and split.layout.block.options.path=='/sample.png')
  keys('shift+l','down','enter')
  assert(draw():find('Open with OS default app? [y/N]',1,true))
  keys('n'); assert(#external==1)
  keys('shift+l','down','enter'); draw(); keys('y')
  assert(#external==2 and external[2][4]=='/page.html')
  entry.text=original
  keys('R')
end
blocks[2]={block_id='shell',host_id='h',flavor='com.superlogical.terminal.shell'}
keys('2'); assert(block_label=='Jeeves: Tasks' and tab_label=='Jeeves: Unread')
blocks[2]=nil
tab_label='My shell'
keys('1'); assert(block_label=='Jeeves: Projects' and tab_label=='My shell')
dispatch('reports','unread')
assert(tab_label=='My shell')
-- A mouse handler makes Rex track the mouse, and a drag then selects no text.
assert(not definition.on)
-- C copies with the clipboard call of the block. No Jeeves command and no shell sees the text.
do
  local copied,ran={},count
  function self:copy(text) assert(self.id=='one'); copied[#copied+1]=text end
  keys('shift+c')
  assert(#copied==1 and copied[1]=='Read "this"' and count==ran and draw():find('Copied details to clipboard.',1,true))
  self.copy=function() error('no clipboard') end
  keys('shift+c')
  assert(#copied==1 and draw():find('Copy failed: Rex refused the text.',1,true) and not draw():find('STALE'))
  -- n and p on the one row of this board do not leave it.
  keys('n','p'); assert(definition.methods.summary.run(self,{}).selected_id=='note')
  self.copy=nil
end
local input=self.input
self.input=function() return nil,'no_client' end
keys('r'); assert(draw():find('Connect a Rex client'))
self.input=input
keys('r')
assert(#writes==1 and draw():find('Reply saved'))
keys('m','x')
assert(#writes==2 and not next(self.state))
assert(writes[1].cmd=='report reply demo decisions --entry note --if-revision rev --stdin --json')
assert(writes[1].stdin=='details')
assert(writes[2].cmd=='report mark-read demo decisions --entry note --if-revision rev --json' and not writes[2].stdin)
-- One entry in its own tab. The reply marks it read, and the tab says so and keeps its title.
do
  local id=string.rep('b',64)
  local target='Jeeves: demo · decision bbbbbbbb'
  local saved=responses.unread.entries
  local identity='unread|demo||'..id..'||decisions'
  definition.methods.show.run(self,{session_id='s',host_id='h',command='unread',view='reports',decisions=true,
    needs_you=false,commits=false,project='demo',task='',entry=id,target=target,key=identity})
  -- The summary gives the exact target back. Jeeves reuses a tab by this key, not by its title.
  assert(definition.methods.summary.run(self,{}).key==identity)
  assert(not pcall(definition.methods.show.run,self,{session_id='s',host_id='h',command='unread',view='reports',project='demo',key='a b'}))
  -- The tab was renamed by hand earlier in this file, so only the block label follows.
  assert(block_label==target and unread_argv=='unread demo --decisions --entry '..id..' --json')
  assert(draw():find('One decision',1,true) and draw():find('r reply',1,true))
  marks_read=true
  keys('r')
  assert(#writes==3 and writes[3].stdin=='details' and
    writes[3].cmd=='report reply demo decisions --entry note --if-revision rev --stdin --json')
  local done=draw()
  assert(done:find('Reply saved and marked read. Manager review pending.',1,true) and not done:find('notified'))
  assert(done:find('Press q to close this tab',1,true) and not done:find('STALE') and not done:find('Entry missing'))
  assert(block_label==target and definition.methods.summary.run(self,{}).target==target)
  assert(unread_argv=='unread demo --decisions --entry '..id..' --json')
  assert(definition.methods.summary.run(self,{}).key==identity)
  marks_read,writes[3]=nil,nil
  responses.unread.entries,responses.report.marked_read=saved,nil
  dispatch('reports','unread')
  assert(block_label=='Jeeves: Unread' and draw():find('Read "this"'))
end
self.input=function() blocks={}; return 'lost placement' end
keys('r')
self.input=input
assert(#writes==2 and definition.methods.summary.run(self,{}).stale)
blocks={board('one')}
commands={}
keys('esc','y','1','f','down','down')
assert(commands[1]=='projects' and commands[#commands]=='artifacts')
assert(definition.methods.summary.run(self,{}).selected_id=='paper')
local prior=new_windows
local function file(name,revision,media)
  responses.artifacts.items[1].media=media or 'text/plain'
  responses.artifacts.items[1].path='research/'..name
  responses.artifacts.items[1].revision=revision
  local path='/private/evidence/'..revision..'/'..name
  responses.artifact={item={id='paper',revision=revision},viewer_path=path}
  keys('R')
  return path
end
-- Simulate Rex's login PATH only for terminals that enable the login shell.
local function quote(s) return "'"..s:gsub("'","'\\''").."'" end
local function login(options,dir,command)
  assert(os.getenv('PATH')=='/usr/bin:/bin')
  local argv={}
  for i,v in ipairs(command) do argv[i]=quote(v) end
  local env=options.shell=='none' and '' or 'PATH='..quote(dir)..':/usr/bin:/bin '
  local pipe=assert(io.popen('SHELL=/bin/echo '..env..table.concat(argv,' ')..' 2>&1'))
  local result=pipe:read('*a')
  assert(pipe:close(),result)
  return result
end
local function viewer(b,tool,path)
  local dir=home..'/login-'..tool
  assert(os.execute('mkdir -p '..quote(dir)))
  for _,name in ipairs({'less','bat','glow'}) do
    local file=dir..'/'..name
    local f=assert(io.open(file,'w'))
    f:write('#!/bin/sh\necho '..name..' "$#" "$1" "$2"\n')
    f:close()
    assert(os.execute('chmod +x '..quote(file)))
    if name==tool then break end
  end
  local result=login(b.options,dir,b.options.command)
  assert(result==tool..' 2 '..({glow='-p',bat='--paging=always',less='-R'})[tool]..' '..path..'\n',result)
end
for _,name in ipairs({'one $(false); "x".md','draft.MARKDOWN'}) do
  local path=file(name,rev)
  for _,tool in ipairs({'glow','bat','less'}) do
    focus=nil
    keys('enter')
    assert(split and split.anchor_id=='one' and split.focus and focus=='pager')
    local b=split.layout.block
    assert(b.flavor=='com.superlogical.terminal.shell' and b.options.exit.on_completion and b.options.exit.quick_exit_threshold_ms==0)
    viewer(b,tool,path)
  end
end
local function accept(key)
  keys(key)
  assert(draw():find('Open with OS default app? [y/N]',1,true))
  keys('y')
end
for _,ext in ipairs({'png','JPG','jpeg','webp','gif'}) do
  local name='diagram.'..ext
  local path=file(name,rev,'application/octet-stream')
  local n=#external
  focus=nil
  keys('enter')
  local b=split.layout.block
  assert(split.focus and focus=='image' and b.flavor=='com.superlogical.viewer.file')
  assert(b.options.path==path and b.label=='view: '..name and #external==n)
end
split=nil
for _,ext in ipairs({'html','HTM','svg','pdf','docx','bin'}) do
  local name='draft $x.'..ext
  local path=file(name,rev,ext=='bin' and 'application/octet-stream' or nil)
  local n=#external
  keys('o')
  assert(draw():find('No native Rex viewer for '..name,1,true))
  keys('enter','y')
  assert(#external==n and not split)
  accept('enter')
  local argv=external[#external]
  assert(argv[1]=='rex' and argv[2]=='open' and argv[3]=='--autostart=false' and argv[4]==path and #argv==4)
  assert(draw():find('Opened '..name..' with OS default app',1,true) and not split and new_windows==prior)
end
for _,why in ipairs({'no connected client','NO_CLIENT','No clients connected','No App','client NOT CONNECTED'}) do
  open_error=why
  local count_before=#external
  accept('o')
  assert(#external==count_before+2 and external[#external][1]=='open',why)
end
has_rex,platform=false,'Linux'
accept('o')
assert(external[#external][1]=='xdg-open')
has_rex=true
for _,why in ipairs({'permission denied','no application for this file','invalid path: /private/no client.html'}) do
  open_error=why
  keys('R'); accept('o')
  assert(external[#external][1]=='rex' and draw():find('rex open failed'),why)
  if why=='permission denied' then assert(draw():find(why)) end
end
open_error=nil
for _,ext in ipairs({'zig','txt','json','yaml','lua','excalidraw','diff'}) do
  local path=file('example.'..ext,rev)
  for _,available in ipairs({true,false}) do
    keys('o')
    assert(split.anchor_id=='one' and split.focus and focus=='pager' and new_windows==prior)
    local b=split.layout.block
    viewer(b,available and 'bat' or 'less',path)
  end
end
keys('shift+b')
focus=nil
keys('shift+b')
assert(#blocks==2 and blocks[2].label=='Jeeves evidence/abcdef01abcd' and split.focus)
assert(focus==blocks[2].block_id and new_windows==prior)
file('notes.txt',later)
keys('shift+b')
assert(#blocks==2 and blocks[2].label=='Jeeves evidence/123456781234' and split.focus)
assert(focus==blocks[2].block_id and new_windows==prior)
blocks={board('one'),{block_id='shell',host_id='h',flavor='com.superlogical.terminal.shell'}}
split=nil
keys('shift+b','shift+b')
assert(not split and new_windows==prior+1 and window.window_label=='Jeeves evidence')
assert(window.focus and focus=='browser:Jeeves evidence/123456781234')
blocks={}
local previous=window
definition.key(self,{key='o'})
assert(window==previous and definition.methods.summary.run(self,{}).stale)
blocks={board('one')}
for n=2,20 do
  responses.overview.tasks[n]={id='t'..n,project='demo',title='Example '..n,groups={'active'},
    owner='team',assignee='worker',status='open'}
end
dispatch('local-changes','local-changes')
assert(draw():find('Ship it') and draw():find('file | 1 +',1,true))
frame.width=101
assert(draw():find('Ship it[^\n]+UNPUSHED%s+1 ████████'))
frame.width=100
split=nil
keys('p'); assert(not split)
keys('shift+p'); assert(draw():find('jj bookmark set main -r cccccccc',1,true) and draw():find('/tmp/demo path',1,true))
keys('n','y'); assert(not split)
local function terminal()
  assert(split.anchor_id=='one' and split.focus and focus=='terminal')
  local b=split.layout.block
  assert(b.flavor=='com.superlogical.terminal.shell' and b.options.cwd=='/tmp/demo path')
  assert(b.options.exit.on_completion and b.options.exit.quick_exit_threshold_ms==0)
  assert(b.label==(b.options.command and 'push: demo path' or 'shell: demo path'))
  return b.options.command
end
keys('o'); assert(not terminal())
focus,split='one',nil
keys('shift+p'); draw(); keys('y')
local command=terminal()
local c40,b40,a40=('c'):rep(40),('b'):rep(40),('a'):rep(40)
-- The board, the batch number, then eleven arguments: the whole reviewed plan.
local op=command[7]
assert(command[1]=='/bin/sh' and command[2]=='-c' and command[5]=='s' and command[6]=='one' and op:match('^%d+$'))
local plan={'/tmp/demo path','jj','origin','/remotes/demo.git','main','refs/heads/main',c40,b40,a40,'@-','1'}
for n,value in ipairs(plan) do assert(command[7+n]==value,n) end
assert(#command==18 and not command[3]:find('/tmp/demo path',1,true))
assert(draw():find('Push running in the split. Nothing is pushed until it finishes.',1,true))
-- Stand in for jj, git and rex on the login PATH. State files say where the refs are.
local function tool(name,body)
  local file=assert(io.open(home..'/'..name,'w'))
  file:write('#!/bin/sh\n'..body)
  file:close()
  assert(os.execute('chmod +x '..quote(home..'/'..name)))
end
local function state(name,value)
  if not value then
    local file=io.open(home..'/'..name)
    local text=file and file:read('a') or ''
    if file then file:close() end
    return text
  end
  local file=assert(io.open(home..'/'..name,'w'))
  file:write(value)
  file:close()
end
-- remote is the ref on the remote. tracked is the copy that jj holds. A fetch brings them together.
tool('jj',([[
home=%s
[ "$1" != --ignore-working-copy ] || shift
case "$1" in --at-op=abc123) shift ;; esac
case "$1 $2" in
  'op log') echo abc123 ;;
  'git remote') echo 'upstream /remotes/other.git'; echo 'origin /remotes/demo.git' ;;
  'git fetch') [ ! -e "$home/pushed" ] || [ ! -e "$home/blind" ] || exit 69
    cat "$home/remote" >"$home/tracked" ;;
  'log --no-graph') case "$4" in
      remote_bookmarks*) cat "$home/tracked" ;;
      bookmarks*) cat "$home/bookmark" ;;
      *) cat "$home/parent" ;;
    esac ;;
  'bookmark set') echo "$5" >"$home/bookmark" ;;
  'git push') : >"$home/pushed"
    [ ! -e "$home/reject" ] || exit 9
    [ -e "$home/silent" ] || { cat "$home/bookmark" >"$home/remote"; cat "$home/bookmark" >"$home/tracked"; }
    [ ! -e "$home/lost" ] || exit 75 ;;
esac
]]):format(quote(home)))
-- A jj repository runs jj commands only. Any git command leaves a mark.
tool('git','echo "$@" >>'..quote(home..'/git-called')..'\n')
tool('rex','echo "$@" >>'..quote(home..'/report')..'\n')
local trial={table.unpack(command)}
trial[8]=home
local function attempt(bookmark,parent,remote)
  state('bookmark',bookmark..'\n'); state('parent',parent..'\n'); state('remote',remote..'\n'); state('tracked',a40..'\n')
  os.remove(home..'/report'); os.remove(home..'/pushed')
  local output=login(split.layout.block.options,home,trial)
  return output,state('report')
end
local function sent(done,current,code,stage,moved)
  return ('--autostart=false api call block.method {"session_id":"s","block_id":"one","method":"pushed",'..
    '"args":{"op":%s,"done":%d,"current":%d,"code":%d,"stage":%d,"moved":%d}}\n'):format(op,done,current,code,stage,moved or 0)
end
local fetch='$ jj git fetch --remote origin --branch main\n'
-- The reviewed state holds: jj reads the remote, the bookmark moves, jj pushes at the pinned operation, and the remote confirms the commit.
local output,report=attempt(b40,c40,a40)
assert(output:find(fetch..'$ jj bookmark set main -r '..c40..'\n$ jj --at-op=abc123 git push --remote origin --bookmark main\n'..fetch..
  'Verified: refs/heads/main on origin holds '..c40..'.\n',1,true),output)
assert(report==sent(1,0,0,0) and state('bookmark')==c40..'\n' and state('remote')==c40..'\n',report)
-- The board takes this report once. A second copy, or the report of another batch, changes nothing.
local function deliver(number,done,current,code,stage)
  return pcall(definition.methods.pushed.run,self,{op=number,done=done,current=current,code=code,stage=stage,moved=0})
end
local number=math.tointeger(tonumber(op))
local taken,why=deliver(number+1,1,0,0,0)
assert(not taken and tostring(why):find('stale push result',1,true))
assert(deliver(number,1,0,0,0) and draw():find('Pushed 1 commit to main@origin in demo path.',1,true))
taken,why=deliver(number,1,0,0,0)
assert(not taken and tostring(why):find('stale push result',1,true) and draw():find('Pushed 1 commit',1,true))
-- The remote already holds the commit: the fetch shows it, and neither the move nor the push runs.
output,report=attempt(b40,c40,c40)
assert(output:find(fetch..'Already current: refs/heads/main on origin holds '..c40,1,true) and
  not output:find('$ jj bookmark',1,true) and not output:find('git push --remote',1,true) and
  report==sent(1,1,0,0) and state('bookmark')==b40..'\n',output)
-- Stale state after the review: the bookmark stays and nothing is pushed. Local checks run before the fetch.
for _,case in ipairs({{a40,c40,a40,'Bookmark main is no longer at '..b40},{b40,b40,a40,'@- is no longer '..c40},
    {b40,c40,b40,'refs/heads/main on origin is at '..b40..', not at '..a40..' as reviewed.',true}}) do
  output,report=attempt(case[1],case[2],case[3])
  assert(output:find('Refused: '..case[4],1,true) and not output:find('$ jj bookmark',1,true) and
    not output:find('git push --remote',1,true) and (output:find(fetch,1,true)~=nil)==(case[5]==true) and output:find('\n-l\n',1,true) and
    report==sent(0,0,1,1) and state('bookmark')==case[1]..'\n' and state('remote')==case[3]..'\n',output)
end
-- The remote rejects the push after the bookmark moved. The fetch after it confirms that the remote did not change.
local unchanged='refs/heads/main on origin is still at '..a40..'. The remote did not change. Bookmark main moved to '..c40..' here and stays there.'
state('reject','')
output,report=attempt(b40,c40,a40)
assert(output:find('Not pushed (exit 9): '..unchanged,1,true) and output:find('git push --remote origin --bookmark main\n'..fetch,1,true) and
  report==sent(0,0,9,3,1) and state('bookmark')==c40..'\n' and state('remote')==a40..'\n',output)
os.remove(home..'/reject')
-- jj reports success but the remote does not hold the commit. Only the fetch after the push can tell.
state('silent','')
output,report=attempt(b40,c40,a40)
assert(output:find('Not pushed (exit 0): '..unchanged,1,true) and report==sent(0,0,0,3,1),output)
os.remove(home..'/silent')
-- The remote takes the push and jj ends with an error. The fetch finds the commit, so the split says that it landed.
state('lost','')
output,report=attempt(b40,c40,a40)
assert(output:find('Push landed: the push command failed (exit 75), but refs/heads/main on origin holds '..c40..'.',1,true) and
  not output:find('Nothing pushed',1,true) and report==sent(0,0,75,4,1) and state('remote')==c40..'\n',output)
-- The same, and the fetch after the push fails. The outcome is unknown. The split never says that nothing was pushed.
state('blind','')
output,report=attempt(b40,c40,a40)
assert(output:find('Push outcome unknown (exit 75): cannot read refs/heads/main from origin. Inspect the remote before you retry.',1,true) and
  not output:find('Nothing pushed',1,true) and report==sent(0,0,75,6,1) and state('remote')==c40..'\n',output)
os.remove(home..'/lost'); os.remove(home..'/blind')
assert(state('git-called')=='')
-- A missing rex command does not turn a finished push into a failure.
os.remove(home..'/rex')
for _,name in ipairs({'jj','git','bookmark','parent','remote','tracked','pushed','report'}) do os.remove(home..'/'..name) end
-- The bridge refuses a job that lacks any part of the reviewed plan.
responses['local-changes'].repositories[2]={repo='other',path='/tmp/a; echo never',vcs='git',
  ahead_count=1,commits={},error='',remote=true,
  push={remote='origin',url='/remotes/demo.git',bookmark='main',ref='refs/heads/main',commit=('c'):rep(40),local_commit=('c'):rep(40),remote_commit=('a'):rep(40),head='HEAD',move=false,count=1,reason=''}}
keys('g','shift+8','a','x')
-- The review of two plans is longer than the pane. The board offers y only at its end.
local review=draw()
assert(not review:find('y confirm',1,true) and review:find('Down to review',1,true))
for _=1,3 do keys('pagedown'); review=review..draw() end
assert(review:find('/tmp/a; echo never: 1 commit from main to origin/main',1,true) and draw():find('y confirm',1,true))
keys('y')
command=terminal()
assert(command[19]=='/tmp/a; echo never' and command[20]=='git' and command[26]==c40 and command[28]=='HEAD' and
  command[29]=='' and #command==29 and not command[3]:find('never') and command[7]~=op)
responses['local-changes'].repositories={}
keys('r'); assert(draw():find('No local%-only commits'))
keys('4','x'); assert(draw():find('close%-tab') and draw():find('tab:1'))
hold=true
local function advance()
  local callback=assert(step)
  step=nil
  callback(self)
end
local start=#commands
keys('y','x','g')
assert(draw():find('Working 1/1: close tab') and #commands==start)
advance()
assert(draw():find('Refreshing housekeeping') and #commands==start+1)
advance()
hold=false
assert(not step and #commands==start+2)
assert(draw():find('Done: close tab') and draw():find('No cleanup candidates'))
responses.housekeeping.items={
  {id='window:w',kind='tab',summary='Me',status='idle',path='',safe_actions={'close-tab'}},
  {id='s',kind='session',summary='Here',status='empty',path='',safe_actions={'kill-session'}}}
frame.width=101
keys('g','m'); assert(draw():find('Protected: current or unknown board window'))
assert(draw():find('PROTECTED%s+no safe action') and not draw():find('x review'))
frame.width=100
keys('n','m'); assert(draw():find('Protected: current session'))
keys('shift+8','a','x'); assert(not draw():find('marked') and not draw():find('y confirm'))
local workspace={id='/tmp/demo path',path='/tmp/demo path',kind='workspace',summary='demo',
  status='dirty',safe_actions={},reason='uncommitted edits'}
responses.housekeeping.items={workspace}
keys('r','x'); assert(draw():find('Protected: uncommitted edits'))
focus,split='one',nil
keys('o'); assert(not terminal())
workspace.status,workspace.safe_actions,workspace.reason='landed',{'trash-workspace'},''
keys('r','x'); assert(draw():find('Forget demo path and move to Trash?',1,true))
keys('y'); assert(draw():find('Moved demo path to Trash') and draw():find('No cleanup candidates'))
-- Forgotten folders and a landed workspace, marked together. A refused move
-- names its row. The retry moves every folder.
batch={}
responses.housekeeping.items={}
for i,name in ipairs({'demo.v3-mailbox','demo.v3-probes','demo.v3-rex-links','demo.setup'}) do
  local path='/tmp/'..name
  batch[path]=i==4 and 'landed' or 'forgotten'
  responses.housekeeping.items[i]={id=path,path=path,kind='workspace',summary=name,repository='/tmp/demo.root',
    status=batch[path],safe_actions={'trash-workspace'},reason='',open_beads=0}
end
frame.width=200
denied=true
keys('r','shift+8','w','x')
assert(draw():find('Execute on 4 marked items: trash dangling folders: 3, forget + trash landed workspaces: 1?',1,true))
keys('y')
assert(draw():find('0 succeeded, 4 failed, 0 skipped: demo.v3-mailbox: cannot move [path] to [path] (permission denied); '..
  'folder left in place, jj forget ran: false | 3 more failed: select a row to read its error',1,true))
assert(draw():find('4 marked') and #moved==0)
denied=false
keys('x'); assert(draw():find('Execute on 4 marked items',1,true))
keys('y')
assert(draw():find('4 succeeded, 0 failed, 0 skipped',1,true) and draw():find('No cleanup candidates'))
assert(table.concat(moved,' ')=='/tmp/demo.v3-mailbox /tmp/demo.v3-probes /tmp/demo.v3-rex-links /tmp/demo.setup')
batch=nil
frame.width=100
dispatch('work','status')
definition.draw(self,frame)
local function selected() return definition.methods.summary.run(self,{}).selected_id end
keys('pagedown'); assert(selected()=='t8')
keys('pageup'); assert(selected()=='t1')
definition.key(self,{key='shift+g',text='G'})
assert(selected()=='t20')
keys('shift+,','tab','down'); assert(selected()=='t1')
keys('tab','down'); assert(selected()=='t2')
keys('/','k','z'); assert(not selected())
keys('backspace','esc'); assert(selected()=='t2')
keys('ctrl+k','d','e','m','o','enter')
assert(draw():find('[project: demo]',1,true))
keys('/','/'); assert(selected()=='t1')
-- A wide Work pane is the Kanban board. The arrow keys of Rex select a card
-- in the next lane, and Tab still moves focus to the details.
responses.overview.workers={{task_id='t3',name='alpha',role='worker',agent='pi',attention_state='working',
  host_id='h',session_id='s',window_id='window:w',block_id='live',backend='rex',live='running'}}
frame.width,frame.height=140,30
rows={}
keys('g','shift+,')
local kanban=draw()
assert(kanban:find(' WORKING 1 ') and kanban:find(' QUEUE 19 ') and kanban:find(' DETAILS ') and
  kanban:find('z auto') and kanban:find('h/l lane') and selected()=='t3')
keys('right'); assert(selected()=='t1' and draw():find('Tab detail'))
keys('down','right'); assert(selected()=='t2')
keys('left'); assert(selected()=='t3')
keys('left'); assert(selected()=='t3')
keys('l'); assert(selected()=='t1')
keys('h'); assert(selected()=='t3')
keys('tab'); assert(selected()=='t3' and draw():find('Tab board'))
keys('shift+tab','right'); assert(selected()=='t1' and draw():find('Tab detail'))
-- z leaves the board. Right then moves focus to the details, as in every list.
keys('z'); assert(draw():find('z side') and not draw():find('h/l lane'))
keys('right'); assert(selected()=='t1' and draw():find('Tab list'))
keys('left','z'); assert(draw():find('z stacked') and not draw():find('h/l lane'))
-- A key that arrives before the next frame already uses the new layout.
keys('z','left'); assert(selected()=='t3' and draw():find('z auto') and draw():find('h/l lane'))
responses.overview.workers={}
frame.width,frame.height=100,17
rows={}
keys('g','shift+,'); assert(selected()=='t1')
commands={}
timer(self)
assert(#commands==1 and commands[1]=='overview')
failure={code=2,ok=false}
timer(self)
definition.draw(self,frame)
assert(rows[frame.height]:find('overview failed'))
failure={timed_out=true}
keys('R')
definition.draw(self,frame)
assert(rows[frame.height]:find('timed out'))
failure=nil
keys('R')
assert(not definition.methods.summary.run(self,{}).stale)
responses.overview.workers={{task_id='t1',name='alpha',role='worker',agent='pi',attention_state='working',
  host_id='h',session_id='s',window_id='window:w',block_id='live',backend='rex',live='running'}}
blocks[2]={block_id='live',host_id='h',creator_name='com.superlogical.terminal',flavor='com.superlogical.terminal.shell'}
selected_session=nil
keys('g','<','J')
assert(focus=='live' and selected_session.window_id=='window:w')
focus='one'
responses.overview.workers={}
keys('J')
assert(focus=='one' and definition.methods.summary.run(self,{}).stale)
responses.overview.tasks={{id='job.1',title='Review',groups={'needs-you'},coordinator='Operator',status='open'}}
responses.overview.workers={agent}
responses.overview.coordinators={{role='manager',name='Operator',agent='pi',model='example',live='running',
  phase='running',pid=123,cwd='/tmp',host_id='h',backend='rex',session_id='s',window_id='window:w',block_id='live'}}
responses.detail={task={id='job.1',title='Review',description='Read the [notes](file:///project/brief.md)',
  comments={{author='Lead',created_at='today',text='NEEDS YOU: which version?'},
    {author='Reviewer',created_at='now',text='Result: **Tests passed**'},
    {text='Launch intent: run'}, {text='Launched read-only worker session:uuid'},
    {text='Launch receipt: block:uuid'}, {text='Attempt-2 launch receipt: pid'},
    {text='Launch intent (attempt 2, Pi): worker=w uuid'}, {text='Launch receipt (attempt 2, Pi): worker=w uuid'}}},revision=rev,coordinator='Operator'}
responses.saved={coordinator='Operator',result='saved',notification='queued'}
dispatch('work','tasks')
frame.width,frame.height=101,17
assert(draw():find('Review[^\n]+Q0 NEEDS YOU%s+3m ████████'))
keys('shift+/')
assert(draw():find('queue rank') and draw():find('Enter/J jump') and draw():find('r reply in Beads'))
keys('shift+/')
assert(draw():find('Q0 NEEDS YOU'))
frame.height=16
assert(not draw():find('Q0 NEEDS YOU') and draw():find('Live tab ready'))
frame.width,frame.height=100,33
local task=draw()
assert(not task:find('Q0 NEEDS YOU'))
assert(task:find('Live tab ready') and task:find('Tests passed') < task:find('Read the'))
assert(not task:find('Launch') and not task:find('uuid') and not task:find('Rex:') and not task:find('Directory:'))
keys('i')
task=draw()
assert(task:find('which version?') and task:find('Launch intent') and task:find('Rex: other / work / agent') and task:find('/tmp/demo path'))
keys('i')
files['/project/brief.md']='text/plain'
keys('shift+l')
viewer(split.layout.block,'glow','/project/brief.md')
responses.skipped={id='job.1',result='skipped',reason='live worker running; jump with Enter or stop worker first'}
local sent=#writes
keys('m','x')
assert(draw():find('Close job.1') and draw():find('[y/N]',1,true))
keys('n'); assert(#writes==sent)
keys('x'); draw()
hold=true
keys('y'); assert(draw():find('Working 1/1') and #writes==sent)
hold=false
local resume=step; step=nil; resume(self)
assert(draw():find('Skipped job.1: live worker') and #writes==sent+1)
-- S stops the worker of the marked task. A refusal from jeeves keeps its reason and the worker.
keys('shift+s')
local sheet=draw()
assert(sheet:find('Stop worker reader and close its tab') and sheet:find('reader · job.1 · needs you',1,true) and #stops==0)
keys('n'); assert(#stops==0)
stop_refused='worker foreground changed; refusing signal'
keys('shift+s'); draw(); keys('y')
assert(#stops==1 and draw():find('reader: worker foreground changed; refusing signal',1,true) and draw():find('⚙ reader',1,true))
-- The worker resumed after the sheet. jeeves refuses the old generation, and the board loads the new one.
stop_refused='worker reader changed after it was confirmed (generation is now 3, not 2); nothing stopped'
keys('shift+s'); draw()
agent.generation=3
keys('y')
assert(#stops==2 and draw():find('reader: worker reader changed after it was confirmed (generation is now 3, not 2)',1,true) and
  draw():find('⚙ reader',1,true))
agent.generation=2
keys('g')
-- A worker with no agent session ID cannot be named exactly. The board asks for a refresh and runs nothing.
agent.agent_session_id=nil
keys('g','shift+s')
assert(#stops==2 and draw():find('worker identity incomplete, refresh with g',1,true))
agent.agent_session_id='sid-1'
keys('g')
stop_refused=false
keys('shift+s'); draw(); keys('y')
assert(#stops==3 and draw():find('Stopped reader. Press x to close job.1.',1,true) and not draw():find('⚙ reader',1,true) and
  draw():find('1 marked'))
keys('shift+s'); assert(#stops==3 and draw():find('No worker on the marked rows'))
responses.overview.workers={agent}
keys('g')
keys('shift+u','p')
sent=#writes
keys('r')
assert(writes[sent+1]=='details')
assert(#writes==sent+1 and draw():find('Wake queued for Operator'))
keys('n','enter')
assert(focus=='live' and not draw():find('PID 123'))
keys('i'); assert(draw():find('PID 123')); keys('i')
keys('p')
focus='one'
keys('enter')
assert(draw():find('Rex session unavailable') and focus=='one')
local panes={board('return')}
other={session_id='other',windows={{window_id='work',layers={{blocks=panes}}}}}
keys('g','enter')
assert(draw():find('window or block moved') and focus=='one')
panes[2]={block_id='agent',host_id='h',creator_name='com.superlogical.terminal',flavor='com.superlogical.terminal.shell'}
refusal='Remote Control disabled'
keys('g','enter')
assert(draw():find(refusal) and focus=='one')
keys('shift+j')
assert(draw():find(refusal) and focus=='one')
refusal=nil
clients={{client_id='desk'},{client_id='gone'},{client_id='unsupported'},{client_id='mobile'}}
attempts,decline={},{desk='refused'}
keys('g','shift+j')
assert(table.concat(attempts,',')=='desk,mobile' and selected_session.window_id=='work' and focus=='agent')
assert(draw():find('Some apps did not switch') and draw():find('Remote Control'))
blocks[1].owner='desk'
clients={{client_id='desk'},{client_id='mobile'}}
attempts,decline={},{}
keys('enter')
assert(table.concat(attempts,',')=='desk,mobile' and not draw():find('Some apps did not switch'))
attempts={}
definition.key(self,{key='enter',client_id='mobile'})
assert(table.concat(attempts,',')=='mobile')
attempts={}
definition.key(self,{key='enter',client_id='gone'})
assert(#attempts==0 and draw():find('Rex app unavailable'))
keys('g')
local previous=new_windows
board_view='work'
selected_session,attempts=nil,{}
assert(actions.jeeves_tasks_board(ctx))
assert(table.concat(attempts,',')=='desk,mobile')
attempts={}
local original_blocks=blocks
blocks={caller,board('local-tasks')}
assert(actions.jeeves_tasks_board(shortcut))
assert(queued and queued.session_id=='s' and queued.window_id=='window:w' and focus=='local-tasks')
queued=nil
blocks={caller}
assert(actions.jeeves_tasks_board(shortcut))
assert(queued and queued.session_id=='other' and queued.window_id=='work' and focus=='return')
assert(#attempts==0 and new_windows==previous)
queued=nil
blocks=original_blocks
responses.housekeeping.schema=2
keys('4')
assert(draw():find('Invalid Jeeves response') and definition.methods.summary.run(self,{}).stale)
keys('q')
assert(#blocks==1 and blocks[1].block_id=='live')

local pane={session_id='s',block_id='live'}
local function view(ctx) return actions.jeeves_cockpit(ctx,{view_file=true}) end
active='another'
local valid,reason=pcall(view,pane)
assert(not valid and reason:find('focused local terminal'))
active='live'
assert(not pcall(view,ctx))
assert(not pcall(view,{session_id='s',block_id='other'}))
files={['/project/notes a.md']='text/plain',['/project/src/main.lua']='text/plain',
  ['/diagram.png']='image/png',['/link']='text/plain',['/report.html']='text/html',
  ['/project/draft.pdf']='application/pdf',['/bytes']='application/octet-stream'}
capture.content='/diagram.png\nsrc/main.lua /link\n\27[31mfile:///project/notes%20a.md\27[0m\n/diagram.png'
local choice='1'
rex.ui.pick=function(p)
  assert(#p.items==3 and p.items[1].title=='/diagram.png' and p.items[2].title=='/project/notes a.md')
  assert(p.items[3].title=='/project/src/main.lua')
  return choice
end
selected_session=nil
view(pane)
assert(selected_session.window_id=='new-tab')
assert(window.focus and window.window_label=='View: diagram.png' and focus=='new')
assert(window.layout.block.flavor=='com.superlogical.viewer.file' and window.layout.block.options.path=='/diagram.png')
choice='2'
view(pane)
assert(window.window_label=='Notes: notes a.md')
viewer(window.layout.block,'glow','/project/notes a.md')
choice='3'
view(pane)
viewer(window.layout.block,'bat','/project/src/main.lua')
local before_windows=new_windows
rex.ui.pick=function() active='another'; return '1' end
valid,reason=pcall(view,pane)
assert(not valid and reason:find('focused local terminal') and new_windows==before_windows)
active='live'
rex.ui.pick=function() return nil,'no_client' end
local success,why=pcall(view,pane)
assert(not success and why:find('Connect a Rex client'))
capture.id='partial'
assert(not pcall(view,pane))
capture={content='file://foreign/diagram.png file:///project/%2e%2e/diagram.png /link /directory'}
local value,answer
rex.ui.input=function(p)
  if p.title:find('Server file') then return value end
  assert(p.title:find('Open with OS default app? [y/N]',1,true))
  return answer
end
for _,bad in ipairs({'file://foreign/diagram.png','file:///project/%2e%2e/diagram.png','/link',
    '/directory','../diagram.png','file:///diagram.png%00','file:///diagram.png%0a','file:///diagram.png%ZZ'}) do
  value=bad
  assert(not pcall(view,pane),bad)
end
has_rex,open_error=true,nil
for _,path in ipairs({'/report.html','draft.pdf','/bytes'}) do
  local n=#external
  value,answer=path,'n'
  view(pane); assert(#external==n)
  answer='y'
  view(pane); assert(#external==n+1 and external[#external][4]==(path=='draft.pdf' and '/project/draft.pdf' or path))
end
assert(new_windows==before_windows)
value='src/main.lua'
view(pane)
viewer(window.layout.block,'less','/project/src/main.lua')
