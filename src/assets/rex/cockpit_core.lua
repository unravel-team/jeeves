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
-- Remove terminal control sequences before measuring or styling any text.
local function clean(s)
  return s:gsub('\27%].-\7',''):gsub('\27[%]PX_^].-\27\\','')
    :gsub('\27%[[0-?]*[ -/]*[@-~]',''):gsub('\194[\128-\159]','')
    :gsub('[%z\1-\8\11-\31\127]',''):gsub('\t','  ')
end
-- A strong marker counts only at a word edge: a line end, whitespace,
-- punctuation or a code slot. x**2 and foo__bar stay literal.
local function edge(c) return c=='' or c:find('[%s%p\1]') end
local function strong(s,mark,inside,keep)
  local out,pos = {},1
  while true do
    local a = s:find(mark,pos,true)
    if not a then break end
    local z = edge(s:sub(a-1,a-1)) and s:find(mark,a+2,true)
    local word = z and edge(s:sub(z+2,z+2)) and s:sub(a+2,z-1):match(inside)
    if word then out[#out+1],pos = s:sub(pos,a-1)..(keep and keep(word) or word),z+2
    else out[#out+1],pos = s:sub(pos,a),a+1 end
  end
  out[#out+1] = s:sub(pos)
  return table.concat(out)
end
local function prose(s)
  -- clean removes control bytes, so these temporary code slots cannot collide.
  local code = {}
  s = clean(s):gsub('`([^`\n]+)`',function(span)
    code[#code+1]=span
    return '\1'..#code..'\1'
  end)
  s = strong(s,'**','^[^*/%s][^*\n]*$')
  s = strong(s,'__','^[^_\n]+$',function(word)
    -- Ambiguous lowercase dunder names are more useful intact.
    return word:match('^[a-z][a-z0-9]*$') and '__'..word..'__' or word
  end)
  return s:gsub('%[([^%]\n]+)%]%(([^%)\n]+)%)','%1 (%2)')
    :gsub('\1(%d+)\1',function(n) return code[tonumber(n)] end)
end
local function report(x)
  local date,label,body = x.text:match('^%s*[%-%*]%s+%*%*(%d%d%d%d%-%d%d%-%d%d)([^*\n]*)%*%*%s*(.*)')
  if not date then return '',x.text end
  label=label:match('^%s*(.-)%s*$')
  return date,label=='' and body or label..' '..body
end
local function size(bytes)
  if bytes < 1024 then return bytes..' B' end
  if bytes < 1048576 then return string.format('%.0f KB',bytes/1024) end
  return string.format('%.1f MB',bytes/1048576)
end
M.size = size
local function basename(x) return x.path:match('[^/]+$') end
local function title(m,x)
  if x.kind then
    local date,body = report(x)
    local project = (m.project or m.view=='decisions') and '' or x.project:sub(1,10)..' '
    return (date~='' and date:sub(6)..' ' or '')..project..prose(body:match('%S[^\n]*') or ''):gsub('^#+%s+','')
  end
  if x.source then return size(x.bytes)..'  '..basename(x) end
  local live = false
  for _,w in ipairs(m.data.workers) do
    if w.task_id==x.id and w.live=='running' then live=true end
  end
  return (live and '* ' or '')..x.id:gsub('^[^%-]+%-','')..' '..x.title
end
local function index_entry(x)
  local text = x.kind and prose(x.text) or x.source and basename(x) or x.id..' '..x.title
  x.search = ((x.project or '')..' '..text):lower()
end
local sections = {'Tasks waiting on you','Decision notes','Progress asks'}
local function section(x)
  return x.groups and 1 or x.kind=='decisions' and 2 or 3
end
-- Sort project groups by their newest row, retaining source order for date ties.
-- Only the presentation index contains headings; pos always counts actual items.
local function arrange(m)
  local display,positions = {},{}
  local function add(x)
    local n = #positions+1
    positions[n],display[#display+1] = #display+1,{index=n,item=x}
  end
  if m.view~='decisions' then
    for _,x in ipairs(m.list) do add(x) end
  else
    local buckets = {{},{},{}}
    for i,x in ipairs(m.list) do
      local bucket = buckets[section(x)]
      bucket[#bucket+1] = {item=x,date=x.updated_at or (x.kind and report(x)) or '',order=i}
    end
    m.list = {}
    for i,bucket in ipairs(buckets) do
      table.sort(bucket,function(a,b)
        if a.date==b.date then return a.order<b.order end
        return a.date>b.date
      end)
      local projects,order = {},{}
      for _,row in ipairs(bucket) do
        local p = row.item.project or 'No project'
        if not projects[p] then projects[p]={}; order[#order+1]=p end
        table.insert(projects[p],row.item)
      end
      display[#display+1]={label=sections[i]..' ('..#bucket..')',style='heading'}
      for _,p in ipairs(order) do
        if not m.project then display[#display+1]={label='  '..p,style='divider'} end
        for _,x in ipairs(projects[p]) do m.list[#m.list+1]=x; add(x) end
      end
    end
  end
  m.display,m.positions = display,positions
end
local function items(m,view,project,filter,group)
  local result = {}
  local query = (filter or ''):lower()
  for _,x in ipairs(m.data[view]) do
    if (not project or x.project == project) and
       (not group or group == 1 or view ~= 'tasks' or find(x.groups,groups[group])) and
       (query=='' or x.search:find(query,1,true)) then
      result[#result+1] = x
    end
  end
  return result
end
local function workers(m,x)
  local list = {}
  for _,w in ipairs(m.data.workers) do
    if w.task_id==x.id then list[#list+1]=w end
  end
  return list
end
local function rebuild(m, preserve, worker)
  if not preserve and not m.saved then m.top=0 end
  local old = current(m)
  m.list = items(m,m.view,m.project,m.filter,m.group)
  arrange(m)
  if preserve and old then
    local n = find(m.list,old.id,'id')
    if n then
      m.pos=n
      m.worker=worker and find(workers(m,current(m)),worker.name,'name') or 0
      return
    end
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
local function refresh(m,poll)
  m.poll=poll
  return issue(m,{type='load',view=m.view,project=m.project,section=m.section,worker=m.link,
    poll=poll,auto=m.auto,catalog=not poll and (not m.at or not m.reset or m.saved~=nil)})
end
function M.init(opts)
  local m = {opts=opts,view='reports',auto=true,section='unread',group=1,filter='',
    seq=0,stale=false,list={},pos=0,scroll=0,worker=0,mode='list',notice='',
    data={reports={},decisions={},tasks={},research={},projects={},workers={}}}
  return m,refresh(m)
end
local function change(m,view)
  m.view,m.auto,m.mode,m.reader,m.section,m.link = view,false,'list',false,'unread',nil
  m.filter,m.group,m.notice,m.reset = '',view=='tasks' and 4 or 1,'',true
  rebuild(m,false)
  return refresh(m)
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
    if not e.draft or not e.draft:find('%S') then
      if m.draft~='' then m.mode='review' else cancel(m) end
      return
    end
    m.mode,m.draft,m.scroll = 'review',e.draft:gsub('[\r\n]+',' '),0
    return
  end
  if not e.ok then
    m.stale,m.notice = true,e.reason or 'Refresh with R before acting.'
    m.load_error=op=='load'
    if m.saved then
      m.notice,m.saved = m.saved.notice..' '..m.notice,nil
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
    m.saved = {notice=m.notice,id=reply and e.entry_id,reader=m.reader,pos=m.pos}
    return refresh(m)
  end
  if op ~= 'load' then return end
  local first = not m.at
  local worker = current(m) and workers(m,current(m))[m.worker]
  for name,entries in pairs(e.data) do
    if find(views,name) then
      for _,x in ipairs(entries) do if not x.search then index_entry(x) end end
    end
    m.data[name]=entries
  end
  m.at,m.stale = e.at,false
  if not m.poll or m.notice=='' or m.load_error then m.notice=e.warning or '' end
  m.load_error=nil
  if m.auto then m.view,m.auto = #m.data.decisions > 0 and 'decisions' or 'reports',false end
  rebuild(m,not first and not m.reset and not m.saved,worker)
  if m.saved then
    select_row(m,find(m.list,m.saved.id,'id') or m.saved.pos)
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
local function move(k,pos,page)
  if k=='j' or k=='Down' then return pos+1 end
  if k=='k' or k=='Up' then return pos-1 end
  if k=='g' then return 0 end
  if k=='G' then return math.huge end
  if k=='PageDown' then return pos+page end
  if k=='PageUp' then return pos-page end
end
local function typed(s,k,text)
  if k=='Backspace' then return (s:gsub('[^\128-\191][\128-\191]*$','')) end
  text = text or (#k==1 and k or nil)
  if text and not text:find('%c') and #s+#text<=128 then return s..text end
  return s
end
local function choices(m,query)
  m.query,m.choices,m.choice,m.project_top = query,{},1,0
  if m.mode=='project' and query=='' then m.choices[1]={title='All projects'} end
  for _,p in ipairs(m.data.projects) do
    if (p.project..' '..(p.title or '')):lower():find(query:lower(),1,true) then
      table.insert(m.choices,p)
      if p.project==m.project then m.choice=#m.choices end
    end
  end
end
local function modal(m,k,text)
  if m.mode=='discard' then
    if k=='y' then cancel(m)
    elseif k=='n' or k=='Escape' then m.mode=m.previous end
    return
  end
  if k=='Escape' then
    if m.draft then m.previous,m.mode=m.mode,'discard'; return end
    if m.mode=='filter' then m.filter=m.original; rebuild(m,false) end
    cancel(m)
    return
  end
  if m.mode=='filter' then
    if k=='Enter' then cancel(m)
    else m.filter=typed(m.filter,k,text); rebuild(m,false) end
    return
  end
  if m.mode=='project' or m.mode=='index' then
    local n = move(k,m.choice,m.page or 1)
    if k=='Enter' then
      local p = m.choices[m.choice]
      if p then m.project=p.project; return change(m,m.view) end
    elseif n and not (m.typing and #k==1) then
      m.choice=math.max(1,math.min(n,#m.choices))
    elseif k=='/' and not m.typing then m.typing=true
    else
      local query = typed(m.query,k,text)
      if query~=m.query then m.typing=query~=''; choices(m,query) end
    end
    return
  end
  if m.mode=='mark' and k=='y' and not m.stale then return send(m,'mark-read') end
  if m.mode=='review' then
    if k=='s' and not m.stale then return send(m,'reply') end
    if k=='e' then return input(m) end
  elseif m.mode=='conflict' and k=='R' then return refresh(m) end
  m.scroll = math.max(0,move(k,m.scroll,m.page or 1) or m.scroll)
end
function M.reduce(m,e)
  if e.type == 'result' then return complete(m,e) end
  local k = e.key or ''
  if m.pending == 'write' or m.saved then return end
  if e.type=='poll' then
    if m.view=='tasks' and not m.pending and m.mode=='list' then return refresh(m,true) end
    return
  end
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
  elseif k == '/' then m.mode,m.original,m.reader = 'filter',m.filter,false
  elseif k=='p' or k=='i' then
    m.mode,m.typing=k=='p' and 'project' or 'index',false
    choices(m,'')
  elseif k == 'u' or k == 'l' then
    if k == 'l' and not m.project then m.notice = 'Choose a project with p first.'; return end
    local fx = change(m,m.view == 'decisions' and 'decisions' or 'reports')
    m.section,m.reset = k == 'l' and 'log' or 'unread',true
    fx.section = m.section
    return fx
  elseif k == 't' and m.view == 'tasks' then
    m.group = m.group % #groups + 1; rebuild(m,false)
  elseif k=='Enter' or k=='Tab' then m.reader = x and not m.reader
  elseif move(k,0,1) then
    if m.reader then m.scroll=math.max(0,move(k,m.scroll,m.page or 1))
    else select_row(m,math.max(1,move(k,m.pos,m.page or 1))) end
  elseif not ({m=true,r=true,o=true,b=true,J=true,w=true})[k] then return
  elseif m.stale then m.notice='Stale data. Refresh with R before acting.'
  elseif not x then m.notice='Select a row first.'
  elseif k=='w' or k=='J' then
    local ws = workers(m,x)
    local w = ws[m.worker]
    if not x.groups then m.notice='Select a task to use workers.'
    elseif #ws==0 then m.notice='No linked worker.'
    elseif k=='w' then m.worker,m.reader,m.scroll=m.worker%#ws+1,true,0
    elseif not w then m.notice='Choose a linked worker with w first.'
    elseif w.live~='running' then m.notice='Worker is not running.'
    elseif w.backend~='rex' or w.host_id~=m.opts.host then m.notice='Worker is not on this Rex host.'
    elseif w.session_id~=m.opts.session then m.notice='Worker is in another session.'
    else return issue(m,{type='jump',worker=w}) end
  elseif k=='m' or k=='r' then
    if not x.kind then m.notice='Select a report entry, not a task or file.'
    elseif k=='m' and x.section~='unread' then m.notice='Already in Log. Only unread entries can move.'
    else
      m.target,m.target_host,m.scroll = x,m.opts.host,0
      if k=='m' then m.mode='mark' else m.draft=''; return input(m) end
    end
  elseif x.source then return issue(m,{type='export',browser=k=='b',item=x})
  elseif not x.groups then m.notice='Select a file in Research (4).'
  elseif not x.project then m.notice='This task has no project.'
  else
    local w = workers(m,x)[m.worker]
    if not w then m.notice='Choose a linked worker with w first.'; return end
    m.project = x.project
    local fx = change(m,'research')
    m.link,fx.worker = w.name,w.name
    return fx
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
  if m.pending or (m.mode~='list' and not (method=='show' and
     (m.mode=='help' or m.mode=='filter' or m.mode=='index' or m.mode=='project'))) then
    return nil,'Finish the current action before switching views.'
  end
  if method == 'refresh' then return {accepted=true},refresh(m) end
  if method ~= 'show' or not find(views,args.view) or
     (args.project and not find(m.data.projects,args.project,'project')) then return nil,'invalid selection' end
  local project = args.project or (not args.id and m.project or nil)
  local list = items(m,args.view,project)
  if args.id and (m.stale or not find(list,args.id,'id')) then return nil,'stale selection' end
  m.project = project
  local fx = change(m,args.view)
  if args.id then
    m.group=1
    rebuild(m,false)
    select_row(m,find(m.list,args.id,'id'))
    m.reset = false
  end
  x = current(m)
  return {view=m.view,selected_id=x and x.id},fx
end

local scalar = '[%z\1-\127\194-\244][\128-\191]*'
local function fallback_width(s)
  local n = 0
  for c in s:gmatch(scalar) do
    local b = c:byte()
    n = n + (b>=228 and b~=239 and 2 or 1)
  end
  return n
end
local function clip(s,width,measure)
  s = clean(s):gsub('\n',' ')
  local cells = measure(s)
  if cells<=width then return s,cells end
  local buf,n = {},0
  for c in s:gmatch(scalar) do
    local w = measure(c)
    if n+w>width then break end
    buf[#buf+1],n=c,n+w
  end
  return table.concat(buf),n
end
local function lines(s,width,measure)
  local out = {}
  for raw in (clean(s)..'\n'):gmatch('([^\n]*)\n') do
    local line = raw:match('^%s*(.-)%s*$')
    if not line:match('^\096\096\096') and not line:match('^~~~') then
      local heading = line:match('^#+%s+(.+)')
      local style = heading and 'heading' or line:match('^>') and 'quote' or 'text'
      line = heading or line
      local bullet = line:match('^[%-%*+]%s')
      local pad = #raw:match('^ *')
      if not bullet then pad=math.max(0,pad-2) end
      local prefix = string.rep(' ',math.min(pad,math.floor(width/2)))
      local indent = prefix..(bullet and width-#prefix>3 and '  ' or '')
      local buf,n = prefix,#prefix
      local function flush()
        out[#out+1] = {text=buf,style=style}
        buf,n = indent,#indent
      end
      for word in line:gmatch('%S+') do
        local w = measure(word)
        if n>#prefix and n+1+w>width then flush()
        elseif n>#prefix then buf,n=buf..' ',n+1 end
        if w<=width-n then buf,n=buf..word,n+w
        else
          for c in word:gmatch(scalar) do
            local cw = measure(c)
            if n+cw>width then flush() end
            if n+cw<=width then buf,n=buf..c,n+cw end
          end
        end
      end
      flush()
    end
  end
  return out
end
local function body(x)
  local date,s = report(x)
  s = s:gsub('^%s*\096\096\096[^\n]*\n',''):gsub('\n[ \t]*\096\096\096[^\n]*','')
  return (date~='' and '# '..date..'\n' or '')..prose(s)
end
local function detail(m,x)
  if not x then return 'No selection' end
  if x.kind then return body(x) end
  if x.source then
    return table.concat({'# '..basename(x),x.path,size(x.bytes)..'  Revision '..x.revision:sub(1,12),
      x.base and (x.base..'..'..x.head) or '', 'o viewer / b export directory'},'\n')
  end
  local rows = {'# '..x.title,x.id..' / '..(x.project or 'No project'),
    x.status..' / '..table.concat(x.groups,', ')}
  if x.updated_at and x.updated_at~='' then
    local zone = x.updated_at:match('Z$') and ' UTC' or x.updated_at:match('[+-]%d%d:%d%d$') or ''
    rows[3]=rows[3]..' / updated '..x.updated_at:sub(1,16):gsub('T',' ')..zone
  end
  if x.labels and #x.labels>0 then rows[#rows+1]='Labels: '..table.concat(x.labels,', ') end
  if x.owner and x.owner~='' then rows[#rows+1]='Owner: '..x.owner end
  if x.assignee and x.assignee~='' then rows[#rows+1]='Assigned: '..x.assignee end
  for n,w in ipairs(workers(m,x)) do
    local here = w.host_id==m.opts.host and w.session_id==m.opts.session
    rows[#rows+1] = (m.worker == n and '> ' or '')..table.concat({
      w.name,w.agent,w.role,w.live,here and 'this session' or 'other session'},', ')
  end
  return table.concat(rows,'\n')
end
local help = [[# Jeeves cockpit
1 Reports | 2 Decisions | 3 Tasks | 4 Research
p project | i index | / filter | u unread | l log
j/k move | Enter/Tab switch | Escape back
PageUp/PageDown scroll | g/G ends | R refresh
m preview mark-read | y confirm | r reply | Enter review | e edit | s send
Attached clients can see and answer the shared reply prompt.
Never type secrets or credentials in a shared Rex session.
Replies add context and a receipt for manager review. No automatic approval, terminal input or VCS commit.
t group | * running worker | w select worker | J local focus | o evidence/view | b browse
No approval or task changes. Running means pane present.]]
local function screen(m)
  if m.mode=='help' then return help..'\nHost: '..m.opts.host end
  if m.mode=='list' or m.mode=='filter' then return detail(m,current(m)) end
  local hint = ({mark='Move this entry to Log? y confirms.',edit='Shared grid: never type secrets or credentials.',
    review='s sends once. e edits. Escape to cancel.',conflict='Check outcome. R reloads.',
    discard='Discard your reply? y / n',sending='Sending...'})[m.mode]
  return hint..'\n'..m.target.project..' / '..m.target.kind..'\n'..
    (m.draft and '# Your reply\n'..m.draft..'\n# In reply to\n' or '')..body(m.target)
end
local function header(m,width,measure)
  local view = m.view:gsub('^%l',string.upper)
  local scope = m.view=='tasks' and groups[m.group] or m.view=='research' and '' or
    (m.section=='log' and 'Log' or 'Unread')
  local status = m.pending=='load' and 'Loading...' or m.stale and 'STALE' or
    'refreshed '..((m.at or ''):match('%d%d:%d%d') or '--:--')
  local filter = m.filter~='' and ' | filter: '..m.filter or ''
  local focus = m.reader and 'Reader' or 'List'
  local left = view..' '..m.pos..'/'..#m.list..' | '
  local right = (scope~='' and ' | '..scope or '')..filter..' | '..focus..' | '..status
  local project = m.project or 'All projects'
  if measure(left..project..right)>width then right=right:gsub('refreshed ','') end
  if measure(left..project..right)>width then right=right:gsub(' | '..focus,'') end
  return left..clip(project,math.max(0,width-measure(left..right)),measure)..right
end
local function footer(m)
  if m.notice~='' then return m.notice,'notice' end
  local hint = ({help='j/k scroll  g/G ends  Esc back',filter='Type to filter  Enter apply  Esc cancel',
    review='s send  e edit  j/k scroll  Esc cancel',discard='Discard reply? y discard  n keep',
    conflict='R reload  j/k scroll  Esc cancel',mark='y move to Log  Esc cancel',
    edit='Shared session: never type secrets or credentials.',sending='Sending...'})[m.mode]
  if hint then return hint,'footer' end
  local actions = m.view=='tasks' and 't group  w worker  J jump' or
    m.view=='research' and 'o view  b browse' or current(m) and current(m).groups and 'w worker  J jump' or 'm mark  r reply'
  return (m.reader and 'Reader: j/k scroll  Tab list' or 'List: j/k move  Enter read')..'  '..actions..'  p project  / filter  ? keys','footer'
end
local function viewport(top,pos,total,page)
  local context = math.min(2,math.floor((page-1)/2))
  return math.max(0,math.min(total-page,math.max(pos-page+context,math.min(top,pos-1-context))))
end
local function project_rows(m,width,measure,add)
  local title = m.mode=='index' and 'Project index' or 'Choose project'
  local counts = 'Unread Decisions Needs you'
  local col = math.max(1,width-#counts-1)
  local function row(text,values,style)
    local label,w = clip(text,col,measure)
    add(label..string.rep(' ',col-w+1)..values,style)
  end
  row(title..(m.typing and ' / '..m.query or ''),counts,'heading')
  m.project_top = viewport(m.project_top,m.choice,#m.choices,m.page)
  for n=1,m.page do
    local i = n+m.project_top
    local p = m.choices[i]
    if p then
      local label = p.title or p.project
      if p.project and label~=p.project then label=label..' ('..p.project..')' end
      row((i==m.choice and '> ' or '  ')..label,p.project and
        string.format('%6d %9d %9d',p.unread,p.decisions,p.needs_you) or '',
        i==m.choice and 'selected' or 'text')
    else add(i==1 and 'No projects match '..m.query or '','text') end
  end
  add('Type to filter  / search  arrows move  PgUp/PgDn  Enter select  Esc back','footer')
end
function M.rows(m,width,height)
  if width<1 or height<1 then return {} end
  local result,measure = {},m.opts.width or fallback_width
  local function add(s,style)
    if #result<height then result[#result+1]={{text=clip(s,width,measure),style=style}} end
  end
  m.page = math.max(1,height-2)
  if m.mode=='index' or m.mode=='project' then
    project_rows(m,width,measure,add)
    return result
  end
  add(header(m,width,measure),'heading')
  local browsing = m.mode=='list' or m.mode=='filter'
  local split = width>=90 and browsing
  local left = split and math.floor(width*0.4) or width
  local display = m.display or {}
  local body_rows = {}
  if split or not browsing or m.reader then
    body_rows = lines(screen(m),split and width-left-3 or width,measure)
  end
  m.scroll = math.min(m.scroll,math.max(0,#body_rows-m.page))
  m.top = viewport(m.top or 0,(m.positions or {})[m.pos] or 1,#display,m.page)
  for n=1,m.page do
    if #result>=height-1 then break end
    local row = {}
    if split or (browsing and not m.reader) then
      local x = display[m.top+n]
      local label,style = '','text'
      if x and x.item then
        local selected = x.index==m.pos
        label = (selected and '> ' or '  ')..title(m,x.item)
        if selected then style=m.reader and 'heading' or 'selected' end
      elseif x then label,style=x.label,x.style end
      if #m.list==0 and n==1 then
        label = m.filter~='' and 'No rows match '..m.filter or
          m.view=='research' and not m.project and 'Choose a project with p.' or
          m.pending and 'Loading...' or 'No rows'
      end
      local text,cells = clip(label,left,measure)
      row[1]={text=text..string.rep(' ',left-cells),style=style}
      if split then row[2]={text=' | ',style=m.reader and 'selected' or 'divider'} end
    end
    if split or #row==0 then row[#row+1]=body_rows[n+m.scroll] or {text='',style='text'} end
    result[#result+1]=row
  end
  add(footer(m))
  return result
end
return M
