-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2026 Unravel.tech, Vedang Manerikar
-- One transient model per block. reduce mutates it and returns at most one effect.
local M = {}
local views = {'reports','decisions','tasks','research'}
local groups = {'all','needs-you','needs-review','active','ready','inbox'}
local function find(list, value, field)
  for n,x in ipairs(list) do if (field and x[field] or x) == value then return n end end
end
local function current(m) return m.list[m.pos] end
local function select_row(m, n)
  m.pos, m.scroll, m.worker = math.max(0, math.min(#m.list,n)), 0, 0
end
local function title(x)
  if x.kind then return x.project..' '..x.kind..': '..(x.text:match('[^\n]+') or '') end
  if x.source then return x.source..': '..x.path end
  return x.id..' '..x.title
end
local function items(m,view,project,filter,group)
  local result = {}
  for _,x in ipairs(m.data[view]) do
    if (not project or x.project == project) and
       (not group or group == 1 or view ~= 'tasks' or find(x.groups,groups[group])) and
       (not filter or (title(x)..' '..x.id):lower():find(filter:lower(),1,true)) then
      result[#result+1] = x
    end
  end
  return result
end
local function rebuild(m, preserve)
  local old = current(m)
  m.list = items(m,m.view,m.project,m.filter,m.group)
  if preserve and old then
    local n = find(m.list,old.id,'id')
    if n then m.pos,m.worker = n,0; return end
    m.notice = 'Selection disappeared. Choose another row.'
  end
  select_row(m,preserve and 0 or 1)
  m.reader = false
end
local function issue(m,fx)
  m.seq = m.seq + 1
  fx.seq, m.pending = m.seq, fx.type
  return fx
end
local function refresh(m)
  return issue(m,{type='load',view=m.view,project=m.project,section=m.section,worker=m.link})
end
function M.init(opts)
  local m = {opts=opts,view='reports',auto=true,section='unread',group=1,filter='',
    seq=0,stale=true,list={},pos=0,scroll=0,worker=0,mode='list',notice='',
    data={reports={},decisions={},tasks={},research={},projects={},workers={}}}
  return m,refresh(m)
end
local function change(m,view)
  m.view,m.auto,m.mode,m.reader,m.section,m.link = view,false,'list',false,'unread',nil
  m.filter,m.group,m.notice,m.reset = '',1,'',true
  rebuild(m,false)
  return refresh(m)
end
local function workers(m,x)
  local list = {}
  for _,w in ipairs(m.data.workers) do
    if w.task_id == x.id then list[#list+1] = w end
  end
  return list
end
local function command(x,op)
  local argv = {'report',op,x.project,x.kind,'--entry',x.id,'--if-revision',x.revision}
  if op == 'reply' then argv[#argv+1] = '--stdin' end
  argv[#argv+1] = '--json'
  return argv
end
local function cancel(m)
  m.mode,m.draft,m.target,m.target_host,m.notice,m.scroll = 'list',nil,nil,nil,'',0
end
local function input(m)
  m.mode,m.scroll = 'edit',0
  return issue(m,{type='input',draft=m.draft})
end
local function send(m,op)
  local x = m.target
  m.mode = 'sending'
  return issue(m,{type='write',argv=command(x,op),stdin=m.draft,host=m.target_host})
end
local function complete(m,e)
  if not m.pending or e.seq ~= m.seq then return end
  local op = m.pending
  m.pending = nil
  if op == 'input' then
    if not e.draft or not e.draft:find('%S') then cancel(m); return end
    m.mode,m.draft,m.scroll = 'review',e.draft,0
    return
  end
  if not e.ok then
    m.stale,m.notice = true,'Refresh with R before acting.'
    if m.saved then
      m.notice,m.saved = m.saved.notice..' Refresh failed. Press R.',nil
    elseif op == 'write' then
      m.mode = m.draft and 'conflict' or 'list'
      m.notice = e.conflict and 'Revision conflict. R reloads. Nothing saved.' or
        'Write failed or outcome unknown. Check the report before retrying.'
    end
    return
  end
  if op == 'write' then
    local reply = m.draft ~= nil
    cancel(m)
    m.notice = reply and 'Saved for manager review (pending)' or 'Marked read.'
    m.saved = {notice=m.notice,id=reply and e.entry_id,reader=m.reader}
    return refresh(m)
  end
  if op ~= 'load' then return end
  local first = not m.at
  m.data,m.at,m.stale,m.notice = e.data,e.at,false,e.warning or ''
  if m.auto then m.view,m.auto = #m.data.decisions > 0 and 'decisions' or 'reports',false end
  rebuild(m,not first and not m.reset and not m.saved)
  if m.saved then
    select_row(m,find(m.list,m.saved.id,'id') or 1)
    m.reader,m.notice,m.saved = m.saved.reader and current(m) ~= nil,m.saved.notice,nil
  end
  m.reset = false
  if m.mode == 'conflict' then
    local x = current(m)
    if x and x.id == m.target.id and x.project == m.target.project and x.kind == m.target.kind then
      m.target,m.mode,m.scroll = x,'review',0
      m.notice = 'Check the refreshed entry. Review again before sending.'
    else m.notice = 'Target missing. Copy your draft before Escape.' end
  end
end
local function append(m,txt)
  if txt and not txt:find('[%z\1-\8\11-\31\127]') and #m.draft+#txt <= 8192 then
    m.draft = m.draft..txt
  end
end
local function modal(m,k,text)
  if k == 'Escape' then cancel(m); return end
  if m.mode == 'mark' and k == 'y' and not m.stale then return send(m,'mark-read') end
  if m.mode == 'review' then
    if k == 's' and not m.stale then return send(m,'reply') end
    if k == 'e' then return input(m) end
  elseif m.mode == 'conflict' and k == 'R' then return refresh(m)
  elseif m.mode == 'project' then
    if k == 'j' or k == 'Down' then m.choice = math.min(#m.data.projects,m.choice+1)
    elseif k == 'k' or k == 'Up' then m.choice = math.max(0,m.choice-1)
    elseif k == 'Enter' then
      local p = m.data.projects[m.choice]
      m.project,m.reset = p and p.project,true
      return change(m,m.view)
    end
  elseif m.mode == 'filter' then
    if k == 'Backspace' then m.draft = m.draft:gsub('[^\128-\191][\128-\191]*$','')
    elseif k == 'Enter' then
      m.filter = m.draft; cancel(m); rebuild(m,false)
    else append(m,text or (#k == 1 and k or nil)) end
    return
  end
  if k == 'PageDown' then m.scroll = m.scroll+(m.page or 1)
  elseif k == 'PageUp' then m.scroll = math.max(0,m.scroll-(m.page or 1)) end
end
function M.reduce(m,e)
  if e.type == 'result' then return complete(m,e) end
  local k = e.key or ''
  if m.pending == 'write' or m.saved then return end
  if e.type == 'reconnect' then
    m.stale = true
    if m.target then m.mode = m.draft and 'conflict' or 'list' end
    return refresh(m)
  end
  if m.mode ~= 'list' then
    if not m.pending then return modal(m,k,e.text) end
    return
  end
  local x = current(m)
  local view = views[tonumber(k)]
  if view and (not m.pending or view ~= m.view) then return change(m,view) end
  if m.pending then return end
  if k == 's' or k == 'y' then return end
  m.notice = ''
  if k == 'R' then return refresh(m)
  elseif k == 'Escape' then m.reader,m.scroll = false,0
  elseif k == '?' then m.mode,m.scroll = 'help',0
  elseif k == '/' then m.mode,m.draft = 'filter',''
  elseif k == 'p' then m.mode,m.choice,m.scroll = 'project',0,0
  elseif k == 'i' then m.mode,m.scroll = 'index',0
  elseif k == 'u' or k == 'l' then
    if k == 'l' and not m.project then m.notice = 'Choose a project with p first.'; return end
    local fx = change(m,m.view == 'decisions' and 'decisions' or 'reports')
    m.section,m.reset = k == 'l' and 'log' or 'unread',true
    fx.section = m.section
    return fx
  elseif k == 't' and m.view == 'tasks' then
    m.group = m.group % #groups + 1; rebuild(m,false)
  elseif k == 'Enter' or k == 'Tab' then m.reader = x and (k == 'Enter' or not m.reader)
  elseif k == 'j' or k == 'Down' or k == 'k' or k == 'Up' then
    local step = (k == 'j' or k == 'Down') and 1 or -1
    if m.reader then m.scroll = math.max(0,m.scroll+step)
    else select_row(m,math.max(1,m.pos+step)) end
  elseif k == 'PageDown' or k == 'PageUp' or k == 'g' or k == 'G' then
    m.reader = true
    if k == 'G' then m.scroll = math.huge elseif k == 'g' then m.scroll = 0
    else m.scroll = math.max(0,m.scroll+(k == 'PageDown' and 1 or -1)*(m.page or 1)) end
  elseif not x then return
  elseif k == 'w' and x.groups then
    local ws = workers(m,x)
    if #ws > 0 then m.worker,m.reader,m.scroll = m.worker % #ws+1,true,0
    else m.notice = 'No linked worker.' end
  elseif m.stale then return
  elseif k == 'm' and x.section == 'unread' then
    m.mode,m.target,m.target_host,m.scroll = 'mark',x,m.opts.host,0
  elseif k == 'r' and x.kind then
    m.target,m.target_host,m.draft = x,m.opts.host,''
    return input(m)
  elseif k == 'J' and x.groups then
    local w = workers(m,x)[m.worker]
    if w and w.backend == 'rex' and w.live == 'running' and w.host_id == m.opts.host and w.session_id == m.opts.session then
      return issue(m,{type='jump',worker=w})
    end
    m.notice = 'Use w. Only a live local pane in this session can receive focus.'
  elseif k == 'o' or k == 'b' then
    if x.source then return issue(m,{type='export',browser=k=='b',item=x}) end
    if x.groups and x.project then
      local w = workers(m,x)[m.worker]
      if not w then m.notice = 'Choose a linked worker with w first.'; return end
      m.project,m.reset = x.project,true
      local fx = change(m,'research'); m.link,fx.worker = w.name,w.name; return fx
    end
  end
end

-- No text, paths, input or executable options cross the RPC boundary.
function M.rpc(m,method,args)
  if type(args) ~= 'table' then return nil,'object required' end
  for key,value in pairs(args) do
    if method ~= 'show' or not (key == 'view' or key == 'project' or key == 'id') or
       type(value) ~= 'string' or #value == 0 or #value > 256 or value:find('%c') then return nil,'invalid argument' end
  end
  local x = current(m)
  if method == 'summary' then
    local counts = {}
    for _,v in ipairs(views) do counts[v] = #m.data[v] end
    return {view=m.view,selected_id=x and x.id,stale=m.stale,counts=counts}
  end
  if m.mode ~= 'list' or m.pending then return nil,'busy' end
  if method == 'refresh' then return {accepted=true},refresh(m) end
  if method ~= 'show' or not find(views,args.view) or
     (args.project and not find(m.data.projects,args.project,'project')) then return nil,'invalid selection' end
  local list = items(m,args.view,args.project)
  if args.id and (m.stale or not find(list,args.id,'id')) then return nil,'stale selection' end
  m.project = args.project
  local fx = change(m,args.view)
  if args.id then select_row(m,find(m.list,args.id,'id')); m.reset = false end
  x = current(m)
  return {view=m.view,selected_id=x and x.id},fx
end

-- Consume whole UTF-8 scalars. Reserve two cells for wide or ambiguous glyphs.
-- Drop control strings as a unit, including OSC hyperlinks and clipboard requests.
local function clean(s)
  return s:gsub('\27%].-\7',''):gsub('\27[%]PX_^].-\27\\','')
    :gsub('\27%[[0-?]*[ -/]*[@-~]',''):gsub('\194[\128-\159]','')
    :gsub('[%z\1-\8\11-\31\127]',''):gsub('\t','  ')
end
local function lines(s,width,wrap)
  local out = {}
  for line in (clean(s)..'\n'):gmatch('([^\n]*)\n') do
    local style = line:match('^#') and 'heading' or line:match('^>') and 'quote' or 'text'
    local buf,size = {},0
    local function flush()
      out[#out+1] = {text=table.concat(buf),cells=size,style=style}
      buf,size = {},0
    end
    for c in line:gmatch('[%z\1-\127\194-\244][\128-\191]*') do
      local n = #c == 1 and 1 or 2
      if size+n > width then
        if not wrap then break end
        if size > 0 then flush() end
      end
      if n <= width then buf[#buf+1],size = c,size+n end
    end
    flush()
  end
  return out
end
local function clip(s,width) return lines(s:gsub('\n',' '),width,false)[1] end
local function detail(m,x)
  if not x then return 'No selection' end
  if x.kind then return x.text end
  if x.source then
    return table.concat({x.source..' '..x.path,x.bytes..' bytes',x.revision,
      x.base and (x.base..'..'..x.head) or '', 'o viewer / b export directory'},'\n')
  end
  local rows = {title(x),x.status..' / '..table.concat(x.groups,', '),
    'Owner: '..x.owner..' / assigned: '..x.assignee,'Observed: '..m.at}
  for n,w in ipairs(workers(m,x)) do
    rows[#rows+1] = (m.worker == n and '> ' or '')..table.concat({
      w.name,w.agent,w.role,w.live,w.host_id or '?',w.session_id,w.window_id,w.block_id},' ')
  end
  return table.concat(rows,'\n')
end
local help = [[1 Reports  2 Decisions  3 Tasks  4 Research
p project  / filter  i index  u unread  l log
j/k move  Enter read  Tab switch  Escape back
PageUp/PageDown scroll  g/G ends  R refresh
m preview mark-read  y confirm  r reply  Enter review  e edit  s send
Rex self:input uses the block grid. Attached clients can see and answer.
Never type secrets or credentials in a shared Rex session.
> <operator> (via another agent): adds context and a durable operator-replies
receipt for manager review. No automatic approval, terminal input or VCS commit.
t group  w worker  J local focus  o evidence/view  b browse
No approval or task changes. Running means pane present.]]
local function screen(m)
  local mode = m.mode
  if mode == 'help' then return help end
  if mode == 'index' then return m.data.index and m.data.index.text or 'No index' end
  if mode == 'filter' then return 'Filter: '..m.draft end
  if mode == 'project' then
    local choices = {}
    for n=0,#m.data.projects do
      choices[#choices+1] = (n == m.choice and '> ' or '  ')..(n == 0 and 'All' or m.data.projects[n].project)
    end
    return table.concat(choices,'\n')
  end
  if mode == 'list' then return detail(m,current(m)) end
  local hint = ({mark='Move this entry to Log? y confirms.',edit='Shared grid: never type secrets or credentials.',
    review='s sends once. e edits. Escape discards.',conflict='Check outcome. R reloads.',sending='Sending...'})[mode]
  return hint..'\n'..m.target.project..' / '..m.target.kind..'\n'..
    (m.draft and '# Draft\n'..m.draft..'\n' or '')..m.target.text
end
function M.rows(m,width,height)
  if width < 1 or height < 1 then return {} end
  local result = {}
  local function add(row)
    if #result < height then result[#result+1] = row end
  end
  local status = (m.stale and 'STALE ' or '')..(m.pending == 'load' and 'Loading ' or '')
  add(clip(status..m.view..' '..(m.project or '*')..' '..m.section..' '..groups[m.group]..
    ' '..m.opts.host..' '..m.opts.home..' '..(m.at or '-'),width))
  m.page = math.max(1,height-2)
  local split = width >= 90 and m.mode == 'list'
  local left = split and math.floor(width*0.35) or 0
  local body = lines(screen(m),split and width-left-3 or width,true)
  if m.mode == 'project' then m.scroll = math.max(0,m.choice-m.page+1) end
  m.scroll = math.min(m.scroll,math.max(0,#body-m.page))
  local start = math.max(0,m.pos-m.page)
  for n=1,m.page do
    local row = body[n+m.scroll] or {text='',style='text'}
    if split or (m.mode == 'list' and not m.reader) then
      local x = m.list[start+n]
      local label = x and ((start+n == m.pos and '> ' or '  ')..title(x)) or ''
      local col = clip(label,split and left or width)
      if split then row.text = col.text..string.rep(' ',left-col.cells)..' | '..row.text
      else row = col end
    end
    add({text=row.text,style=row.style})
  end
  add(clip(m.notice ~= '' and m.notice or (m.mode..'  ? keys  R refresh  Escape back'),width))
  return result
end
return M
