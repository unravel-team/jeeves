-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2026 Unravel.tech, Vedang Manerikar
local core = dofile('src/assets/rex/cockpit_core.lua')
local question = {project='demo',id='a',revision='one',kind='decisions',section='unread',
  text='# Question\n> \27[31mred\27[0m\27]52;c;hidden\7\n'..string.rep('界',80)}
local function snapshot(x)
  return {projects={{project='demo'}},reports={},decisions={x},tasks={},workers={},research={}}
end
local opts = {host='local',session='s',home='/home/demo',exe='/bin/jeeves'}
local m,load = core.init(opts)
local function result(fx,data)
  return core.reduce(m,{type='result',ok=data~=nil,seq=fx.seq,data=data,at='12:00'})
end
local function key(k) return core.reduce(m,{key=k}) end
local function grid(width)
  local rows = core.rows(m,width,10)
  local texts = {}
  for _,row in ipairs(rows) do
    local _,wide = row.text:gsub('界','')
    assert(#row.text-wide <= width)
    texts[#texts+1] = row.text
  end
  return table.concat(texts,'\n'),rows
end
result(load,snapshot(question))
local wide,rows = grid(90)
assert(wide:find('decisions') and wide:find(' | ') and wide:find('red'))
assert(rows[2].style=='heading' and rows[3].style=='quote' and not wide:find('\27') and not wide:find('hidden'))
assert(not grid(89):find('red'))
key('Enter'); assert(grid(40):find('red')); key('Escape'); assert(not grid(40):find('red'))
local function answer(fx,draft)
  assert(fx.type=='input')
  core.reduce(m,{type='result',seq=fx.seq,ok=true,draft=draft})
end
answer(key('r'),nil); assert(not key('s'))
answer(key('r'),'cancel'); key('Escape'); assert(not key('s'))
key('m'); assert(grid(80):find('Log')); key('Escape'); assert(not key('y'))
key('m'); local move = key('y'); assert(move.argv[2]=='mark-read' and not key('y'))
local after = result(move,{}); result(after,snapshot())
assert(not core.rpc(m,'summary',{}).selected_id and not key('m'))
local a,b = key('1'),key('2')
result(b,snapshot(question)); result(a,snapshot())
assert(core.rpc(m,'summary',{}).selected_id=='a')
for _,args in ipairs({{view='bogus'},{view='reports',id='a'},{view='tasks',project='other'},
  {view='decisions',send=true},{view='tasks',id=string.rep('a',257)}}) do assert(not core.rpc(m,'show',args)) end
assert(not core.rpc(m,'reply',{}) and not core.rpc(m,'refresh',{body='x'}))
result(key('R'),nil); assert(grid(60):find('STALE') and not key('m') and not key('y'))
assert(not core.rpc(m,'show',{view='decisions',id='a'}))
m,load = core.init(opts); result(load,snapshot(question))
local prompt = key('r')
assert(not core.rpc(m,'show',{view='reports'}) and not core.rpc(m,'refresh',{}))
answer(prompt,'details')
local edit = key('e'); assert(edit.draft=='details')
answer(edit,'updated')
local send = key('s')
assert(send.stdin=='updated' and not key('s'))
core.reduce(m,{type='result',seq=send.seq,ok=false,conflict=true})
assert(grid(80):find('Revision conflict') and grid(80):find('updated') and not key('s'))
local newer = snapshot({project='demo',id='a',revision='two',kind='decisions',section='unread',text='Question'})
result(key('R'),newer); assert(grid(80):find('updated'))
local retry = key('s'); assert(retry.argv[8]=='two' and retry.stdin==send.stdin)
result(result(retry,{}),newer); assert(not key('s') and grid(80):find('Saved for manager review'))
answer(key('r'),'retain')
result(key('s'),nil); result(key('R'),snapshot())
assert(grid(80):find('Target missing') and grid(80):find('retain') and not key('s'))
key('Escape')
local tasks = snapshot()
tasks.tasks={{id='issue',title='work',groups={'active'},owner='operator',assignee='worker',status='open'}}
tasks.workers={{task_id='issue',name='alice',agent='agent',role='worker',live='running',backend='rex',host_id='wrong',session_id='s',window_id='w',block_id='b'}}
result(key('3'),tasks); key('w'); assert(not key('J'))
tasks.workers[1].host_id='local'; result(key('R'),tasks); key('w'); assert(key('J').worker.block_id=='b')
result(key('2'),newer); result(key('3'),tasks); key('w'); result(key('R'),nil); key('w'); assert(not key('J'))
