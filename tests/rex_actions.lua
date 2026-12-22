-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2026 Unravel.tech, Vedang Manerikar
-- Exercise the exact include printed by setup. No Rex process or network.
local include,dir,exe,home = arg[1],arg[2],arg[3],arg[4]
local actions,choices,blocks = {},{},{}
local ctx = {session_id='s',host_id='h'}
local count,window,focus,show,registered = 0,nil,nil,nil,false
local responses = {
  projects={index={text='Index'},projects={{project='demo',unread=0,decisions=1}}},
  unread={entries={{project='demo',kind='decisions',section='unread',revision='rev',id='note',text='Read "this"'}}},
  overview={workers={},tasks={{id='t1',title='Example',groups={'active'},owner='op',assignee='agent',status='open'}},warnings={},observed_at='now'},
  artifacts={items={{id='paper',source='research',project='demo',path='research/paper.md',bytes=20,revision='abc'}}},
  artifact={item={id='paper',revision='abc'},viewer_path='/private/evidence/abc'},
  report={document={},unread={},log={}},
}
local definition
local function board(id)
  return {block_id=id,creator_name='org.jeeves.cockpit',flavor='org.jeeves.cockpit.board',host_id='h'}
end
rex = {
  tui={style=function() return function(s) return s end end},
  block_type=function(spec) definition=spec end,
  json={decode=function(key)
    local obj=assert(responses[key]); obj.status='ok'; obj.schema=1; return obj
  end},
  action=function(x) actions[x.name]=x.run end,
  ui={pick=function(prompt)
    local answer=table.remove(choices,1)
    if not answer then return nil,'timeout' end
    for _,item in ipairs(prompt.items) do if item.id==answer then return answer end end
    error('Unexpected choice')
  end,input=function() return table.remove(choices,1) end},
  call=function(method,args)
    if method=='server.status' then return {host_id='h'} end
    if method=='block_creator.list' then return {creators=registered and {{name='org.jeeves.cockpit',host_id='h',flavors={{flavor='org.jeeves.cockpit.board'}}}} or {}} end
    assert(args.session_id=='s')
    if method=='session.view' then return {session_id='s',windows={{window_id='w',layers={{blocks=blocks}}}}} end
    if method=='session.new_window' then
      window=args
      if window.window_label=='Jeeves Cockpit' then blocks={board('new')} end
      return {block_ids={'new'}}
    end
    if method=='block.method' then assert(args.method=='show'); show=args; return true end
    assert(method=='session.focus_block'); focus=args.block_id; return true
  end,
  exec=function(argv,options)
    assert(argv[1]==exe and argv[2]=='--home' and argv[3]==home and not options.stdin and argv[#argv]=='--json')
    count=count+1
    return {ok=true,code=0,stdout=argv[4]}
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
choices={'demo','paper'}; actions.jeeves_reader(ctx)
assert(window.layout.split.before.block.options.working_dir=='/private/evidence')
registered=true; actions.jeeves_decisions(ctx)
assert(window.window_label=='Jeeves Cockpit' and show.args.view=='decisions' and focus=='new')
blocks={board('one'),board('two')}; choices={'two'}; actions.jeeves_open(ctx); assert(focus=='two')
blocks={board('one')}; choices={'t','t1'}; actions.jeeves_filter(ctx)
assert(show.block_id=='one' and show.args.id=='t1' and focus=='one')
dofile(dir..'/cockpit_plugin.lua')
local self={id='one',options=window.layout.block.options,cache={},state={},after=function() end}
definition.create(self)
local summary=definition.methods.summary.run(self,{})
assert(not summary.stale and summary.view=='decisions' and summary.selected_id=='note')
local before=count
local rows={}
local frame={width=100,height=8,print=function(_,x,y,text) assert(x==1); rows[y]=text end}
definition.draw(self,frame)
assert(count==before and rows[2]:find('Read "this"'))
for _,k in ipairs({'r','s','esc','m','y'}) do definition.key(self,{key=k}) end
definition.draw(self,frame)
assert(table.concat(rows):find('mark%-read') and count==before and not next(self.state))
definition.key(self,{key='esc'})
definition.key(self,{key='4'})
assert(definition.methods.summary.run(self,{}).selected_id=='paper')
blocks={}
local previous=window
definition.key(self,{key='o'})
assert(window==previous and definition.methods.summary.run(self,{}).stale)
