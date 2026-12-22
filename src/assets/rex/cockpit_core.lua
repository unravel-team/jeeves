-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2026 Unravel.tech, Vedang Manerikar
-- One transient model per block. reduce mutates it and returns at most one effect.
local M = {}
local views = {'projects','tasks','local-changes','housekeeping'}
local public = {projects='reports',decisions='reports',reports='reports',research='reports',tasks='work'}
local function view_name(m) return public[m.view] or m.view end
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

local function words(s) return (s:gsub('[_-]',' ')) end
local function basename(x) return x.path:match('[^/]+$') end
local function item_label(x)
  if x.summary and x.summary~='' then return x.summary end
  if x.path and x.path~='' then return basename(x) end
  if x.session and x.session~='' then return x.session end
  return x.id or x.kind
end
local function title(m,x)
  if m and m.view=='projects' then
    local label=x.title or x.project
    return (x.attention and 'Needs you · ' or x.active and 'Active · ' or '')..label..(label~=x.project and ' ('..x.project..')' or '')
  end
  if x.document then return x.document..'.md' end
  if x.repo then return basename(x)..'  '..x.vcs..' +'..x.ahead_count..'  '..(x.commits[1] and x.commits[1].subject or x.error) end
  if x.safe_actions then
    local label=x.kind=='workspace' and x.path~='' and basename(x) or item_label(x)
    return '['..x.kind..' · '..words(x.status)..'] '..label
  end
  if x.attention then
    local agent=x.worker and x.worker.name..' ('..x.worker.agent..')  ' or ''
    return x.attention:gsub('_',' ')..'  '..agent..x.title
  end
  if x.kind then
    local date,body = report(x)
    local project = (m.project or m.view=='decisions') and '' or x.project:sub(1,10)..' '
    local section=m.view=='reports' and (x.section=='log' and 'Read  ' or 'Unread  ') or ''
    return section..(date~='' and date:sub(6)..' ' or '')..project..prose(body:match('%S[^\n]*') or ''):gsub('^#+%s+','')
  end
  if x.source then return x.source..'/  '..size(x.bytes)..'  '..basename(x) end
  local live = false
  for _,w in ipairs(m.data.workers) do
    if w.task_id==x.id and w.live=='running' then live=true end
  end
  return (live and '* ' or '')..x.id:gsub('^[^%-]+%-','')..' '..x.title
end
local function index_entry(x)
  local text = x.repo and title(nil,x)..' '..x.repo or x.safe_actions and title(nil,x)..' '..x.path or
    x.document or x.kind and prose(x.text) or x.source and x.path or x.id..' '..x.title..' '..(x.worker and x.worker.name or '')
  x.search = ((x.project or '')..' '..text):lower()
end
local sections = {'Tasks waiting on you','Decision notes','Progress asks','Progress'}
local function section(x)
  return x.groups and 1 or x.kind=='decisions' and 2 or x.needs_you and 3 or 4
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
    local buckets = {{},{},{},{}}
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
      if #bucket>0 then display[#display+1]={label=sections[i]..' ('..#bucket..')',style='heading'} end
      for _,p in ipairs(order) do
        if not m.project then display[#display+1]={label='  '..p,style='divider'} end
        for _,x in ipairs(projects[p]) do m.list[#m.list+1]=x; add(x) end
      end
    end
  end
  m.display,m.positions = display,positions
end
local function unread_count(p)
  return (p.unread or 0)+(p.decisions or 0)
end
local function project_rank(p)
  if p.attention or (p.needs_you or 0)>0 then return 1 end
  return (unread_count(p)>0 or p.active) and 2 or 3
end
local function items(m,view,project,filter,group)
  local result = {}
  local query = (filter or ''):lower()
  for _,x in ipairs(m.data[view] or {}) do
    if (not project or x.project == project) and
       (view~='projects' or m.show_all or query~='' or project_rank(x)<3) and
       (view~='reports' or not m.section or x.section==m.section) and
       (not group or group == 1 or view ~= 'tasks' or find(x.groups,groups[group])) and
       (query=='' or x.search:find(query,1,true)) then
      result[#result+1] = x
    end
  end
  return result
end
local ranks = {'needs_you','failed','suspect','needs_review','working','dormant'}
local function work_rows(m)
  local rows,by_id,linked,counts = {},{},{},{0,0,0,0,0,0}
  for _,t in ipairs(m.data.tasks) do by_id[t.id]=t end
  local function row(t,w)
    local x={}
    for k,v in pairs(t) do x[k]=v end
    x.worker=w
    x.key=w and 'worker:'..w.name or 'task:'..t.id
    local state=w and w.attention_state
    if find(t.groups,'needs-you') or state=='trust_blocked' or state=='trust-blocked' or
       (w and (w.suspect or ''):find('trust')) then state='needs_you' end
    x.attention=state or (find(t.groups,'needs-review') and 'needs_review' or 'dormant')
    if find(t.groups,'needs-review') and (x.attention=='working' or x.attention=='dormant') then x.attention='needs_review' end
    x.rank=find(ranks,x.attention) or 6
    x.priority=x.rank<6 and x.rank or find(t.groups,'active') and 6 or find(t.groups,'ready') and 7 or 8
    counts[x.rank]=counts[x.rank]+1
    x.order=#rows+1
    index_entry(x)
    rows[x.order]=x
  end
  for _,w in ipairs(m.data.workers) do
    local t=by_id[w.task_id]
    if t and t.status~='closed' then
      row(t,w)
      linked[w.task_id]=true
    end
  end
  for _,t in ipairs(m.data.tasks) do if not linked[t.id] and t.status~='closed' then row(t) end end
  table.sort(rows,function(a,b) return a.priority<b.priority or (a.priority==b.priority and a.order<b.order) end)
  m.counts,m.data.tasks=counts,rows
end
local function workers(m,x)
  if x.worker then return {x.worker} end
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
    local n = old.key and find(m.list,old.key,'key') or not old.key and find(m.list,old.id,'id')
    if n then
      m.pos=n
      m.worker=worker and find(workers(m,current(m)),worker.name,'name') or 0
      return
    end
    m.notice = 'Selection disappeared. Choose another row.'
  end
  select_row(m,preserve and old and 0 or 1)
  m.reader = false
end
local function issue(m,fx)
  m.seq = m.seq + 1
  fx.seq, m.pending = m.seq, fx.type
  return fx
end
local function refresh(m,poll)
  m.poll=poll
  return issue(m,{type='load',view=m.view,project=m.project,file=m.file,worker=m.link,
    decisions=m.decisions,needs_you=m.needs_you,catalog=m.view=='projects' or m.view=='decisions'})
end
local function change(m,view)
  m.view,m.mode,m.reader,m.link,m.section = view,'list',false,nil,nil
  m.filter,m.group,m.notice,m.reset,m.counts = '',1,'',true,nil
  m.list,m.display,m.positions,m.pos,m.scroll,m.top,m.worker = {},{},{},0,0,0,0
  return refresh(m)
end
-- Store navigation coordinates only. Reload the parent rather than restoring
-- stale report revisions, worker locations or action targets.
local function drill(m,view,project,worker)
  local x=current(m)
  m.parent={parent=m.parent,view=m.view,project=m.project,worker=m.link,
    filter=m.filter,group=m.group,id=x and x.id,key=x and x.key,pos=m.pos,reader=m.reader,
    file=m.file,section=m.section,decisions=m.decisions,needs_you=m.needs_you}
  m.project=project
  local fx=change(m,view)
  m.link,fx.worker=worker,worker
  return fx
end
local function back(m,quit)
  if m.reader then m.reader,m.scroll=false,0; return end
  local p=m.parent
  if p then
    m.parent,m.project,m.file=p.parent,p.project,p.file
    m.decisions,m.needs_you=p.decisions,p.needs_you
    local fx=change(m,p.view)
    m.filter,m.group,m.section,m.restore=p.filter,p.group,p.section,p
    m.link,fx.worker=p.worker,p.worker
    return fx
  end
  if m.view=='decisions' then
    m.project=nil
    return change(m,'projects')
  end
  if quit then return issue(m,{type='close'}) end
end
local function launch(m,args)
  m.parent,m.restore=nil,nil
  m.project=args.view=='reports' and args.project~='' and args.project or nil
  m.previous_project=m.project
  m.decisions=args.decisions or args.command=='projects' and m.project~=nil
  m.needs_you=args.needs_you
  local view=args.view or 'reports'
  if view=='reports' then view=(m.project or args.command=='unread') and 'decisions' or 'projects'
  elseif view=='work' then view='tasks' end
  m.commits=args.commits
  return change(m,view)
end
function M.init(opts)
  local m = {opts=opts,seq=0,stale=false,data={projects={},workers={}}}
  return m,launch(m,opts.launch or {view='reports'})
end
local function preview(m)
  local x=current(m)
  if x and x.repo and not x.diff and x.error=='' then
    return issue(m,{type='diff',path=x.path})
  end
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
  if op=='terminal' then
    m.mode,m.confirm='list',nil
    m.notice=e.ok and 'Terminal opened. Press r to refresh.' or e.reason or 'Cannot open terminal.'
    return
  end
  if op=='export' or op=='close' then
    m.notice=e.notice or e.reason or ''
    if not e.ok then m.stale=true end
    return
  end
  if op=='diff' then
    if e.ok then current(m).diff=e.summary
    else m.notice=(m.notice~='' and m.notice..' ' or '')..(e.reason or 'Diff unavailable.') end
    return
  end
  if op=='archive' then
    m.mode,m.confirm='list',nil
    local kind=e.closed and 'closed-task ' or ''
    m.notice=not e.ok and (e.reason or 'Check reports before retrying.') or
      (e.archived==0 and 'No '..kind..'unread entries' or
      'Archived '..e.archived..' '..kind..(e.archived==1 and 'entry' or 'entries'))
    m.saved={notice=m.notice,pos=m.pos}
    return refresh(m)
  end
  if op=='act' then
    m.mode='list'
    if e.ok then
      m.notice=m.confirm.done or 'Done: '..words(m.confirm.action)..'.'
    else m.notice=e.reason or 'Outcome unknown. Check before retrying.' end
    m.confirm=nil
    m.saved={notice=m.notice,pos=m.pos}
    return refresh(m)
  end
  if op == 'input' then
    if not e.draft or not e.draft:find('%S') then
      if m.draft~='' then m.mode='review' else cancel(m) end
      if e.reason then
        m.notice=e.reason=='no_client' and 'Connect a Rex client to reply.' or 'Reply unavailable: '..words(tostring(e.reason))
      end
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
      m.notice = e.conflict and 'Report changed. Nothing saved. Press R to reload.' or
        'Write failed or outcome unknown. Check the report before retrying.'
    end
    return
  end
  if op == 'write' then
    local reply = m.draft ~= nil
    cancel(m)
    m.notice = reply and 'Saved for manager review (pending)' or ('Marked read'..(e.remaining and ' ('..e.remaining..' unread left in file)' or '.'))
    local next_row=m.list[m.pos+1]
    m.saved = {notice=m.notice,id=reply and e.entry_id or next_row and next_row.id,reader=m.reader,pos=m.pos}
    return refresh(m)
  end
  if op ~= 'load' then return end
  local first = not m.at
  local worker = m.worker>0 and current(m) and workers(m,current(m))[m.worker]
  for name,entries in pairs(e.data) do m.data[name]=entries end
  if m.view=='tasks' then work_rows(m) end
  if e.data.projects then
    for i,p in ipairs(m.data.projects) do p.order=i end
    table.sort(m.data.projects,function(a,b)
      local x,y=project_rank(a),project_rank(b)
      return x<y or (x==y and a.order<b.order)
    end)
  end
  for _,x in ipairs(m.data[m.view]) do
    if m.view=='projects' then x.id,x.search=x.project,(x.project..' '..(x.title or '')):lower() end
    if x.repo then x.id=x.path end
    if m.view~='projects' and m.view~='tasks' then index_entry(x) end
  end
  m.at,m.stale = e.at,false
  if not m.poll or m.notice=='' or m.load_error then m.notice=e.warning or '' end
  m.load_error=nil
  local restore=m.restore
  m.restore=nil
  rebuild(m,not first and not m.reset and not m.saved,worker)
  if m.view=='projects' and m.reset and m.previous_project then
    select_row(m,find(m.list,m.previous_project,'project') or 1)
  end
  if restore then
    select_row(m,(restore.key and find(m.list,restore.key,'key')) or
      (restore.id and find(m.list,restore.id,'id')) or restore.pos)
    m.reader=restore.reader and current(m)~=nil
  end
  if m.saved then
    select_row(m,(m.saved.id and find(m.list,m.saved.id,'id')) or m.saved.pos)
    m.reader,m.notice,m.saved = m.saved.reader and current(m) ~= nil,m.saved.notice,nil
  end
  if m.reset and m.commits and m.view=='local-changes' then m.reader=current(m)~=nil end
  m.reset = false
  if m.mode == 'conflict' then
    local x = current(m)
    if x and x.id == m.target.id and x.project == m.target.project and x.kind == m.target.kind then
      m.target,m.mode,m.scroll = x,'review',0
      m.notice = 'Check the refreshed entry. Review again before sending.'
    else m.notice = 'Entry missing. Copy your draft before leaving.' end
  end
  return preview(m)
end
local function move(k,pos,page)
  if k=='j' or k=='n' or k=='Down' then return pos+1 end
  if k=='k' or k=='p' or k=='Up' then return pos-1 end
  if k=='g' then return 0 end
  if k=='G' then return math.huge end
  if k=='PageDown' or k==' ' then return pos+page end
  if k=='PageUp' or k=='b' then return pos-page end
end
local function typed(s,k,text)
  if k=='Backspace' then return (s:gsub('[^\128-\191][\128-\191]*$','')) end
  text = text or (#k==1 and k or nil)
  if text and not text:find('%c') and #s+#text<=128 then return s..text end
  return s
end
local function choices(m,query)
  m.query,m.choices,m.choice,m.project_top = query,{},1,0
  if query=='' then m.choices[1]={title='All projects'} end
  for _,p in ipairs(m.data.projects) do
    if (p.project..' '..(p.title or '')):lower():find(query:lower(),1,true) then
      table.insert(m.choices,p)
      if p.project==m.project then m.choice=#m.choices end
    end
  end
end
local function modal(m,k,text)
  if m.mode=='confirm' then
    if k=='y' and not m.stale and m.visible then return issue(m,m.confirm) end
    m.confirm,m.mode=nil,'list'
    return
  end
  if m.mode=='discard' then
    if k=='y' then cancel(m)
    elseif k=='n' or k=='Escape' or k=='q' then m.mode=m.previous end
    return
  end
  local project=m.mode=='project'
  local typing=m.mode=='filter' or (project and m.typing)
  if m.mode=='help' then
    if k=='Escape' or k=='q' or k=='?' then
      m.mode,m.scroll=m.help_mode,m.help_scroll
    else m.scroll=math.max(0,move(k,m.scroll,m.page or 1) or m.scroll) end
    return
  end
  if project and not typing and k=='?' then
    m.help_mode,m.help_scroll,m.mode,m.scroll=m.mode,m.scroll,'help',0
    m.notice=''
    return
  end
  if k=='Escape' or (not typing and k=='q') then
    if project and m.typing then
      m.typing=false
      choices(m,m.original)
      m.choice=m.original_choice
      return
    end
    if m.draft then m.previous,m.mode=m.mode,'discard'; m.notice=''; return end
    if m.mode=='filter' then
      m.filter=m.original; rebuild(m,false); cancel(m)
      select_row(m,m.original_pos)
      m.reader,m.scroll=m.original_reader,m.original_scroll
      return preview(m)
    end
    cancel(m)
    return
  end
  if m.mode=='filter' then
    if k=='Enter' then cancel(m); return preview(m)
    else m.filter=typed(m.filter,k,text); rebuild(m,false) end
    return
  end
  if project then
    m.notice=''
    if m.typing then
      if k=='Enter' then m.typing=false; return end
      local query=typed(m.query,k,text)
      if query~=m.query then choices(m,query) end
      return
    end
    if k=='/' then m.typing,m.original,m.original_choice=true,m.query,m.choice; return end
    if k=='Left' or k=='h' or k=='Backspace' then cancel(m); return end
    local n=move(k,m.choice,m.page or 1)
    if k=='Enter' or k=='Right' or k=='l' or k=='Tab' then
      local p=m.choices[m.choice]
      if p then
        m.previous_project=p.project
        m.project=p.project
        return change(m,'decisions')
      end
    elseif n then m.choice=math.max(1,math.min(n,#m.choices)) end
    return
  end
  if m.mode=='review' then
    if k=='s' and not m.stale then return send(m,'reply') end
    if k=='e' then return input(m) end
  elseif m.mode=='conflict' and k=='R' then return refresh(m) end
  m.scroll = math.max(0,move(k,m.scroll,m.page or 1) or m.scroll)
end
local review_action={
  read='Mark all progress and decisions read', ['close-tab']='Close this tab', ['kill-session']='End this session',
  ['trash-workspace']='Move forgotten folder to ~/.Trash',
}
local function can_push(x)
  return x and x.repo and x.remote and x.diff and (x.vcs=='jj' or x.vcs=='git')
end
local function can_shell(x)
  return x and x.kind=='workspace' and x.status~='missing' and x.path~=''
end
local function cleanup(x)
  if not x or not x.safe_actions or #x.safe_actions~=1 then return end
  local action=x.safe_actions[1]
  if find({'close-tab','kill-session','trash-workspace'},action) then return action end
end
local function cleanup_label(x,action)
  if action=='trash-workspace' and x.status=='landed' then return 'Forget jj workspace and move folder to ~/.Trash' end
  return review_action[action]
end
local function blocked(x)
  if not x.reason or x.reason=='' then return 'No safe action.' end
  if x.kind=='workspace' then return 'Cannot trash: '..x.reason..(can_shell(x) and ' — press o to open shell' or '') end
  return 'Cannot close: '..x.reason
end
local function confirm(m,x)
  if m.stale or not x then m.notice='Refresh and select a row first.'; return end
  local fx={type='act'}
  if x.repo then
    if not can_push(x) then m.notice='Check remote and diff before pushing.'; return end
    fx.type,fx.target='terminal',x.path
    fx.argv=x.vcs=='jj' and {'jj','git','push'} or {'git','push'}
  else
    fx.target,fx.action=x.id,cleanup(x)
    if not fx.action then m.notice=blocked(x); return end
    fx.argv={'housekeeping','act','--kind',fx.action,'--target',x.id,'--yes'}
    if fx.action=='trash-workspace' then
      local name=basename(x)
      if not name or x.path~=x.id or (x.status~='landed' and x.status~='forgotten') then m.notice='Refresh first.'; return end
      fx.forget=x.status=='landed'
      fx.question=fx.forget and 'Forget '..name..' and move to Trash?' or 'Move forgotten '..name..' to Trash?'
      fx.done='Moved '..name..' to Trash'
      table.insert(fx.argv,'--expect')
      table.insert(fx.argv,x.status)
    else fx.question=review_action[fx.action]..': '..item_label(x)..'?' end
    table.insert(fx.argv,'--json')
  end
  if fx.target=='' or fx.target:find('%c') or clean(fx.target)~=fx.target then m.notice='Cannot display target safely.'; return end
  m.mode,m.confirm,m.visible='confirm',fx,false
end
function M.reduce(m,e)
  if e.type == 'result' then return complete(m,e) end
  local k = e.key or ''
  if m.pending=='terminal' or m.pending=='archive' or m.pending == 'write' or m.pending=='act' or m.saved then return end
  if e.type=='poll' then
    if m.view=='tasks' and not m.pending and m.mode=='list' then return refresh(m,true) end
    return
  end
  if e.type == 'reconnect' then
    m.stale = true
    if m.confirm then m.confirm=nil; cancel(m) end
    if m.target then m.mode = m.draft and 'conflict' or 'list' end
    return refresh(m)
  end
  local view = views[tonumber(k)]
  if view and m.mode=='list' then
    m.project,m.parent,m.restore=nil,nil,nil
    m.commits=false
    return change(m,view)
  end
  if m.mode ~= 'list' then
    if not m.pending then return modal(m,k,e.text) end
    return
  end
  local x = current(m)
  if m.pending then return end
  if k == 's' or k == 'y' then return end
  m.notice = ''
  if k == 'R' or ((m.view=='local-changes' or m.view=='housekeeping') and k=='r') then return refresh(m)
  elseif k=='o' and x and not m.stale and (m.view=='local-changes' or
      (m.view=='housekeeping' and can_shell(x))) then
    return issue(m,{type='terminal',target=x.path})
  elseif k=='a' and m.view=='projects' then
    m.show_all=not m.show_all
    rebuild(m,false)
  elseif (k=='M' or k=='c') and (m.view=='projects' or m.view=='decisions' or m.view=='reports') then
    if m.stale then m.notice='Refresh first.'; return end
    if k=='c' then return issue(m,{type='archive',closed=true,argv={'read','--closed','--json'}}) end
    local project=x and x.project or m.project
    if not project then m.notice='Select a project first.'; return end
    local p=m.data.projects[find(m.data.projects,project,'project')]
    local fx={type='archive',action='read',question='Mark all '..project..' reports read?',argv={'read',project,'--all','--json'}}
    if p and unread_count(p)<=1 then return issue(m,fx) end
    m.mode,m.confirm,m.visible='confirm',fx,false
  elseif k=='B' and not (x and x.source) then return
  elseif (k=='u' and m.parent and m.parent.view=='decisions') or
         (k=='o' and m.view=='reports' and m.parent) then
    m.reader=false
    return back(m)
  elseif (k=='P' and m.view=='local-changes') or (k=='x' and m.view=='housekeeping') then return confirm(m,x)
  elseif k=='q' or k=='Escape' or k=='h' or k=='Left' or k=='Backspace' then return back(m,k=='q')
  elseif k=='?' then m.help_mode,m.help_scroll,m.mode,m.scroll='list',m.scroll,'help',0
  elseif k=='/' then
    m.original_pos,m.original_reader,m.original_scroll=m.pos,m.reader,m.scroll
    m.mode,m.original,m.reader='filter',m.filter,false
  elseif k=='i' then return launch(m,{view='reports'})
  elseif k=='f' and m.view=='decisions' then
    m.mode,m.typing='project',false
    choices(m,'')
  elseif k=='v' and m.view=='reports' then
    if not m.section then m.section='unread'
    elseif m.section=='unread' then m.section='log'
    else m.section=nil end
    rebuild(m,false)
  elseif k=='u' and m.view~='decisions' then
    local fx=drill(m,'decisions',m.project)
    m.decisions,m.needs_you,fx.decisions,fx.needs_you=true,false,true,false
    return fx
  elseif m.view=='projects' and x and (k=='Enter' or k=='o' or k=='l' or k=='Right') then
    m.previous_project=x.project
    return drill(m,'research',x.project)
  elseif k == 't' and m.view == 'tasks' then
    m.group = m.group % #groups + 1; rebuild(m,false)
  elseif (k=='Enter' or k=='o' or k=='Right' or k=='l') and x and x.document then
    m.file=x.document
    return drill(m,'reports',m.project)
  elseif k=='Enter' and x and x.source then
    if m.stale then m.notice='Stale data. Refresh with R before acting.'; return end
    return issue(m,{type='export',item=x})
  elseif k=='Right' or k=='l' then m.reader,m.scroll=x~=nil,0
  elseif k=='Enter' or k=='Tab' then m.reader,m.scroll=x and not m.reader,0
  elseif move(k,0,1) then
    if m.reader then m.scroll=math.max(0,move(k,m.scroll,m.page or 1))
    else select_row(m,math.max(1,move(k,m.pos,m.page or 1))); return preview(m) end
  elseif not ({m=true,r=true,o=true,B=true,J=true,w=true})[k] then return
  elseif m.stale then m.notice='Stale data. Refresh with R before acting.'
  elseif not x then m.notice='Select a row first.'
  elseif k=='w' or k=='J' then
    local ws = workers(m,x)
    local w = ws[m.worker] or x.worker
    if not x.groups then m.notice='Select a task to use workers.'
    elseif #ws==0 then m.notice='No linked worker.'
    elseif k=='w' then m.worker,m.reader,m.scroll=m.worker%#ws+1,true,0
    elseif not w then m.notice='Choose a linked worker with w first.'
    elseif w.live~='running' then m.notice='Worker is not running.'
    elseif w.backend~='rex' or w.host_id~=m.opts.host then m.notice='Worker is not on this Rex host.'
    elseif w.session_id~=m.opts.session then m.notice='Worker is in another session.'
    else return issue(m,{type='jump',worker=w}) end
  elseif k=='m' or k=='r' then
    if not x.kind or x.safe_actions then m.notice='Select a report entry, not a task or file.'
    elseif k=='m' and x.section~='unread' then m.notice='Already read.'
    else
      m.target,m.target_host,m.scroll = x,m.opts.host,0
      if k=='m' then return send(m,'mark-read') else m.draft=''; return input(m) end
    end
  elseif x.source then return issue(m,{type='export',browser=k=='B',item=x})
  elseif x.kind and not x.safe_actions then return drill(m,'research',x.project)
  elseif m.view=='housekeeping' then
    m.notice=x.kind=='workspace' and 'Workspace folder is missing.' or 'Select an existing workspace to open a shell.'
  elseif not x.groups then m.notice='Choose a project file in Reports.'
  elseif not x.project then m.notice='This task has no project.'
  else
    local w = x.worker or workers(m,x)[m.worker]
    if not w then m.notice='Choose a linked worker with w first.'; return end
    return drill(m,'research',x.project,w.name)
  end
end

-- No text, paths, input or executable options cross the RPC boundary.
function M.rpc(m,method,args)
  if type(args) ~= 'table' then return nil,'object required' end
  if method~='show' and next(args) then return nil,'invalid argument' end
  local x = current(m)
  if method=='summary' then
    return {view=view_name(m),selected_id=x and not x.repo and not x.safe_actions and x.id or nil,
      stale=m.stale,count=#m.list}
  end
  if m.pending or (m.mode~='list' and
     not (method=='show' and (m.mode=='help' or m.mode=='filter' or m.mode=='project'))) then
    return nil,'Finish the current action before switching views.'
  end
  if method=='refresh' then return {accepted=true},refresh(m) end
  local fields={session_id='string',host_id='string',view='string',command='string',project='string',
    decisions='boolean',needs_you='boolean',commits='boolean'}
  for key,value in pairs(args) do
    if fields[key]~=type(value) then return nil,'invalid argument' end
  end
  if method~='show' or not find({'reports','work','local-changes','housekeeping'},args.view) or
     (args.host_id and args.host_id~=m.opts.host) or (args.session_id and args.session_id~=m.opts.session) or
     (args.project and args.project~='' and not args.project:match('^[a-z0-9][a-z0-9.-]*$')) then
    return nil,'invalid selection'
  end
  return {view=args.view},launch(m,args)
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
  if not x then return '' end
  if m.view=='projects' then
    return ('# %s\nUnread %d | Decisions %d | Needs you %d\nEnter to browse files.'):format(
      title(m,x),x.unread or 0,x.decisions or 0,x.needs_you or 0)
  end
  if x.document then return '# '..x.document..'.md\nEnter to browse Unread and Read entries.' end
  if x.repo then
    local count=x.ahead_count..(x.ahead_count==1 and ' local commit' or ' local commits')
    local rows={'# '..basename(x)..' / '..count,x.path}
    if not x.remote then rows[#rows+1]='No remote configured' end
    if x.error~='' then rows[#rows+1]=x.error end
    for _,c in ipairs(x.commits) do rows[#rows+1]=c.id..'  '..c.subject end
    rows[#rows+1]='\n# Recent changes\n'..(x.diff or 'Not available')
    return table.concat(rows,'\n')
  end
  if x.safe_actions then
    local rows={'# '..item_label(x),words(x.kind)..' · '..words(x.status)}
    if x.kind=='workspace' then
      rows[#rows+1]='Repo: '..(x.repository or '')
      rows[#rows+1]='Open Beads: '..(x.open_beads or 0)
    elseif x.kind=='tab' then
      rows[#rows+1]='Session: '..(x.session or '')
      rows[#rows+1]='Foreground: '..(x.program or '')
    end
    if x.path~='' then rows[#rows+1]='Path: '..x.path end
    local action=cleanup(x)
    rows[#rows+1]=action and '\nx  '..cleanup_label(x,action) or blocked(x)
    return table.concat(rows,'\n')
  end
  if x.kind then return body(x) end
  if x.source then
    return table.concat({'# '..basename(x),x.path,size(x.bytes)..'  Revision '..x.revision:sub(1,12),
      x.base and (x.base..'..'..x.head) or '', 'o open / B export directory'},'\n')
  end
  local rows = {'# '..x.title,x.id..' / '..(x.project or 'No project'),
    words(x.status)..' / '..words(table.concat(x.groups,', '))}
  if x.updated_at and x.updated_at~='' then
    local zone = x.updated_at:match('Z$') and ' UTC' or x.updated_at:match('[+-]%d%d:%d%d$') or ''
    rows[3]=rows[3]..' / updated '..x.updated_at:sub(1,16):gsub('T',' ')..zone
  end
  if x.labels and #x.labels>0 then rows[#rows+1]='Labels: '..table.concat(x.labels,', ') end
  if x.owner and x.owner~='' then rows[#rows+1]='Owner: '..x.owner end
  if x.assignee and x.assignee~='' then rows[#rows+1]='Assigned: '..x.assignee end
  for n,w in ipairs(workers(m,x)) do
    if w.progress_age then
      local age=math.floor(w.progress_age)
      rows[#rows+1]=(x.attention or w.attention_state):gsub('_',' ')..' / last progress '..(age<60 and age..'s' or age<3600 and math.floor(age/60)..'m' or math.floor(age/3600)..'h')..' ago'
      if w.suspect~='' then rows[#rows+1]=w.suspect end
    end
    local here = w.host_id==m.opts.host and w.session_id==m.opts.session
    rows[#rows+1] = (m.worker == n and '> ' or '')..table.concat({
      w.name,w.agent,w.role,w.live,here and 'this session' or 'other session'},', ')
  end
  return table.concat(rows,'\n')
end
local function help(m)
  local mode,x=m.help_mode,current(m)
  local rows={'# Jeeves cockpit / '..(mode=='project' and 'Choose a project' or
    ({projects='Projects',decisions='Unread',research='Files',reports='Report entries',
      tasks='Work',['local-changes']='Local Changes',housekeeping='Housekeeping'})[m.view])}
  local function add(s) rows[#rows+1]=s end
  if mode=='project' then
    add('Enter/Tab/l/Right select | q/Esc/h/Left/Backspace cancel')
  else
    if x then
      if m.view=='projects' then add('Enter/o browse project files')
      elseif x.document then add('Enter/o open report entries')
      elseif x.source then add('Enter/o open file | B browse export directory')
      else add('Enter switch panes') end
      if x.repo then
        if can_push(x) then add('P push in split | y confirm | any other key cancels') end
        add('o open shell | r refresh')
      elseif x.safe_actions then
        if can_shell(x) then add('o open shell in workspace') end
        add('x review cleanup | y confirm | any other key cancels')
      elseif x.groups and #workers(m,x)>0 then add('w select worker | J focus local worker | o worker evidence')
      elseif x.kind and not x.safe_actions then
        if x.section=='unread' then add('m mark this entry read immediately') end
        add('o project files | r reply | Enter review | e edit | s send')
        add('Others can see and submit drafts. Never type secrets.')
      end
    end
    if m.view=='housekeeping' then add('r refresh inventory') end
    if m.view=='tasks' then add('t cycle task group') end
    if m.view=='projects' then add('a toggle all projects') end
    if m.view=='projects' or m.view=='reports' or m.view=='decisions' then
      add('M read whole project | c archive closed-task progress')
    end
    if m.view=='reports' then add('v cycle All / Unread / Read') end
    add('i projects'..(m.view~='decisions' and ' | u unread and decisions' or ' | f choose project'))
  end
  add('# Move around')
  add('n/j/Down next | p/k/Up previous | g/G first/last')
  add('Space/PageDown next page | b/PageUp previous page')
  add('/ filter | Enter apply | Esc cancel')
  if mode~='project' then
    add('Tab switch panes | l/Right forward | h/Left/Backspace back')
    add('R refresh | q back one level or quit at root | Esc back')
    add('# Switch views')
    add('1 Reports | 2 Work | 3 Local Changes | 4 Housekeeping')
  end
  return table.concat(rows,'\n')
end
local function screen(m)
  if m.mode=='help' then return help(m) end
  if m.mode=='list' or m.mode=='filter' then return detail(m,current(m)) end
  local hint = ({edit='Shared grid: never type secrets or credentials.',
    review='s sends once. e edits. q or Escape to cancel.',conflict='Check outcome. R reloads.',
    discard='Discard your reply? y / n',sending='Sending...'})[m.mode]
  return hint..'\n'..m.target.project..' / '..m.target.kind..'\n'..
    (m.draft and '# Your reply\n'..m.draft..'\n# In reply to\n' or '')..body(m.target)
end
local function header(m,width,measure)
  local view = ({work='Work',reports='Reports',['local-changes']='Local Changes',housekeeping='Housekeeping'})[view_name(m)]
  local scope = m.view=='tasks' and words(groups[m.group]) or m.view=='research' and 'Files' or
    m.view=='reports' and m.file..'.md / '..(m.section=='unread' and 'Unread' or m.section=='log' and 'Read' or 'All') or m.view=='decisions' and
    (m.needs_you and 'Needs you' or m.decisions and 'Unread & Decisions' or 'Unread') or ''
  local status = m.pending=='load' and 'Loading...' or m.stale and 'STALE' or
    'refreshed '..((m.at or ''):match('%d%d:%d%d') or '--:--')
  local filter = (m.mode=='filter' or m.filter~='') and ' | filter: '..m.filter..(m.mode=='filter' and '_' or '') or ''
  local focus = ({help='Help',confirm='Confirm',review='Reply',discard='Discard reply',filter='Filter'})[m.mode]
    or (m.reader and 'Reader' or 'List')
  local left = view..' '..m.pos..'/'..#m.list
  local project = m.project or (view=='Reports' and 'All projects' or '')
  local context=(project~='' and ' | '..project or '')..(scope~='' and ' | '..scope or '')
  local right=focus..' | '..status
  if measure(left..context..filter..right)+2>width then right=right:gsub('refreshed ','') end
  if measure(left..right)+2>width then right=focus end
  local available=math.max(0,width-measure(left..right)-2)
  left=left..clip(context,math.max(0,available-measure(filter)),measure)..clip(filter,available,measure)
  return left..string.rep(' ',math.max(2,width-measure(left..right)))..right
end
local function footer(m,width,progress)
  if m.notice~='' then return m.notice,'notice' end
  local hint = ({help='n/p scroll  g/G ends  q/Esc/? back',filter='Type to filter  Enter apply  Esc cancel',
    review='s send  e edit  n/p scroll  q/Esc cancel',discard='Discard reply? y discard  n keep',
    conflict='R reload  n/p scroll  q/Esc cancel',
    edit='Shared session: never type secrets or credentials.',sending='Sending...'})[m.mode]
  if hint then
    if progress and #hint+#progress+2<=width then hint=hint..string.rep(' ',width-#hint-#progress)..progress end
    return hint,'footer'
  end
  local x=current(m)
  local quit=(m.reader or m.parent or m.view=='decisions') and 'back' or 'quit'
  -- Keep the escape route visible even in a narrow side split.
  local tail='? keys  q '..quit
  local row=''
  local function offer(h)
    if h and h~='' and #row+#h+2+#tail<=width then row=row..h..'  ' end
  end
  if x then offer('n/p') end
  if progress then offer(progress) end
  if m.view=='projects' then
    if x then offer('Enter files'); offer('M read') end
    offer('c closed')
    offer(m.show_all and 'a unread' or 'a all')
  elseif m.view=='tasks' then
    if x and x.worker then offer('J jump'); offer('o evidence') end
    offer('t group')
  elseif m.view=='local-changes' then
    if can_push(x) then offer('P push') end
    if x then offer('o shell') end
    offer('r refresh')
  elseif m.view=='housekeeping' then
    if cleanup(x) then offer('x cleanup') end
    if can_shell(x) then offer('o shell') end
    offer('r refresh')
  elseif x and x.document then offer('Enter entries')
  elseif x and x.source then offer('Enter open'); offer('B folder')
  elseif x and x.groups and #workers(m,x)>0 then offer('w worker'); offer('J jump')
  elseif x and x.kind and not x.safe_actions then
    if x.section=='unread' then offer('m mark read') end
    offer('r reply')
    offer(m.view=='reports' and 'v view' or 'o files')
  elseif m.view=='reports' then offer('v view')
  elseif m.view=='decisions' then offer('f project') end
  if m.view=='reports' or m.view=='decisions' then offer('M project'); offer('c closed') end
  if x then offer(m.reader and 'Tab list' or 'Tab detail') end
  offer('/ find')
  if m.view~='local-changes' and m.view~='housekeeping' then offer('R refresh') end
  return row..string.rep(' ',math.max(0,width-#row-#tail))..tail,'footer'
end
local function viewport(top,pos,total,page)
  local context = math.min(2,math.floor((page-1)/2))
  return math.max(0,math.min(total-page,math.max(pos-page+context,math.min(top,pos-1-context))))
end
local function project_rows(m,width,measure,add)
  local title = 'Choose project'
  local counts = 'Unread Decisions Needs you'
  local col = math.max(1,width-#counts-1)
  local function row(text,values,style)
    local label,w = clip(text,col,measure)
    add(label..string.rep(' ',col-w+1)..values,style)
  end
  row(title..((m.typing or m.query~='') and ' / '..m.query or ''),counts,'heading')
  m.project_top = viewport(m.project_top,m.choice,#m.choices,m.page)
  for n=1,m.page do
    local i = n+m.project_top
    local p = m.choices[i]
    if p then
      local label = p.title or p.project
      if p.project and label~=p.project then label=label..' ('..p.project..')' end
      row((i==m.choice and '> ' or '  ')..label,p.project and
        string.format('%6d %9d %9d',p.unread or 0,p.decisions or 0,p.needs_you or 0) or '',
        i==m.choice and 'selected' or 'text')
    else add(i==1 and 'No projects match '..m.query or '','text') end
  end
  add(m.notice~='' and m.notice or m.typing and 'Type to filter  Enter apply  Esc cancel' or
    'Enter select  n/p move  / find  ? keys  q back','footer')
end
function M.rows(m,width,height)
  if width<1 or height<1 then return {} end
  local result,measure = {},m.opts.width or fallback_width
  local function add(s,style)
    if #result<height then result[#result+1]={{text=clip(s,width,measure),style=style}} end
  end
  m.page = math.max(1,height-2)
  if m.mode=='project' then
    project_rows(m,width,measure,add)
    return result
  end
  add(header(m,width,measure),'heading')
  if m.mode=='confirm' then
    local terminal=m.confirm.type=='terminal'
    add(terminal and 'Push in terminal split? [y/N]' or m.confirm.question and m.confirm.question..' [y/N]' or review_action[m.confirm.action]..'?','heading')
    local argv={}
    for i,arg in ipairs(m.confirm.argv) do
      argv[i]=arg:find('[^%w_./:-]') and "'"..arg:gsub("'","'\\''").."'" or arg
    end
    local cmd=(terminal and '' or 'jeeves ')..table.concat(argv,' ')
    if terminal then cmd=cmd..'  in '..m.confirm.target end
    local line,n='',0
    for c in cmd:gmatch(scalar) do
      local w=measure(c)
      if n+w>width then add(line,'text'); line,n='',0 end
      line,n=line..c,n+w
    end
    add(line,'text')
    m.visible=#result<height and width>=20
    if m.visible then add('y confirm | any other key cancels','notice')
    else result[height]=nil; add('Enlarge to confirm','notice') end
    return result
  end
  if height>=5 and m.view=='tasks' and m.counts and m.data.health and m.mode~='help' then
    local h,c=m.data.health,m.counts
    add(('Manager %s | Deputies %d/%d running'):format(h.manager,h.running,h.deputies)..
      (h.unknown>0 and ' ('..h.unknown..' unknown)' or ''),'divider')
    local needs=c[1]..(c[1]==1 and ' needs you' or ' need you')
    local summary=needs..(' | %d failed | %d suspect | %d working | %d in review'):format(c[2],c[3],c[5],c[4])
    if measure(summary)>width then summary=summary:gsub(' in review$',' review') end
    add(summary,'heading')
    m.page=math.max(1,height-4)
  end
  local browsing = m.mode=='list' or m.mode=='filter'
  local split = width>=90 and browsing and #m.list>0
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
        if m.view=='projects' and not split then
          local p=x.item
          local stats=('  %d unread  %d decisions  %d need you'):format(p.unread or 0,p.decisions or 0,p.needs_you or 0)
          local name,cells=clip(label,math.max(1,left-#stats),measure)
          label=name..string.rep(' ',math.max(0,left-cells-#stats))..stats
        end
        if selected then style=m.reader and 'heading' or 'selected' end
      elseif x then label,style=x.label,x.style end
      if #m.list==0 and n==1 then
        style='heading'
        label = m.pending and 'Loading...' or m.stale and 'Data unavailable. Press R to retry.' or
          m.filter~='' and 'No rows match '..m.filter or
          m.view=='local-changes' and 'No local-only commits' or m.view=='housekeeping' and 'No cleanup candidates' or
          m.view=='projects' and (m.show_all and 'No projects' or 'No unread or active projects. Press a for all.') or m.view=='tasks' and (m.group==1 and 'No work' or 'No work in this group. Press t to switch groups.') or
          m.view=='decisions' and 'All caught up' or m.view=='research' and 'No files available' or
          m.section=='unread' and 'All caught up. Press v to see Read entries.' or
          m.section=='log' and 'No Read entries. Press v for all entries.' or 'No report entries'
      end
      local text,cells = clip(label,left,measure)
      if left>3 and measure(clean(label))>left then
        text,cells=clip(label,left-3,measure)
        text,cells=text..'...',cells+3
      end
      row[1]={text=text..string.rep(' ',left-cells),style=style}
      if split then row[2]={text=' | ',style=m.reader and 'selected' or 'divider'} end
    end
    if split or #row==0 then row[#row+1]=body_rows[n+m.scroll] or {text='',style='text'} end
    result[#result+1]=row
  end
  local progress
  if (not browsing or m.reader) and #body_rows>m.page then
    progress=(m.scroll+m.page)..'/'..#body_rows
  end
  add(footer(m,width,progress))
  return result
end
return M
