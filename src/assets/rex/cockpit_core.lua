-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2026 Unravel.tech, Vedang Manerikar
-- One transient model per block. reduce mutates it and returns at most one effect.
local M = {}
local views = {'projects','tasks','local-changes','housekeeping'}
local public = {projects='reports',decisions='reports',reports='reports',research='reports',tasks='work'}
local function view_name(m) return public[m.view] or m.view end
local groups = {'All Active','Needs You','Running','In Review'}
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
local function badges(x)
  local tag=x.rank==4 and 'in review' or words(x.attention)
  if x.worker and x.worker.live=='running' then
    if tag=='working' or tag=='active' then return '[running]' end
    return '['..tag..'] [running]'
  end
  return '['..tag..']'
end
local function title(m,x)
  if m and m.view=='projects' then
    local label=x.title or x.project
    return label..(label~=x.project and ' ('..x.project..')' or '')
  end
  if x.repo then return basename(x)..'  '..x.vcs..' +'..x.ahead_count..'  '..(x.commits[1] and x.commits[1].subject or x.error) end
  if x.safe_actions then
    local label=x.kind=='workspace' and x.path~='' and basename(x) or item_label(x)
    return '['..x.kind..' · '..words(x.status=='forgotten' and 'dangling' or x.status)..'] '..label
  end
  if x.coordinator_row then return x.worker.role..'  '..x.worker.name..'  '..x.worker.agent end
  if x.attention then
    return badges(x)..' '..(x.project or '—')..'  '..x.title..(x.worker and ' · '..x.worker.name or '')
  end
  if x.kind then
    local date,body = report(x)
    local project = (m.project or m.view=='decisions') and '' or x.project:sub(1,10)..' '
    local section=m.view=='reports' and ((x.section=='log' and 'Read  ' or x.needs_you and 'Needs You  ' or 'Unread  ')..words(x.kind)..'  ') or ''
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
    x.kind and prose(x.text) or x.source and x.path or x.id..' '..x.title..' '..(x.worker and x.worker.name or '')
  x.search = ((x.project or '')..' '..text):lower()
end
local sections = {'Needs You','Decision notes','Progress'}
local function section(x)
  return x.needs_you and 1 or x.kind=='decisions' and 2 or 3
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
  if (p.needs_you or 0)>0 then return 1 end
  if unread_count(p)>0 then return 2 end
  return 3
end
local function parked(t)
  if find({'closed','deferred','parked','idle','revisit'},t.status) then return true end
  for _,label in ipairs(t.labels or {}) do
    if find({'jeeves:parked','jeeves:deferred','jeeves:revisit'},label) then return true end
  end
end
local function actionable(x)
  if #x.safe_actions>0 then return true end
  if x.kind=='workspace' then
    return x.status~='active' and x.status~='clean' and x.reason~='Jeeves configuration'
      and x.reason~='Jeeves home' and x.reason~='open Rex tab'
  end
  return x.status=='idle' or x.status=='empty'
end
local scopes={projects='Active',tasks='Active',['local-changes']='Ahead',housekeeping='Actionable'}
local function included(view,x)
  if view=='projects' then return unread_count(x)>0 end
  if view=='tasks' then return x.priority<9 end
  if view=='local-changes' then return x.ahead_count>0 end
  if view=='housekeeping' then return actionable(x) end
  return true
end
local function in_group(x,group)
  if group==2 then return x.rank==1 end
  if group==3 then return x.worker and x.worker.live=='running' end
  if group==4 then return x.rank==4 or find(x.groups,'needs-review') end
  return true
end
-- Project keys come from row metadata, never from a title or report body.
local function project_key(x)
  if x.project and x.project~='' then return x.project end
  local repo=x.repo or x.repository
  if repo and repo~='' then
    local name=repo:match('([^/]+)/?$')
    if name then return (name:gsub('%.root$','')) end
  end
  if x.session and x.session~='' then return x.session end
  if x.kind=='session' then return x.id end
end
-- A task filter is one whole Bead ID. A short ID has no project prefix.
local function same_task(id,query)
  return id==query or (not query:find('-',1,true) and id:sub(-#query-1)=='-'..query)
end
-- A project filter is always the whole name: demo never keeps demo-harness.
local function matches(m,x,any_project)
  for _,f in ipairs(m.filters) do
    if f.kind=='project' then
      if not any_project and (project_key(x) or ''):lower()~=f.query then return false end
    elseif f.kind=='task' then
      if not same_task(x.id or '',f.query) then return false end
    elseif not x.search:find(f.query,1,true) then return false end
  end
  return true
end
local function scoped(m,x)
  local view=m.view
  return (not m.project or x.project == m.project) and
    (m.show_all or included(view,x)) and
    (view~='reports' or not m.section or x.section==m.section) and
    (view ~= 'tasks' or in_group(x,m.group))
end
local function items(m)
  local result,total = {},0
  for _,x in ipairs(m.data[m.view] or {}) do
    if scoped(m,x) then
      total=total+1
      if matches(m,x) then result[#result+1]=x end
    end
  end
  return result,total
end
-- The projects a pick can keep, with row counts. Every other filter applies,
-- but a new pick replaces the project filter, so that one does not.
local function choices(m,query)
  local found,seen={},{}
  for _,x in ipairs(m.data[m.view] or {}) do
    local name=project_key(x)
    if name and name~='' and scoped(m,x) and matches(m,x,true) then
      local key=name:lower()
      if not seen[key] then
        seen[key]={name=name,key=key,count=0}
        if key:find(query or '',1,true) then found[#found+1]=seen[key] end
      end
      seen[key].count=seen[key].count+1
    end
  end
  table.sort(found,function(a,b)
    local x,y=a.key:sub(1,#(query or ''))==query,b.key:sub(1,#(query or ''))==query
    if x~=y then return x end
    return a.key<b.key
  end)
  return found
end
local function projects(m)
  local names={}
  for _,c in ipairs(choices(m,'')) do names[#names+1]=c.name end
  return names
end
local function set_project(m,name)
  for n=#m.filters,1,-1 do
    if m.filters[n].kind=='project' then table.remove(m.filters,n) end
  end
  m.filters[#m.filters+1]={kind='project',query=name:lower(),name=name}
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
    x.priority=parked(t) and 9 or x.rank==1 and (w and w.live=='running' and 0 or 1) or
      (x.rank==4 or find(t.groups,'needs-review')) and 2 or
      (x.rank==2 or x.rank==3) and x.rank+1 or x.rank==5 and 5 or
      (find(t.groups,'active') or (w and w.live=='running')) and 6 or find(t.groups,'ready') and 7 or 9
    if x.priority<9 then counts[x.rank]=counts[x.rank]+1 end
    if x.attention=='dormant' then
      x.attention=x.priority==6 and 'active' or x.priority==7 and 'ready' or t.status
    end
    x.order=#rows+1
    index_entry(x)
    rows[x.order]=x
  end
  for _,w in ipairs(m.data.workers) do
    local t=by_id[w.task_id]
    if t then
      row(t,w)
      linked[w.task_id]=true
    elseif w.live=='running' then
      row({id=w.task_id or w.name,title='Running worker',status='running',groups={'active'}},w)
    end
  end
  for _,t in ipairs(m.data.tasks) do if not linked[t.id] then row(t) end end
  for _,w in ipairs(m.data.coordinators or {}) do
    local x={coordinator_row=true,worker=w,id=w.name,key='coordinator:'..w.name,title=w.role,
      groups={'active'},status='running',attention='live',priority=6,order=#rows+1}
    index_entry(x)
    rows[#rows+1]=x
  end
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
local markable={tasks=true,projects=true,reports=true,decisions=true,housekeeping=true,['local-changes']=true}
local function commit_id(value) return type(value)=='string' and #value>=40 and not value:find('%X') end
-- A plan is complete only when it names the remote, both refs and all three commits.
local function planned(p)
  return type(p)=='table' and p.reason=='' and p.remote~='' and p.bookmark~='' and
    type(p.url)=='string' and p.url~='' and type(p.ref)=='string' and p.ref:find('^refs/heads/.') and
    commit_id(p.commit) and commit_id(p.local_commit) and commit_id(p.remote_commit) and
    (p.move or p.local_commit==p.commit) and p.commit~=p.remote_commit
end
local function can_push(x)
  return x and x.repo and x.ahead_count>0 and x.remote and x.error=='' and (x.vcs=='jj' or x.vcs=='git') and
    planned(x.push)
end
local function no_plan(x)
  return x.push and x.push.reason~='' and x.push.reason or 'the push plan is not complete. Press g to refresh.'
end
-- The inventory plans each push. The review shows that plan, and the split runs it
-- only while the repository and the remote still match it.
local function push_plan(x)
  local p=x.push
  local commits=p.count..(p.count==1 and ' commit' or ' commits')
  if x.vcs=='git' then
    return commits..' from '..p.bookmark..' to '..p.remote..'/'..p.ref:sub(12),
      'git push --no-follow-tags --recurse-submodules=no --force-with-lease='..p.ref..':'..p.remote_commit:sub(1,8)..
      ' -- '..p.url..' '..p.commit:sub(1,8)..':'..p.ref
  end
  return commits..' to '..p.bookmark..'@'..p.remote,
    (p.move and 'jj bookmark set '..p.bookmark..' -r '..p.commit:sub(1,8)..' && ' or '')..
    'jj --at-op=CHECKED git push --remote '..p.remote..' --bookmark '..p.bookmark
end
-- Every fact that the operator approves, with full commit IDs.
local function push_scope(x)
  local p=x.push
  local name=(x.vcs=='git' and 'branch ' or 'bookmark ')..p.bookmark
  return {'repository: '..x.path..' ('..x.vcs..')',
    'remote: '..p.remote..' -> '..p.url,
    'destination: '..p.ref,
    'commit to push: '..p.commit..' ('..p.count..(p.count==1 and ' commit' or ' commits')..' after the remote ref)',
    'local '..name..': '..p.local_commit..(p.move and ' (moves to the commit to push)' or ''),
    'remote ref now: '..p.remote_commit}
end
local function cleanup(x)
  if not x or not x.safe_actions or #x.safe_actions~=1 or x.protected then return end
  local action=x.safe_actions[1]
  if x.kind=='tab' and x.status=='idle' and action=='close-tab' then return action end
  if x.kind=='session' and x.status=='empty' and action=='kill-session' then return action end
  if x.kind~='workspace' or x.summary=='default' or x.id~=x.path or x.path=='' then return end
  if x.status=='missing' and action=='forget-workspace' then return action end
  if (x.status=='landed' or x.status=='forgotten' or x.status=='dangling') and action=='trash-workspace' then return action end
end
local function eligible(m,x)
  if not x or not x.id or x.id=='' or x.id:find('%c') or clean(x.id)~=x.id then return end
  if m.view=='housekeeping' then
    if x.kind=='session' and x.id==m.opts.session then return end
    return cleanup(x)
  end
  if m.view=='tasks' then return x.coordinator and x.status~='closed' and 'resolve' or nil end
  if m.view=='projects' then return unread_count(x)>0 and 'read' end
  if x.repo then return can_push(x) and x.vcs end
  if x.section=='unread' and x.kind then return 'mark-read' end
end
local function mark_key(m,x)
  local action=eligible(m,x)
  if action then return table.concat({action,x.id,x.safe_actions and x.status or ''},'\0') end
end
local function prune(m)
  local keep,failed={},{}
  for _,x in ipairs(m.list) do
    local id=mark_key(m,x)
    if m.marks[id] then keep[id]=true end
    if id and m.failures[id] then failed[id]=m.failures[id] end
  end
  m.marks,m.failures=keep,failed
end
local function marked(m)
  local n=0
  for _ in pairs(m.marks) do n=n+1 end
  return n
end
local function gutter(m,x,selected)
  return (selected and '>' or ' ')..(m.marks[mark_key(m,x)] and '*' or ' ')
end
local function rebuild(m, preserve, worker)
  if not preserve and not m.saved then m.top=0 end
  local old = current(m)
  m.list,m.total = items(m)
  arrange(m)
  if preserve and old then
    local n = old.key and find(m.list,old.key,'key') or not old.key and find(m.list,old.id,'id')
    if n then
      m.pos=n
      m.worker=worker and find(workers(m,current(m)),worker.name,'name') or 0
      return
    end
    m.notice = 'Selection disappeared. Review the new row.'
  end
  select_row(m,preserve and old and m.pos or 1)
  m.reader = false
end
local function issue(m,fx)
  m.seq = m.seq + 1
  fx.seq, m.pending = m.seq, fx.type
  if m.batch then
    m.progress=('Working %d/%d: %s'):format(m.batch.index,#m.batch.jobs,fx.progress or fx.label)
  elseif fx.type=='archive' then
    m.progress='Working: marking reports read...'
  end
  return fx
end
-- A filtered launch owns its tab title while the board still shows that launch.
local function on_target(m)
  return m.only and m.view==m.only.view and not m.parent
end
local function refresh(m,reason)
  m.poll=reason=='poll'
  if reason=='manual' or m.saved then m.progress='Refreshing '..view_name(m)..'...' end
  local only=on_target(m) and m.only or {}
  return issue(m,{type='load',view=m.view,project=m.project,worker=m.link,label=only.label,
    task=m.view=='decisions' and only.task or nil,entry=m.view=='decisions' and only.entry or nil,
    decisions=m.decisions,needs_you=m.needs_you,catalog=m.view=='projects' or m.view=='decisions' or m.view=='reports'})
end
local function change(m,view)
  m.view,m.mode,m.reader,m.link,m.section = view,'list',false,nil,view=='reports' and 'unread' or nil
  m.marks,m.failures,m.prefix={},{},nil
  m.show_all,m.technical=false,false
  m.filters,m.editing,m.picker,m.group,m.notice,m.reset,m.counts = {},nil,nil,1,'',true,nil
  m.list,m.display,m.positions,m.pos,m.scroll,m.top,m.worker = {},{},{},0,0,0,0
  return refresh(m)
end
-- Store navigation coordinates only. Reload the parent rather than restoring
-- stale report revisions, worker locations or action targets.
local function drill(m,view,project,worker)
  local x=current(m)
  m.parent={parent=m.parent,view=m.view,project=m.project,worker=m.link,marks=m.marks,
    filters=m.filters,group=m.group,id=x and x.id,key=x and x.key,pos=m.pos,reader=m.reader,
    show_all=m.show_all,section=m.section,decisions=m.decisions,needs_you=m.needs_you}
  m.project=project
  local fx=change(m,view)
  m.link,fx.worker=worker,worker
  return fx
end
local function back(m,quit)
  if m.reader then m.reader,m.scroll=false,0; return end
  local p=m.parent
  if p then
    m.parent,m.project=p.parent,p.project
    m.decisions,m.needs_you=p.decisions,p.needs_you
    local fx=change(m,p.view)
    m.show_all,m.marks=p.show_all,p.marks
    m.filters,m.group,m.section,m.restore=p.filters,p.group,p.section,p
    m.link,fx.worker=p.worker,p.worker
    return fx
  end
  if not quit and (m.view=='decisions' or m.view=='reports') then
    m.project,m.only=nil,nil
    return change(m,'projects')
  end
  if quit then return issue(m,{type='close'}) end
end
local function launch(m,args)
  m.parent,m.restore=nil,nil
  m.project=args.view=='reports' and args.project~='' and args.project or nil
  m.previous_project=m.project
  m.decisions=args.decisions
  m.needs_you=args.needs_you
  local view=args.view or 'reports'
  if view=='reports' then view=args.command=='unread' and 'decisions' or m.project and 'reports' or 'projects'
  elseif view=='work' then view='tasks' end
  m.commits=args.commits
  local function given(s) return s and s~='' and s or nil end
  local task,entry,label,key=given(args.task),given(args.entry),given(args.target),given(args.key)
  -- The label is the short tab title. The key is the exact target, and decides which tab is reused.
  m.only=(task or entry or label or key) and {view=view,label=label,task=task,entry=entry,key=key} or nil
  local fx=change(m,view)
  if view=='tasks' then
    -- Board filters, so the header shows them and / u or / / widens the view.
    if given(args.project) then set_project(m,args.project) end
    if task then m.filters[#m.filters+1]={kind='task',query=task}; m.show_all=true end
    if args.needs_you then m.group=2 end
  end
  return fx
end
function M.init(opts)
  local m = {opts=opts,seq=0,stale=false,data={projects={},workers={}}}
  return m,launch(m,opts.launch or {view='reports'})
end
local function preview(m)
  local x=current(m)
  if m.view=='tasks' and x and x.coordinator and not x.task then
    return issue(m,{type='task',id=x.id})
  end
  if x and x.repo and x.ahead_count>0 and not x.diff and x.error=='' then
    return issue(m,{type='diff',path=x.path})
  end
end
local function command(x,op)
  if x.task then return {'tasks','reply',x.id,'--if-revision',x.revision,'--stdin','--json'} end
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

local function run_next(m,b)
  m.batch=b
  while b.index<#b.jobs do
    b.index=b.index+1
    local job=b.jobs[b.index]
    -- A successful move advances its file revision. Never retry a failed file
    -- with a fresh revision that the operator did not review.
    local revision=b.revisions[job.file]
    if revision~=false then
      if revision then job.argv[8]=revision end
      return issue(m,job)
    end
    b.skipped=b.skipped+1
  end
  m.batch=nil
  local notice=('%d succeeded, %d failed, %d skipped'):format(b.ok,b.failed,b.skipped)
  -- A stopped worker leaves its task open and marked, so x can close it next.
  if b.stop then
    notice=b.reason and ('Stopped %d of %d workers'):format(b.ok,#b.jobs) or
      'Stopped '..b.ok..' workers. The marks stay: press x to close the tasks.'
  end
  if b.reason then
    notice=#b.jobs==1 and (b.jobs[1].type=='resolve' or b.stop) and b.reason or notice..': '..b.reason
    if b.more then notice=notice..' | '..b.more..' more failed: select a row to read its error' end
  elseif #b.jobs==1 then notice=b.jobs[1].done end
  m.saved={notice=notice,pos=m.pos,reader=m.reader,id=current(m) and current(m).id}
  return refresh(m)
end
-- Bulk marking may include tasks that have never been previewed. Freeze
-- their revisions before showing the confirmation, never after the vote.
local function prepare(m,fx)
  while fx.index<#fx.jobs do
    fx.index=fx.index+1
    local job=fx.jobs[fx.index]
    if not job.revision then
      m.preparing=fx
      m.progress=('Checking task %d/%d: %s'):format(fx.index,#fx.jobs,job.target)
      return issue(m,{type='task',id=job.target})
    end
  end
  fx.index=0
  m.mode,m.confirm,m.visible,m.offset='confirm',fx,false,0
end
local function execute(m,fx)
  m.mode,m.confirm='list',nil
  if fx.jobs then return run_next(m,fx) end
  return issue(m,fx)
end
local function complete(m,e)
  if not m.pending or e.seq ~= m.seq then return end
  local op = m.pending
  m.pending,m.progress = nil,nil
  if m.preparing then
    local fx=m.preparing
    m.preparing=nil
    local job=fx.jobs[fx.index]
    if not e.ok or e.task.id~=job.target or e.coordinator~=job.coordinator or
       e.task.title~=job.title or (job.updated_at and e.task.updated_at~=job.updated_at) then
      m.notice=e.reason or 'Task changed. Refresh with g before closing.'
      return
    end
    job.revision=e.revision
    return prepare(m,fx)
  end
  if m.batch then
    local b=m.batch
    local job=b.jobs[b.index]
    if e.ok and e.result=='skipped' then
      b.skipped=b.skipped+1
      b.reason=b.reason or 'Skipped '..job.target..': '..e.reason
    elseif e.ok then
      if job.type~='stop' then m.marks[job.mark]=nil end
      if job.mark then m.failures[job.mark]=nil end
      b.ok=b.ok+1
    else
      b.failed=b.failed+1
      local reason=e.reason or 'Check outcome before retrying.'
      -- One notice line cannot hold every failure. Keep each reason with its row.
      if job.type=='act' or job.type=='stop' then
        if job.mark then m.failures[job.mark]=reason end
        reason=job.name..': '..reason
        if b.reason then b.more=(b.more or 0)+1 end
      end
      b.reason=b.reason or (job.type=='resolve' and job.target..': '..reason or reason)
    end
    if job.file then b.revisions[job.file]=e.ok and e.revision or false end
    return run_next(m,b)
  end
  if op=='task' then
    local x=current(m)
    if not e.ok or not x or x.id~=e.task.id or x.coordinator~=e.coordinator then
      m.notice=(m.notice~='' and m.notice..' ' or '')..(e.reason or 'Task owner changed. Refresh with g.')
      return
    end
    x.task,x.revision=e.task,e.revision
    if m.mode=='conflict' and x.id==m.target.id then
      m.target,m.mode,m.scroll=x,'retry',0
      m.notice='Check the task and coordinator. r reopens your reply.'
    end
    return
  end
  if op=='link' then
    m.mode,m.confirm='list',nil
    if e.question then
      m.mode,m.confirm,m.visible='confirm',e,false
      e.type,e.external='link',true
    else m.notice=e.notice or e.reason or '' end
    return
  end
  if op=='terminal' then
    m.mode,m.confirm='list',nil
    local jobs=m.pushing
    m.pushing=nil
    if jobs and e.ok then
      -- The split reports the outcome with the pushed method. Only the
      -- operation number of this batch can report it.
      m.marks,m.pushed={},jobs
      m.notice='Push running in the split. Nothing is pushed until it finishes.'
    elseif jobs then m.notice='Nothing pushed. '..(e.reason or 'Cannot open the push split.')
    else m.notice=e.ok and 'Shell opened. Press g after you finish.' or e.reason or 'Cannot open terminal.' end
    return
  end
  if op=='export' or op=='close' then
    m.mode,m.confirm='list',nil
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
  if op == 'input' then
    if not e.ok or not e.draft or not e.draft:find('%S') then
      cancel(m)
      if e.reason and e.reason~='cancelled' and e.reason~='canceled' then
        m.notice=e.reason=='no_client' and 'Connect a Rex client to reply.' or 'Reply unavailable: '..words(tostring(e.reason))
      end
      return
    end
    m.draft=e.draft:gsub('[\r\n]+',' ')
    m.mode='sending'
    return issue(m,{type='write',argv=command(m.target,'reply'),stdin=m.draft,host=m.target_host})
  end
  if op=='copy' and not e.ok then m.notice='Copy failed: '..(e.reason or 'Rex refused the text.'); return end
  if not e.ok then
    m.stale,m.notice = true,e.reason or 'Refresh with R before acting.'
    m.load_error=op=='load'
    if m.saved then
      m.notice,m.saved = m.saved.notice..' '..m.notice,nil
    elseif op == 'write' then
      m.mode = m.draft and 'conflict' or 'list'
      m.notice = e.conflict and (m.target.task and 'Task changed. Nothing saved. Press g to reload.' or 'Report changed. Nothing saved. Press R to reload.') or
        (m.target.task and 'Check Beads before retrying. The comment might already be saved.' or
          'Write failed or outcome unknown. Check the report before retrying.')
    end
    return
  end
  if op == 'write' then
    cancel(m)
    local notice='Reply saved. Manager review pending.'
    -- A reply moves an unread entry to Log. A tab for that one entry is then done.
    -- The receipt is saved, not delivered: never say that the manager has the reply.
    if e.marked_read then
      notice='Reply saved and marked read. Manager review pending.'
      if on_target(m) and m.only.entry then m.only.replied=true end
    end
    if e.coordinator then
      notice=e.notification=='queued' and 'Reply saved. Wake queued for '..e.coordinator or
        'Saved in Beads. Wake failed. Contact '..e.coordinator..' without reposting.'
    end
    m.saved = {notice=notice,id=e.entry_id,reader=m.reader,pos=m.pos}
    return refresh(m)
  end
  if op=='jump' then m.notice=e.notice or ''; return end
  if op=='copy' then m.notice='Copied '..m.copied..' to clipboard.'; return end
  if op ~= 'load' then return end
  local first = not m.at
  local worker = m.worker>0 and current(m) and workers(m,current(m))[m.worker]
  for name,entries in pairs(e.data) do m.data[name]=entries end
  if m.view=='tasks' then work_rows(m) end
  if m.view=='reports' or m.view=='local-changes' or m.view=='housekeeping' then
    local rows=m.data[m.view]
    for i,x in ipairs(rows) do
      x.order=i
      if x.repo then x.rank=-x.ahead_count
      elseif x.safe_actions then x.rank=#x.safe_actions>0 and 1 or actionable(x) and 2 or 3
      else x.rank=x.section=='log' and 3 or x.needs_you and 1 or 2 end
    end
    table.sort(rows,function(a,b)
      if a.rank~=b.rank then return a.rank<b.rank end
      if m.view=='reports' and report(a)~=report(b) then return report(a)>report(b) end
      return a.order<b.order
    end)
  end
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
  prune(m)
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
    if m.target.task then
      if x and x.id==m.target.id and x.coordinator then return preview(m) end
      m.notice='Task missing. Copy your draft before leaving.'
      return
    end
    if x and x.id == m.target.id and x.project == m.target.project and x.kind == m.target.kind then
      m.target,m.mode,m.scroll = x,'retry',0
      m.notice = 'Check the refreshed entry. r reopens your reply.'
    else m.notice = 'Entry missing. Copy your draft before leaving.' end
  end
  return preview(m)
end
local function move(k,pos,page)
  if k=='j' or k=='n' or k=='Down' then return pos+1 end
  if k=='k' or k=='p' or k=='Up' then return pos-1 end
  if k=='<' then return 0 end
  if k=='>' or k=='G' then return math.huge end
  if k=='PageDown' or k==' ' then return pos+page end
  if k=='PageUp' or k=='b' then return pos-page end
end
local function typed(s,k,text)
  if k=='Backspace' then return (s:gsub('[^\128-\191][\128-\191]*$','')) end
  text = text or (#k==1 and k or nil)
  if text and not text:find('%c') and #s+#text<=128 then return s..text end
  return s
end
-- Keep destinations separate from the cells: wrapping must never split an action.
local function markdown(s,emit)
  local links,seen={},{}
  local fence,block
  block=0
  for raw in (clean(s)..'\n'):gmatch('([^\n]*)\n') do
    local line=raw:match('^%s*(.-)%s*$')
    local marker=line:match('^(```)') or line:match('^(~~~)')
    if marker and (not fence or marker==fence) then
      fence=not fence and marker or nil
      if fence then block=block+1 end
    elseif fence then
      -- The block number lets a reader of the lines keep each block whole.
      if emit then emit({{text=raw,style='code'}},0,false,block) end
    elseif line:match('^%-%-%-+%s*$') then
      if emit then emit({{text=line,style='divider'}},0) end
    else
      local heading=line:match('^#+%s+(.+)')
      local style=heading and 'heading' or line:match('^>') and 'quote' or 'text'
      line=heading or line
      local bullet=line:match('^[%-%*+]%s') or line:match('^%d+%.%s')
      local pad=math.max(0,#raw:match('^ *')-(bullet and 0 or 2))
      local spans={}
      local function add(value,kind)
        if value~='' then spans[#spans+1]={text=value,style=kind or style} end
      end
      if bullet then add(bullet,'bullet'); line=line:sub(#bullet+1) end
      local start,pos=1,1
      while pos<=#line do
        local a=line:find('[`%[*_hfNB]',pos)
        if not a then break end
        local c=line:sub(a,a)
        local value,kind,last,url
        if c=='`' then
          value,last=line:match('^`([^`]+)`()',a)
          kind='code'
        elseif c=='[' then
          local label,target,stop=line:match('^%[([^%]]+)%](%b())()',a)
          if stop then
            url=target:sub(2,-2)
            value,last=label..' '..target,stop
          end
        elseif (c=='h' or c=='f') and (a==1 or edge(line:sub(a-1,a-1))) then
          url=line:match('^https?://[^%s<>"\']+',a) or line:match('^file:///[^%s<>"\']+',a)
          if url then
            url=url:gsub('[,.;!%]%}]+$','')
            if url:sub(-1)==')' and not url:find('%(') then url=url:sub(1,-2) end
            value,last=url,a+#url
          end
        elseif c=='N' or c=='B' then
          value=line:match('^NEEDS YOU',a) or line:match('^NEEDS REVIEW',a) or line:match('^BLOCKED',a)
          if value then last,kind=a+#value,c=='B' and 'blocked' or 'attention' end
        elseif (c=='*' or c=='_') and (a==1 or edge(line:sub(a-1,a-1))) then
          local double=line:sub(a,a+1)==c..c
          if double then
            value,last=line:match(c=='*' and '^%*%*([^*/%s][^*]*)%*%*()' or '^__([^_]+)__()',a)
            if c=='_' and value and value:match('^[a-z][a-z0-9]*$') then last=nil end
            kind='bold'
          elseif c=='*' and line:sub(a-1,a-1)~='*' then
            value,last=line:match('^%*([^*/%s`][^*`]*)%*()',a)
            kind='italic'
          end
          if last and not edge(line:sub(last,last)) then last=nil end
        end
        if last then
          if url and (url:match('^https?://[^/%s]+%S*$') or url:match('^file:///%S+$')) then
            kind='link'
            if not seen[url] then links[#links+1]=url; seen[url]=true end
          end
          add(line:sub(start,a-1))
          add(value,kind)
          start,pos=last,last
        else pos=a+1 end
      end
      add(line:sub(start))
      if emit then emit(spans,pad,bullet) end
    end
  end
  return links
end
local detail
local function open_link(m,url)
  m.mode,m.links='list',nil
  return issue(m,{type='link',url=url})
end
-- What a reader can want on the clipboard from one entry: each command or
-- code block, each link, the fields of the row, then the whole text.
local function snippets(m,x)
  local text=clean(detail(m,x))
  local out,seen,blocks={},{},{}
  local function add(kind,value)
    value=(value or ''):gsub('^%s+',''):gsub('%s+$','')
    -- Several words of code are a command line, as in `jeeves read demo`.
    if kind=='code' and value:find('^[%w%./~_-]+ +%S') then kind='command' end
    if value~='' and not seen[value] then seen[value]=true; out[#out+1]={kind=kind,text=value} end
  end
  -- The review names the operation that the split checks. A pasted command has no such ID,
  -- so the copy leaves the option out and reads the repository as it is then.
  if can_push(x) then add('command',(select(2,push_plan(x)):gsub(' %-%-at%-op=CHECKED',''))) end
  local links=markdown(text,function(spans,_,_,block)
    if block then
      local rows=blocks[block]
      if not rows then rows={}; blocks[block]=rows; out[#out+1]={kind='code',rows=rows} end
      rows[#rows+1]=spans[1].text
      return
    end
    for _,span in ipairs(spans) do if span.style=='code' then add('code',span.text) end end
  end)
  -- A block keeps its line breaks and its relative indent.
  for n=#out,1,-1 do
    local rows=out[n].rows
    if rows then
      local indent
      for _,row in ipairs(rows) do
        local pad=row:find('%S') and #row:match('^ *')
        if pad and (not indent or pad<indent) then indent=pad end
      end
      for i,row in ipairs(rows) do rows[i]=row:sub((indent or 0)+1):gsub('%s+$','') end
      local value=table.concat(rows,'\n'):gsub('^\n+',''):gsub('\n+$','')
      if value=='' or seen[value] then table.remove(out,n)
      else seen[value]=true; out[n]={kind=value:find('^[%w%./~_-]+ +%S') and 'command' or 'code',text=value} end
    end
  end
  for _,url in ipairs(links) do add('link',url) end
  if x.repo then
    add('path',x.path)
    for _,c in ipairs(x.commits) do add('commit',c.id) end
  elseif x.safe_actions then
    add('path',x.path)
    if x.kind=='workspace' then add('path',x.repository) end
    add('ID',x.id)
  elseif x.source then add('path',x.path)
  elseif x.coordinator_row then add('path',x.worker.cwd)
  elseif x.attention then
    add('ID',x.id)
    for _,w in ipairs(workers(m,x)) do add('path',w.cwd) end
  end
  out[#out+1]={kind='details',text=text}
  return out
end
local function copy(m,item)
  m.mode,m.copies,m.copied='list',nil,item.kind
  return issue(m,{type='copy',text=item.text})
end
local function applied(m)
  m.mode,m.editing,m.picker='list',nil,nil
  rebuild(m,false)
  prune(m)
  return preview(m)
end
-- The project sheet: type to narrow, choose a row, Enter applies that exact name.
local function pick_key(m,k,text)
  local p=m.picker
  m.notice=''
  if k=='Escape' then m.mode,m.picker='list',nil; return end
  if k=='Enter' then
    local hit=p.items[p.choice]
    if not hit then m.notice='No matching project. Esc cancels.'; return end
    set_project(m,hit.name)
    return applied(m)
  end
  if k=='Up' or k=='Down' or k=='Tab' or k=='Shift+Tab' then
    local step=(k=='Up' or k=='Shift+Tab') and -1 or 1
    p.choice=math.max(1,math.min(#p.items,p.choice+step))
    return
  end
  local query=typed(p.query,k,text):lower()
  if query~=p.query then p.query,p.choice,p.items=query,1,choices(m,query) end
end
local function filter_key(m,k,text,project)
  local stack,f=m.filters,m.editing
  m.notice=''
  if k=='Escape' or (not f and k=='q') then
    m.mode='list'
    if not f then return end
    table.remove(stack)
    m.editing=nil
    rebuild(m,false)
    select_row(m,m.original_pos)
    m.reader,m.scroll=m.original_reader,m.original_scroll
    return preview(m)
  end
  if not f then
    if #stack==0 and (k=='/' or k=='u' or k=='Backspace') then m.mode='list'; return end
    if k=='/' then m.filters={}
    elseif k=='u' or k=='Backspace' then table.remove(stack)
    elseif k=='p' then
      if project then set_project(m,project)
      else
        local found=choices(m,'')
        if #found==0 then m.mode,m.notice='list','No projects on this board.'; return end
        m.mode,m.picker,m.reader='pick',{query='',choice=1,items=found},false
        return
      end
    elseif k=='k' or k=='n' then
      f={kind='keyword',query=''}
      stack[#stack+1]=f
      m.original_pos,m.original_reader,m.original_scroll=m.pos,m.reader,m.scroll
      m.editing,m.reader=f,false
      return
    else return end
  elseif k~='Enter' then
    f.query=typed(f.query,k,text):lower()
    rebuild(m,false)
    return
  elseif not f.query:find('%S') then
    return filter_key(m,'Escape')
  end
  return applied(m)
end
-- A number that names one push batch. The clock keeps it apart from the
-- batches of an earlier board in the same pane.
local function operation(m)
  m.operations=(m.operations or 0)+1
  local ok,now=pcall(function() return os.time() end)
  return (ok and math.floor(now) or 0)%1000000*1000+m.operations%1000
end
local function modal(m,k,text)
  if m.mode=='links' then
    if k=='Enter' then return open_link(m,m.links[m.choice]) end
    if k=='q' or k=='Escape' or k=='L' then m.mode,m.links='list',nil
    else m.choice=math.max(1,math.min(#m.links,move(k,m.choice,1) or m.choice)) end
    return
  end
  if m.mode=='copy' then
    local items=m.copies
    local n=k=='Enter' and m.choice or k=='C' and #items or k:match('^[1-9]$') and tonumber(k)
    if n then
      if items[n] then return copy(m,items[n]) end
    elseif k=='q' or k=='Escape' then m.mode,m.copies='list',nil
    else m.choice=math.max(1,math.min(#items,move(k,m.choice,m.page or 1) or m.choice)) end
    return
  end
  if m.mode=='confirm' then
    if m.confirm.review and (k=='Down' or k=='Up' or k=='PageDown' or k=='PageUp') then
      m.offset=math.max(0,move(k,m.offset,m.page))
      m.visible=false
      return
    end
    if k=='y' and not m.stale and m.visible then
      local jobs=m.confirm.pushes
      if jobs then
        -- Each batch has its own number. A report with another number changes nothing.
        m.pushing={op=operation(m),jobs=jobs}
        m.confirm.op=m.pushing.op
      end
      return execute(m,m.confirm)
    end
    m.confirm,m.mode=nil,'list'
    return
  end
  if m.mode=='discard' then
    if k=='y' then cancel(m)
    elseif k=='n' or k=='Escape' or k=='q' then m.mode=m.previous end
    return
  end
  if m.mode=='help' then
    if k=='Escape' or k=='q' or k=='?' then
      m.mode,m.scroll=m.help_mode,m.help_scroll
    else m.scroll=math.max(0,move(k,m.scroll,m.page or 1) or m.scroll) end
    return
  end
  if k=='Escape' or k=='q' then
    if m.draft then m.previous,m.mode=m.mode,'discard'; m.notice=''; return end
    cancel(m)
    return
  end

  if m.mode=='retry' then
    if k=='r' and not m.stale then return input(m) end
  elseif m.mode=='conflict' and (k=='R' or k=='g') then return refresh(m,'manual') end
  m.scroll = math.max(0,move(k,m.scroll,m.page or 1) or m.scroll)
end
local review_action={
  read='Mark all progress and decisions read', ['close-tab']='Close this tab', ['kill-session']='End this session',
  ['forget-workspace']='Forget missing workspace', ['trash-workspace']='Move forgotten folder to ~/.Trash',
}
local function can_shell(x)
  if not x or x.kind~='workspace' then return false end
  local path=x.status=='missing' and x.repository or x.path
  return path and path:sub(1,1)=='/'
end
local function cleanup_label(x,action)
  if action=='trash-workspace' and x.status=='landed' then return 'Forget jj workspace and move folder to ~/.Trash' end
  return review_action[action]
end
local function blocked(x)
  if x.protected then return 'Protected: '..x.protected end
  if not x.reason or x.reason=='' then return 'No safe action.' end
  if x.kind=='workspace' then return 'Protected: '..x.reason..(can_shell(x) and ' — press o to open shell' or '') end
  return 'Cannot close: '..x.reason
end
-- The artifact catalog checks the bytes for UTF-8 and NUL. Some text
-- formats still need a renderer, not a source pager.
local images={png=true,jpeg=true,jpg=true,gif=true,webp=true}
local rendered={html=true,htm=true,pdf=true,svg=true,docx=true,doc=true,
  bmp=true,tif=true,tiff=true,avif=true,heic=true}
function M.viewer(path,media)
  local ext=(path:match('%.([^./]+)$') or ''):lower()
  if images[ext] then return 'image' end
  if rendered[ext] or media~='text/plain' then return 'external' end
  return (ext=='md' or ext=='markdown') and 'markdown' or 'text'
end
function M.question(name)
  return 'No native Rex viewer for '..name..'. Open with OS default app? [y/N]'
end
local function open_file(m,x,browser)
  local name=basename(x)
  if not name or name:find('%c') or clean(name)~=name then m.notice='Cannot display filename safely.'; return end
  local fx={type='export',item=x,browser=browser}
  fx.viewer=M.viewer(name,x.media)
  if not browser and fx.viewer=='external' then
    fx.external=true
    fx.question=M.question(name)
    m.mode,m.confirm,m.visible='confirm',fx,false
    return
  end
  return issue(m,fx)
end
local function blocked_mark(m,x)
  if not x then return 'Select a row first.' end
  if x.safe_actions then
    local reason=x.kind=='workspace' and x.summary=='default' and 'default workspace' or x.protected or
      (x.kind=='session' and x.id==m.opts.session and 'current session') or
      (x.reason and x.reason~='' and x.reason) or (x.status..' '..x.kind)
    return 'Protected: '..reason..(can_shell(x) and ' — press o to inspect' or '')
  end
  if x.repo then
    if x.error~='' then return 'Cannot push: the repository check failed.' end
    if x.ahead_count==0 then return 'Nothing to push.' end
    return 'Cannot push: '..no_plan(x)
  end
  if x.groups then return 'Select an open Beads task.' end
  return m.view=='projects' and 'No unread reports.' or 'Already read.'
end
local kinds={s='session',t='tab',w='workspace'}
local function mark(m,k)
  if k=='!' or k=='U' then m.marks={}; return end
  if m.stale then m.notice='Refresh with g first.'; return end
  if k=='m' or k=='u' then
    local x=current(m)
    local id=x and mark_key(m,x)
    if k=='m' and not id then m.notice=blocked_mark(m,x); return end
    if id then m.marks[id]=k=='m' or nil end
    select_row(m,m.pos+1)
    return preview(m)
  end
  local seen={}
  for _,x in ipairs(m.list) do
    local id=mark_key(m,x)
    if id and not seen[id] and (k=='a' or k=='toggle' or (m.view=='housekeeping' and x.kind==kinds[k])) then
      seen[id]=true
      if k=='toggle' and m.marks[id] then m.marks[id]=nil else m.marks[id]=true end
    end
  end
end
local function job_for(m,x)
  local action=eligible(m,x)
  local job={mark=mark_key(m,x),action=action,target=x.id}
  if action=='resolve' then
    job.type,job.category='resolve','close tasks'
    job.title,job.updated_at,job.coordinator,job.revision=x.title,x.updated_at,x.coordinator,x.revision
    job.label=x.id..' · '..(x.project or 'No project')..' · '..x.title..
      (x.worker and x.worker.live=='running' and ' · live worker: x skips this task, S stops the worker' or '')
    job.question='Close '..x.id..' and clear attention labels?'
    job.progress='Closing '..x.id
    job.done='Closed '..x.id
  elseif action=='mark-read' then
    job.type,job.argv,job.host='write',command(x,action),m.opts.host
    job.file=x.project..'/'..x.kind
    job.done='Marked read'
    job.label='mark read: '..job.file..' / '..title(m,x)
    job.category='read entries'
  elseif action=='read' then
    job.type,job.argv='archive',{'read',x.project,'--all','--json'}
    job.done='Marked '..x.project..' read'
    job.label='mark all read: '..x.project
    job.category='read projects'
  elseif x.repo then
    local what,how=push_plan(x)
    job.type,job.name='terminal',basename(x)
    local p=x.push
    job.remote,job.url,job.bookmark,job.ref=p.remote,p.url,p.bookmark,p.ref
    job.commit,job.local_commit,job.remote_commit=p.commit,p.local_commit,p.remote_commit
    job.head,job.move=p.head or '',p.move and true or false
    job.label=x.path..': '..what..'\n  '..table.concat(push_scope(x),'\n  ')..'\n  after the same checks: '..how
    job.question='Push '..what..' in '..job.name..'?'
    job.done='Pushed '..what..' in '..job.name..'. '..p.ref..' on '..p.remote..' holds '..p.commit:sub(1,8)..'.'
    job.current='Nothing pushed in '..job.name..': '..p.ref..' on '..p.remote..' already holds '..p.commit:sub(1,8)..'.'
    job.category='push repositories'
  else
    job.type='act'
    job.name=item_label(x)
    job.argv={'housekeeping','act','--kind',action,'--target',x.id,'--yes'}
    job.done='Done: '..words(action)..'.'
    job.progress=words(action)..' '..item_label(x)
    job.category=({['kill-session']='end empty sessions',['close-tab']='close idle tabs',
      ['forget-workspace']='forget missing workspaces'})[action]
    job.question=review_action[action]..': '..item_label(x)..'?'
    if action=='trash-workspace' then
      local name=basename(x)
      job.forget=x.status=='landed'
      job.category=job.forget and 'forget + trash landed workspaces' or 'trash dangling folders'
      job.question=job.forget and 'Forget '..name..' and move to Trash?' or 'Move forgotten '..name..' to Trash?'
      job.done='Moved '..name..' to Trash'
      table.insert(job.argv,'--expect')
      table.insert(job.argv,x.status)
    end
    table.insert(job.argv,'--json')
    job.label=action..' '..x.id..' ('..item_label(x)..' / '..x.status..')'
  end
  return job
end
local function confirm(m,x)
  if m.stale then m.notice='Refresh with g first.'; return end
  local jobs,counts,categories,labels={},{},{},{}
  local n,seen=marked(m),{}
  for _,row in ipairs(m.list) do
    local id=mark_key(m,row)
    if id and not seen[id] and ((n==0 and row==x) or m.marks[id]) then
      seen[id]=true
      local job=job_for(m,row)
      table.insert(jobs,job)
      table.insert(labels,job.label)
      local c=job.category
      if not counts[c] then table.insert(categories,c); counts[c]=0 end
      counts[c]=counts[c]+1
    end
  end
  if #jobs==0 then m.notice=blocked_mark(m,x); return end
  if n>0 and #jobs~=n then m.notice='Selection changed. Refresh with g.'; return end
  local first=jobs[1]
  local fx={jobs=jobs,index=0,revisions={},ok=0,failed=0,skipped=0}
  if first.type=='terminal' then fx={type='terminal',pushes=jobs,target=first.target} end
  if #jobs==1 then
    if first.type=='write' then return execute(m,fx) end
    fx.question=first.question or (first.label..'?')
  else
    for i,c in ipairs(categories) do categories[i]=c..': '..counts[c] end
    fx.question='Execute on '..n..' marked items: '..table.concat(categories,', ')..'?'
  end
  fx.review=table.concat(labels,'\n')
  if first.type=='resolve' then return prepare(m,fx) end
  m.mode,m.confirm,m.visible,m.offset='confirm',fx,false,0
end
-- The board stops only a worker that this Rex host runs and can verify.
-- jeeves worker stop checks the receipt, the pane and the process again.
local unstoppable={unknown='cannot verify its tab',dormant='dormant, resume it first',resuming='resuming',
  unconfirmed='launch not confirmed',unattached='launch not confirmed'}
local function stop_block(m,w)
  local name=w.name or ''
  if name=='' or name:find('%c') or clean(name)~=name or name:sub(1,1)=='-' then return 'unsafe worker name' end
  if unstoppable[w.live] then return unstoppable[w.live] end
  if w.backend~='rex' or w.host_id~=m.opts.host then return 'not on this Rex host' end
end
-- The worker that the sheet shows. jeeves worker stop refuses a receipt that no
-- longer holds these values, for example after a resume or a new launch.
local function incarnation(w)
  local g=w.generation
  local function id(v) return type(v)=='string' and v~='' and not v:find('%c') and v:sub(1,1)~='-' and v end
  if type(g)~='number' or g<0 or g%1~=0 then return end
  local e={task=id(w.task_id),generation=('%d'):format(g),agent_session=id(w.agent_session_id),block=id(w.block_id)}
  return e.task and e.agent_session and e.block and e
end
local function stop(m,x)
  if m.stale then m.notice='Refresh with g first.'; return end
  local n,found=marked(m),0
  local jobs,labels,skipped,seen,ids,bare={},{},{},{},{},0
  for _,row in ipairs(m.list) do
    local id=mark_key(m,row)
    if (n==0 and row==x) or (n>0 and id and m.marks[id]) then
      if id and not ids[id] then ids[id],found=true,found+1 end
      local w=not row.coordinator_row and row.worker
      if not w then bare=bare+1
      elseif not seen[w] then
        seen[w]=true
        local label=tostring(w.name)..' · '..row.id..' · '..((row.attention or row.status or 'unknown'):gsub('_',' '))
        local why=stop_block(m,w)
        local expect=not why and incarnation(w)
        if not why and not expect then why='worker identity incomplete, refresh with g' end
        if why then skipped[#skipped+1]='Skipped '..label..': '..why
        else
          jobs[#jobs+1]={type='stop',name=w.name,expect=expect,target=row.id,mark=id,progress='Stopping '..w.name,
            done='Stopped '..w.name..'.'..(id and ' Press x to close '..row.id..'.' or '')}
          labels[#labels+1]=label
        end
      end
    end
  end
  if n>0 and found~=n then m.notice='Selection changed. Refresh with g.'; return end
  if #jobs==0 then
    m.notice=skipped[1] or (n>0 and 'No worker on the marked rows.') or (not x and 'Select a row first.') or
      (x.coordinator_row and 'Stop a coordinator with jeeves stop, not from the board.') or 'No worker on this row.'
    return
  end
  local fx={jobs=jobs,index=0,revisions={},ok=0,failed=0,skipped=0,stop=true}
  fx.question=#jobs==1 and 'Stop worker '..jobs[1].name..' and close its tab?' or
    'Stop '..#jobs..' workers and close their tabs?'
  local summary=#jobs..(#jobs==1 and ' worker' or ' workers')..' selected'
  if bare>0 then summary=summary..' ('..bare..(bare==1 and ' row has' or ' rows have')..' no worker)' end
  table.insert(labels,1,summary..': worker · task · status')
  for _,line in ipairs(skipped) do labels[#labels+1]=line end
  labels[#labels+1]='Each task stays open. Press x afterwards to close it.'
  fx.review=table.concat(labels,'\n')
  m.mode,m.confirm,m.visible,m.offset='confirm',fx,false,0
end
function M.reduce(m,e)
  if e.type == 'result' then return complete(m,e) end
  local k = e.key or ''
  if m.progress or m.pending=='link' or m.pending=='terminal' or m.pending=='archive' or m.pending == 'write' or m.pending=='act' or m.saved then return end
  if e.type=='poll' then
    if m.view=='tasks' and not m.pending and m.mode=='list' then return refresh(m,'poll') end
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
    m.project,m.parent,m.restore,m.only=nil,nil,nil,nil
    m.commits=false
    return change(m,view)
  end
  if m.mode ~= 'list' then
    if m.pending then return end
    if m.mode=='filter' then return filter_key(m,k,e.text,e.project) end
    if m.mode=='pick' then return pick_key(m,k,e.text) end
    return modal(m,k,e.text)
  end
  local x = current(m)
  if m.pending then return end
  if m.prefix then
    m.prefix,m.notice=nil,''
    if k=='a' or k=='!' or k=='U' or (m.view=='housekeeping' and kinds[k]) then return mark(m,k) end
    return
  end
  if k == 's' or k == 'y' then return end
  if m.view=='tasks' and (k=='Enter' or k=='J') and m.stale and m.notice~='' then return end
  m.notice = ''
  if markable[m.view] then
    if k=='*' then
      m.prefix=true
      m.notice=m.view=='housekeeping' and '* s sessions  t tabs  w workspaces  a all  ! clear  q cancel' or '* a all eligible  ! clear  q cancel'
      return
    end
    if k=='m' or k=='u' or k=='U' or k=='t' then return mark(m,k=='t' and 'toggle' or k) end
    if k=='x' or (k=='P' and m.view=='local-changes') then return confirm(m,x) end
  end
  if m.view=='tasks' and k=='S' then return stop(m,x) end
  if m.view=='tasks' and k=='Enter' then k='J' end
  if m.view=='tasks' and x then
    if k=='i' then m.technical,m.scroll=not m.technical,0; return end
    if k=='o' and not x.worker and x.project and x.rank==4 and not m.stale then return drill(m,'research',x.project) end
    if k=='r' then
      if m.stale or not x.task then m.notice='Select a task with current details. Press g to refresh.'; return end
      m.target,m.target_host,m.draft=x,m.opts.host,''
      return input(m)
    end
    if k=='o' and x.coordinator_row and not m.stale then return issue(m,{type='terminal',target=x.worker.cwd}) end
  end
  if k == 'g' or k == 'R' or (k=='r' and (m.stale or not x or not x.kind or x.safe_actions)) then return refresh(m,'manual')
  elseif k=='o' and x and not m.stale and (m.view=='local-changes' or
      (m.view=='housekeeping' and can_shell(x))) then
    return issue(m,{type='terminal',target=x.status=='missing' and x.repository or x.path})
  elseif k=='L' and x then
    if m.stale then m.notice='Refresh first.'; return end
    local links=markdown(detail(m,x))
    if #links==0 then m.notice='No links in this entry.'
    elseif #links==1 then return open_link(m,links[1])
    else m.mode,m.links,m.choice='links',links,1 end
  elseif k=='C' and x then
    local items=snippets(m,x)
    if #items==1 then return copy(m,items[1]) end
    m.mode,m.copies,m.choice='copy',items,1
  elseif k=='a' and scopes[m.view] then
    m.show_all=not m.show_all
    rebuild(m,false); prune(m)
    return preview(m)
  elseif (k=='M' or k=='c') and (m.view=='projects' or m.view=='decisions' or m.view=='reports') then
    if m.stale then m.notice='Refresh first.'; return end
    if k=='c' then return issue(m,{type='archive',closed=true,argv={'read','--closed','--json'}}) end
    local project=x and x.project or m.project
    if not project then m.notice='Select a project first.'; return end
    local p=m.data.projects[find(m.data.projects,project,'project')]
    local fx={type='archive',action='read',question='Mark all '..project..' reports read?',argv={'read',project,'--all','--json'}}
    if p and unread_count(p)<=1 then return issue(m,fx) end
    fx.review='jeeves read '..project..' --all'
    m.mode,m.confirm,m.visible,m.offset='confirm',fx,false,0
  elseif k=='B' and not (x and x.source) then return
  elseif k=='q' or k=='Escape' or k=='h' or k=='Left' or k=='Backspace' then return back(m,k=='q')
  elseif k=='?' then m.help_mode,m.help_scroll,m.mode,m.scroll='list',m.scroll,'help',0
  elseif k=='/' then
    m.mode='filter'
  elseif k=='i' and m.view~='tasks' then return launch(m,{view='reports'})
  elseif k=='o' and x and x.project and not m.stale and (m.view=='projects' or x.kind or (x.groups and not x.worker and m.worker==0)) then
    return issue(m,{type='terminal',project=x.project})
  elseif k=='f' and m.view~='research' then
    local project=m.project or x and x.project
    if project then return drill(m,'research',project) end
    m.notice='Select a project first.'
  elseif k=='a' and m.view=='reports' then
    if m.section=='unread' then m.section=nil else m.section='unread' end
    rebuild(m,false); prune(m)
  elseif k=='v' and m.view=='reports' then
    if not m.section then m.section='unread'
    elseif m.section=='unread' then m.section='log'
    else m.section=nil end
    rebuild(m,false); prune(m)
  elseif k=='D' and m.view~='decisions' then
    local fx=drill(m,'decisions',m.project)
    m.decisions,m.needs_you,fx.decisions,fx.needs_you=true,false,true,false
    return fx
  elseif m.view=='projects' and x and (k=='Enter' or k=='l' or k=='Right') then
    m.previous_project=x.project
    return drill(m,'reports',x.project)
  elseif k == 'v' and m.view == 'tasks' then
    m.group = m.group % #groups + 1; rebuild(m,false); prune(m); return preview(m)
  elseif (k=='Enter' or k=='o' or k=='B') and x and x.source then
    if m.stale then m.notice='Stale data. Refresh with R before acting.'; return end
    return open_file(m,x,k=='B')
  elseif k=='Right' or k=='l' then m.reader,m.scroll=x~=nil,0
  elseif k=='Enter' or k=='Tab' or k=='Shift+Tab' then m.reader,m.scroll=x and not m.reader,0
  elseif move(k,0,1) then
    local to=math.max(1,math.min(#m.list,move(k,m.pos,m.page or 1)))
    -- A list that cannot move in this direction passes the key to the
    -- details. A board with one row then scrolls with no change of focus.
    if m.reader or to==m.pos then m.scroll=math.max(0,move(k,m.scroll,m.page or 1))
    else select_row(m,to); return preview(m) end
  elseif not ({m=true,r=true,o=true,B=true,J=true,w=true})[k] then return
  elseif m.stale then m.notice='Stale data. Refresh with R before acting.'
  elseif not x then m.notice='Select a row first.'
  elseif k=='w' or k=='J' then
    local ws = workers(m,x)
    local w = ws[m.worker] or x.worker
    if not x.groups then m.notice='Select a task to use workers.'
    elseif #ws==0 then m.notice='No running worker for this task.'
    elseif k=='w' then m.worker,m.reader,m.scroll=m.worker%#ws+1,true,0
    elseif not w then m.notice='Choose a linked worker with w first.'
    elseif w.live=='unknown' then m.notice='Cannot verify worker. Check Rex with jeeves doctor.'
    elseif w.live~='running' then m.notice='Worker is not running.'
    elseif w.backend~='rex' or w.host_id~=m.opts.host then m.notice='Worker is not on this Rex host.'
    else return issue(m,{type='jump',worker=w}) end
  elseif k=='r' then
    if not x.kind or x.safe_actions then m.notice='Select a report entry, not a task or file.'
    else
      m.target,m.target_host,m.scroll = x,m.opts.host,0
      m.draft=''; return input(m)
    end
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
  if method=='pushed' then
    -- Six counters from the push split. op names the batch. done counts the
    -- repositories that finished, and current those that needed no push.
    -- stage says where the next one stopped: 1 refused before any change,
    -- 2 failed before the push command ran. After the push command, the split
    -- reads the remote, and the remote decides: 3 its ref did not change, 4 it
    -- holds the commit although the command failed, 5 it holds another commit,
    -- 6 it cannot be read. code is the exit status. It never decides alone
    -- whether the remote took the push. moved says what happened to the local
    -- bookmark: 1 the split moved it, 2 a fetch changed it, 3 both.
    local batch=m.pushed
    local names={'op','done','current','code','stage','moved'}
    for _,name in ipairs(names) do
      local n=args[name]
      if type(n)~='number' or n%1~=0 or n<0 then return nil,'invalid push result' end
      names[name]=true
    end
    for name in pairs(args) do
      if not names[name] then return nil,'invalid push result' end
    end
    -- A late or repeated report belongs to another batch. It changes nothing.
    if not batch or args.op~=batch.op then return nil,'stale push result' end
    local jobs,done,current,code,stage,moved=batch.jobs,args.done,args.current,args.code,args.stage,args.moved
    if code>255 or stage>6 or moved>3 or current>done or done>#jobs or (stage==0)~=(done==#jobs) or
        (stage==0 and (code~=0 or moved~=0)) or (code==0 and (stage==1 or stage==2 or stage==4)) then
      return nil,'invalid push result'
    end
    m.pushed=nil
    local sent=done-current
    local notice
    if stage==0 and #jobs==1 then notice=current==1 and jobs[1].current or jobs[1].done
    elseif stage==0 then
      notice=(sent==0 and 'Nothing pushed.' or 'Pushed '..sent..(sent==1 and ' repository.' or ' repositories.'))..
        (current>0 and ' '..current..(current==1 and ' was' or ' were')..' already current.' or '')
    else
      local job=jobs[done+1]
      local where=job.ref..' on '..job.remote
      local short=job.commit:sub(1,8)
      notice=stage==1 and 'Push refused in '..job.name..': the repository or the remote changed after the review. Nothing pushed there.' or
        stage==2 and 'Push failed in '..job.name..' (exit '..code..') before the push command ran. Nothing pushed there.' or
        stage==3 and 'Not pushed in '..job.name..' (exit '..code..'): '..where..' is still at '..job.remote_commit:sub(1,8)..
          '. The remote did not change.' or
        stage==4 and 'Push landed in '..job.name..': the push command failed (exit '..code..'), but '..where..' holds '..short..'.' or
        stage==5 and 'Push not verified in '..job.name..' (exit '..code..'): '..where..' holds neither '..short..
          ' nor the reviewed '..job.remote_commit:sub(1,8)..'.' or
        'Push outcome unknown in '..job.name..' (exit '..code..'): the split cannot read '..where..
          '. Inspect the remote before you retry.'
      -- A change of the local bookmark stays. The board never moves a bookmark back.
      if moved%2==1 and stage~=4 then notice=notice..' Bookmark '..job.bookmark..' moved to '..short..' there and stays.' end
      if moved>=2 then notice=notice..' A fetch changed bookmark '..job.bookmark..' there.' end
      notice=notice..' Read the split.'..(#jobs>1 and ' '..sent..' of '..#jobs..' pushed.' or '')
    end
    if m.prefix or m.pending or m.saved or m.mode~='list' or m.view~='local-changes' then
      m.notice=notice
      return {accepted=true}
    end
    m.saved={notice=notice,pos=m.pos}
    return {accepted=true},refresh(m)
  end
  if method~='show' and next(args) then return nil,'invalid argument' end
  local x = current(m)
  if method=='summary' then
    return {view=view_name(m),selected_id=x and not x.repo and not x.safe_actions and x.id or nil,
      stale=m.stale,count=#m.list,target=on_target(m) and m.only.label or nil,key=on_target(m) and m.only.key or nil}
  end
  if m.prefix or m.pending or (m.mode~='list' and
     not (method=='show' and (m.mode=='help' or m.mode=='filter' or m.mode=='pick'))) then
    return nil,'Finish the current action before switching views.'
  end
  if method=='refresh' then return {accepted=true},refresh(m,'manual') end
  local fields={client_id='string',session_id='string',host_id='string',view='string',command='string',project='string',
    decisions='boolean',needs_you='boolean',commits='boolean',task='string',entry='string',target='string',key='string'}
  for key,value in pairs(args) do
    if fields[key]~=type(value) then return nil,'invalid argument' end
  end
  -- A tab title is the only free text. It names a decision and runs nothing.
  local function bad(value,pattern,limit)
    return value and value~='' and (#value>limit or not value:match(pattern))
  end
  if bad(args.task,'^%w[%w._-]*$',96) or bad(args.entry,'^%x+$',64) or bad(args.key,'^[%w._|-]+$',400) or
     bad(args.target,'^Jeeves: [^%c]+$',160) or (args.target or ''):find('\194[\128-\159]') then
    return nil,'invalid selection'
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
local function lines(s,width,measure,literal)
  local out={}
  local function wrap(spans,pad,bullet,code)
    pad=math.min(pad,math.floor(width/2))
    local indent=pad+(bullet and width-pad>3 and 2 or 0)
    local row,n={},0
    local function append(text,style,cells)
      local prev=row[#row]
      if prev and prev.style==style then prev.text=prev.text..text
      else row[#row+1]={text=text,style=style} end
      n=n+cells
    end
    local function flush()
      out[#out+1]=row
      row,n={},0
      if indent>0 then append(string.rep(' ',indent),'text',indent) end
    end
    if pad>0 then append(string.rep(' ',pad),'text',pad) end
    local space=false
    for _,span in ipairs(spans) do
      local style=span.style
      if code then
        for c in span.text:gmatch(scalar) do
          local cw=measure(c)
          if n+cw>width then flush() end
          if cw<=width then append(c,style,cw) end
        end
        flush()
        return
      end
      if span.text:find('^%s') then space=true end
      for word,gap in span.text:gmatch('(%S+)(%s*)') do
        local w=measure(word)
        if space and n+1+w>width then flush()
        elseif space then append(' ',style,1) end
        if n+w<=width then append(word,style,w)
        else
          for c in word:gmatch(scalar) do
            local cw=measure(c)
            if n+cw>width then flush() end
            if n+cw<=width then append(c,style,cw) end
          end
        end
        space=gap~=''
      end
    end
    flush()
  end
  if literal then wrap({{text=s,style='text'}},0,false,true)
  else markdown(s,wrap) end
  return out
end
local function body(x)
  local date,s=report(x)
  return (date~='' and '# '..date..'\n' or '')..s
end
local function latest_update(comments)
  for n=#comments,1,-1 do
    local text=comments[n].text
    local s=text:lower():gsub('^%s*[%*#%-]*%s*','')
    -- A launch note can name its attempt before the colon.
    if s~='' and not (s:match('^launch intent%f[%W]') or s:match('^launched%s') or
       s:match('^launch receipt%f[%W]') or s:match('^attempt[%s%-]+%d+.-launch') or
       s:match('^attempt%-%d+%.md') or s:match('^rex:') or s:match('^worker receipt:')) then
      return text
    end
  end
end
function detail(m,x)
  if not x then return '' end
  if m.view=='projects' then
    return ('# %s\nUnread %d | Decisions %d | Needs you %d\nEnter for reports. f for files.'):format(
      title(m,x),x.unread or 0,x.decisions or 0,x.needs_you or 0)
  end
  if x.repo then
    local count=x.ahead_count..(x.ahead_count==1 and ' local commit' or ' local commits')
    local rows={'# '..basename(x)..' / '..count,x.path}
    if x.error~='' then rows[#rows+1]=x.error
    elseif can_push(x) then
      local what,how=push_plan(x)
      rows[#rows+1]='Push (P): '..what
      for _,line in ipairs(push_scope(x)) do rows[#rows+1]=line end
      rows[#rows+1]=how
      if x.push.count<x.ahead_count then rows[#rows+1]=(x.ahead_count-x.push.count)..' other local commits stay local.' end
    elseif not x.remote then rows[#rows+1]='No remote configured'
    elseif x.push and x.ahead_count>0 then rows[#rows+1]='Cannot push: '..no_plan(x) end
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
    local action=eligible(m,x)
    if action then
      if x.reason and x.reason~='' then rows[#rows+1]=x.reason end
      local failure=m.failures[mark_key(m,x)]
      if failure then rows[#rows+1]='Last attempt failed: '..failure end
      rows[#rows+1]='\nx  '..cleanup_label(x,action)
    else rows[#rows+1]=blocked(x) end
    return table.concat(rows,'\n')
  end
  if x.kind then return body(x) end
  if x.source then
    return table.concat({'# '..basename(x),x.path,size(x.bytes)..'  Revision '..x.revision:sub(1,12),
      x.base and (x.base..'..'..x.head) or '', 'o open / B export directory'},'\n')
  end
  if x.coordinator_row then
    local w=x.worker
    if not m.technical then return '# '..w.name..' · '..w.role..' [running]\nLive tab ready: Enter to jump · o for shell · i for technical details' end
    return table.concat({'# '..w.name..' / '..w.role,w.live..' | '..w.phase..' | PID '..w.pid,
      w.agent..' '..w.model,'Directory: '..w.cwd,'Session: '..w.session_id,
      'Window: '..w.window_id,'Block: '..w.block_id},'\n')
  end
  local rows={'# '..(x.task and x.task.title or x.title)..' · '..x.id..' · '..(x.project or 'No project')..' '..badges(x)}
  local comments=x.task and x.task.comments or {}
  if not m.technical then
    local prompt
    if x.worker and x.worker.live=='running' then
      prompt='Live tab ready: Enter to jump · r to reply · S to stop worker, then x to close'
    elseif x.status=='closed' then prompt='Closed: r to comment'
    elseif x.rank==1 then prompt='Waiting on you: r to answer and wake coordinator · x to resolve'
    elseif x.rank==4 then prompt='Ready for review: '..(x.project and 'o for evidence · ' or '')..'r to comment · x to accept and close'
    else prompt='r to reply · x to close task' end
    -- A worker whose tab or process is gone still holds a receipt. S clears it.
    if x.worker and x.worker.live~='running' and x.status~='closed' then prompt=prompt..' · S to stop worker' end
    rows[2]=prompt..' · i for technical details'
    local failure=m.failures[mark_key(m,x)]
    if failure then rows[#rows+1]='Stop failed: '..failure end
    local update=latest_update(comments)
    if update then
      rows[#rows+1]=x.rank==1 and '# What is needed' or '# Latest update'
      rows[#rows+1]=update
    end
    if x.task and (x.task.description or '')~='' then
      rows[#rows+1]='# Description'
      rows[#rows+1]=x.task.description
    end
    return table.concat(rows,'\n')
  end
  rows[2]='Technical details · i to return'
  if x.coordinator then rows[#rows+1]='Coordinator: '..x.coordinator end
  if x.updated_at then rows[#rows+1]='Updated: '..x.updated_at end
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
    if w.coordinator then rows[#rows+1]='Worker coordinator: '..w.coordinator end
    if w.cwd then rows[#rows+1]='Directory: '..w.cwd end
    if w.session_id then rows[#rows+1]='Rex: '..w.session_id..' / '..(w.window_id or '')..' / '..(w.block_id or '') end
    if w.agent_session_id then rows[#rows+1]='Agent session: '..w.agent_session_id end
    if w.phase then rows[#rows+1]=w.phase..(w.pid and ' | PID '..w.pid or '')..' '..(w.model or '') end
  end
  for n=#comments,1,-1 do
    local c=comments[n]
    rows[#rows+1]='# '..(c.author or '')..' / '..(c.created_at or '')
    rows[#rows+1]=c.text
  end
  return table.concat(rows,'\n')
end
local function help(m)
  local x=current(m)
  local rows={'# Jeeves cockpit / '..({projects='Projects',decisions='Unread',research='Files',reports='Report entries',
    tasks='Work',['local-changes']='Local Changes',housekeeping='Housekeeping'})[m.view]}
  local function add(s) rows[#rows+1]=s end
  if m.view=='tasks' then
    add('Q = queue rank (lower first) | 3m = 3 minutes since progress')
    add('v cycle groups | i technical details')
    if x and x.worker and x.worker.live=='running' then add('Enter/J jump to live Rex pane') end
    if x and x.task then add('r reply in Beads | Enter sends and notifies | Esc cancels') end
    add('S stop worker and close its tab: marked rows or current row | y confirm')
  end
  if markable[m.view] then
    add('m mark + advance | u unmark + advance | U clear all | t invert')
    add('* a mark eligible | * ! clear | Esc cancel prefix')
    if m.view=='housekeeping' then add('* s empty sessions | * t idle tabs | * w safe workspaces') end
    add('x '..(m.view=='tasks' and 'close' or m.view=='housekeeping' and 'clean up' or m.view=='local-changes' and 'push' or 'mark read')..': marked rows or current row')
  end
  if x then
    if m.view=='projects' then add('Enter project reports | f files | o project shell')
    elseif m.view=='tasks' then
      if x.coordinator_row then add('o coordinator shell')
      elseif x.worker or (x.project and x.rank==4) then add('o open evidence') end
    elseif x.source then add('Enter/o open file | B browse export directory')
    else add('Enter switch panes') end
    if x.repo then
      if can_push(x) then add('P push in split | y confirm | any other key cancels') end
      add('o open shell')
    elseif x.safe_actions then
      if can_shell(x) then add('o open shell in workspace or repository') end
      add('x review cleanup | y confirm | any other key cancels')
    elseif m.view~='tasks' and x.groups and not x.coordinator_row and #workers(m,x)>0 then add('w select worker | J focus worker | o worker evidence')
    elseif x.kind and not x.safe_actions then
      add('o project shell | f files | r reply | Enter sends | Esc cancels')
      add('Others can see and submit drafts. Never type secrets.')
    end
  end
  if m.view=='tasks' then
    add('Groups: All Active / Needs You / Running / In Review')
    add('x close and clear attention labels | a task with a live worker is skipped: stop it with S first')
    add('Others can see and submit drafts. Never type secrets.')
  end
  if scopes[m.view] then add('a toggle all / '..scopes[m.view]:lower()..' | g refresh') end
  if m.view=='projects' or m.view=='reports' or m.view=='decisions' then
    add('M read whole project | c archive closed-task progress')
  end
  if m.view=='reports' then add('v cycle Unread / Read / All | a unread or all') end
  add('1 projects | D unread and decisions | f project files')
  add('L open link | multiple links: Up/Down, Enter open, Esc cancel')
  add('C copy from details: command, code, link, path or ID | Enter or 1-9 copy | C C all details')
  add('# Move around')
  add('n/j/Down next | p/k/Up previous | </> first/last')
  add('In details, and at the end of the list, the same keys scroll the details')
  add('Space/PageDown next page | b/PageUp previous page')
  add('/ p pick a project: type, Up/Down/Tab, Enter | exact name only')
  add('/ k or / n keyword | Enter apply | Esc cancel')
  add('/ Backspace or / u pop last | / / clear filters')
  if m.lanes then add('Tab/Shift+Tab board/details | h/Left previous lane | l/Right next lane | Backspace back')
  else add('Tab/Shift+Tab list/details | l/Right forward | h/Left/Backspace back') end
  add('g refresh | q back one level or quit at root | Esc back')
  add('# Switch views')
  add('1 Reports | 2 Work | 3 Local Changes | 4 Housekeeping')
  return table.concat(rows,'\n')
end
local function screen(m)
  if m.mode=='help' then return help(m) end
  if m.mode=='list' or m.mode=='filter' or m.mode=='pick' then return detail(m,current(m)) end
  local hint = ({edit='Shared grid: never type secrets or credentials.',
    retry='Check before retrying. r reopens your reply.',conflict='Check outcome. R reloads.',
    discard='Discard your reply? y / n',sending='Sending...'})[m.mode]
  local target=m.target.task and ('Beads comment on '..m.target.id..' | Notify '..m.target.coordinator)
    or m.target.project..' / '..m.target.kind
  return hint..'\n'..target..'\n'..
    (m.draft and '# Your reply\n'..m.draft..'\n# In reply to\n' or '')..(m.target.task and detail(m,m.target) or body(m.target))
end
local function scope_text(m)
  local scope = m.view=='research' and 'Files' or
    m.view=='reports' and (m.section=='unread' and 'Unread' or m.section=='log' and 'Read' or 'All') or
    m.view=='decisions' and (m.needs_you and 'Needs you' or m.decisions and 'Unread & Decisions' or 'Unread') or ''
  if m.view=='decisions' and on_target(m) then
    local x=m.list[1]
    -- One entry needs no list scope. Name what it is.
    if m.only.entry then scope=not x and 'One entry' or x.kind=='decisions' and 'One decision' or 'One progress update'
    else scope=scope..(m.only.task and ' · '..m.only.task or '') end
  end
  local active=scopes[m.view]
  if active then
    local total=#(m.data[m.view] or {})
    scope=m.show_all and ('All (%d) · [a] %s'):format(total,active:lower()) or
      ('%s (%d of %d) · [a] all'):format(active,#m.list,total)
    if m.view=='tasks' and m.group>1 then scope=scope..' / '..words(groups[m.group]) end
  end
  return scope
end
local function filter_label(m)
  if #m.filters==0 then return '' end
  local chips={#m.list..'/'..m.total}
  for _,kind in ipairs({'project','task','keyword'}) do
    for _,f in ipairs(m.filters) do
      if f.kind==kind then chips[#chips+1]='['..kind..': '..(f.name or f.query)..(f==m.editing and '_' or '')..']' end
    end
  end
  -- The header drops the group control while filters show, so name the group here.
  if m.view=='tasks' and m.group>1 then chips[#chips+1]='[group: '..words(groups[m.group]):lower()..']' end
  return table.concat(chips,' ')
end
local function header(m,width,measure)
  local view = ({work='Work',reports='Reports',['local-changes']='Local Changes',housekeeping='Housekeeping'})[view_name(m)]
  local scope = scope_text(m)
  local status = m.pending=='load' and 'Loading...' or m.stale and 'STALE' or
    'refreshed '..((m.at or ''):match('%d%d:%d%d') or '--:--')
  local filter = filter_label(m)
  local focus = ({help='Help',confirm='Confirm',copy='Copy',retry='Reply',discard='Discard reply',filter='Filter',pick='Project'})[m.mode]
    or (m.reader and 'Reader' or 'List')
  local left = view..' '..m.pos..'/'..#m.list
  local context=(scope~='' and ' | '..scope or '')..(m.project and ' | '..m.project or '')
  if filter~='' then
    left,context=width<64 and '' or view..' ',''
  end
  if marked(m)>0 then left=left..' | '..marked(m)..' marked'..(filter~='' and ' ' or '') end
  local right=focus..' | '..status
  if measure(left..context..filter..right)+2>width then right=right:gsub('refreshed ','') end
  if measure(left..context..filter..right)+2>width then right=m.stale and 'STALE' or focus end
  if measure(left..context..filter..right)+2>width and not m.stale then right='' end
  local available=math.max(0,width-measure(left..right)-2)
  left=left..clip(context,math.max(0,available-measure(filter)),measure)..clip(filter,available,measure)
  return left..string.rep(' ',math.max(2,width-measure(left..right)))..right
end
local function footer(m,width,progress)
  if m.notice~='' then return m.notice,'notice' end
  if m.mode=='filter' then
    if not m.editing then
      return width<50 and 'p project  k keyword  u pop  / clear  Esc' or
        '/ p project  k keyword  u pop  / clear  Esc cancel','footer'
    end
    return m.editing.kind..': '..m.editing.query..'_  Enter apply  Esc cancel','footer'
  end
  if m.mode=='pick' then
    return width<50 and 'Up/Down  Enter apply  Esc' or 'Type to narrow  Up/Down/Tab choose  Enter apply  Esc cancel','footer'
  end
  local hint = ({help='n/p scroll  </> ends  q/Esc/? back',
    retry='r reopen  n/p scroll  q/Esc discard',discard='Discard reply? y discard  n keep',
    conflict='R reload  n/p scroll  q/Esc cancel',
    edit='Shared session: never type secrets or credentials.',sending='Sending...'})[m.mode]
  if hint then
    if progress and #hint+#progress+2<=width then hint=hint..string.rep(' ',width-#hint-#progress)..progress end
    return hint,'footer'
  end
  local x=current(m)
  local quit=(m.reader or m.parent) and 'back' or 'quit'
  -- Keep the escape route visible even in a narrow side split.
  local tail='? keys  q '..quit
  local row=''
  local function offer(h)
    if h and h~='' and #row+#h+2+#tail<=width then row=row..h..'  ' end
  end
  if x then
    offer('n/p')
    if m.lanes and not m.reader then offer('h/l lane') end
    offer(m.reader and (m.lanes and 'Tab board' or 'Tab list') or 'Tab detail')
  end
  if m.view=='projects' and x then offer('Enter reports') end
  if markable[m.view] then offer('m mark'); offer('x '..(m.view=='tasks' and 'close' or m.view=='housekeeping' and 'cleanup' or m.view=='local-changes' and 'push' or 'read')) end
  if m.has_links then offer('L links') end
  if x then offer('C copy') end
  if progress then offer(progress) end
  if m.view=='projects' then
    if x then offer('f files'); offer('M read') end
    offer('c closed')
  elseif m.view=='tasks' then
    if x and x.worker then offer('Enter/J jump') end
    if marked(m)>0 or (x and x.worker and not x.coordinator_row) then offer('S stop') end
    if x and x.task then offer('r reply (Enter sends)') end
    if x and x.worker then offer(x.coordinator_row and 'o shell' or 'o evidence') end
    offer('v group'); offer('i details')
  elseif m.view=='local-changes' then
    if can_push(x) then offer('P push') end
    if x then offer('o shell') end
  elseif m.view=='housekeeping' then
    if can_shell(x) then offer('o shell') end
  elseif x and x.source then offer('Enter open'); offer('B folder')
  elseif x and x.groups and #workers(m,x)>0 then offer('w worker'); offer('J jump')
  elseif x and x.kind and not x.safe_actions then
    offer('r reply (Enter sends)')
    if m.view=='reports' then offer('v view') end
    offer('f files')
  elseif m.view=='reports' then offer('v view'); offer('f files')
  elseif m.view=='decisions' and x then offer('f files') end
  if m.view=='reports' or m.view=='decisions' then offer('M project'); offer('c closed') end
  offer('/ filter')
  offer('g refresh')
  return row..string.rep(' ',math.max(0,width-#row-#tail))..tail,'footer'
end
local function viewport(top,pos,total,page)
  local context = math.min(2,math.floor((page-1)/2))
  return math.max(0,math.min(total-page,math.max(pos-page+context,math.min(top,pos-1-context))))
end
local function comparison(m,x)
  if m.view=='projects' then
    local need=(x.needs_you or 0)>0
    return need and 'NEEDS YOU' or 'UNREAD',need and 'hot' or 'footer',x.unread or 0
  elseif m.view=='local-changes' then
    if x.error~='' then return 'CHECK FAILED','hot' end
    return 'UNPUSHED','footer',x.ahead_count
  elseif m.view=='housekeeping' then
    local status=x.protected and 'PROTECTED' or words(x.status):upper()
    if m.stale then return status,'hot',nil,'STALE' end
    if eligible(m,x) then return status,'heading',nil,'x review' end
    return status,'attention',nil,'no safe action'
  end
  local w=x.worker
  local badge='Q'..x.priority..' '..words(x.attention):upper()
  local tone=(x.rank or 6)<=3 and 'hot' or 'footer'
  if m.stale then return badge,tone,nil,'STALE' end
  if not w then return badge,tone,nil,'no worker' end
  if w.live~='running' then return badge,tone,nil,w.live=='unknown' and 'UNKNOWN' or 'OFFLINE' end
  if not w.progress_age then return badge,tone,nil,x.coordinator_row and 'coordinator' or 'age unknown' end
  return badge,tone,math.floor(w.progress_age/60)
end

-- Work in display order, after filtering and scrolling. Only list rows spend
-- cells on comparison; details, prompts and the key sheet keep the full width.
local function compare_rows(m,result,count,width,measure)
  local metrics,peak={},0
  for n=1,count do
    local x=m.display[m.top+n].item
    local label,tone,value,note=comparison(m,x)
    metrics[n]={label=label,tone=tone,value=value,note=note}
    peak=math.max(peak,value or 0)
  end
  for n,v in ipairs(metrics) do
    local row=result[#result-count+n]
    local label,cells=clip(v.label,15,measure)
    row[#row+1]={text=' '..label..' ',style=v.tone}
    local tail=string.rep(' ',15-cells)
    if v.value then
      local size=peak>0 and math.floor(8*v.value/peak+0.5) or 0
      local number=tostring(v.value)..(m.view=='tasks' and 'm' or '')
      tail=tail..string.rep(' ',math.max(0,7-#number))..number..' '
      if #number<=7 then tail=tail..('█'):rep(size)..('·'):rep(8-size) end
    else tail=tail..v.note end
    row[#row+1]={text=clip(tail,width-cells-2,measure),style=m.top+n==m.pos and 'heading' or 'divider'}
  end
end
local function project_rows(m,width,measure,add)
  local counts='Needs You Unread Decisions'
  local col=math.max(1,math.floor((width-#counts-3)*0.45))
  local function row(label,stats,news,style)
    local name,n=clip(label,col,measure)
    local text,cells=clip(name..string.rep(' ',col-n+1)..stats..'  '..news,width,measure)
    add(text..string.rep(' ',width-cells),style)
  end
  row('  Project',counts,"What's new",'heading')
  m.page=math.max(1,m.page-1)
  m.top=viewport(m.top,m.pos,#m.list,m.page)
  for i=m.top+1,m.top+m.page do
    local p=m.list[i]
    if p then
      local stats=('%9d %6d %9d'):format(p.needs_you or 0,p.unread or 0,p.decisions or 0)
      row(gutter(m,p,i==m.pos)..title(m,p),stats,prose(p.news or ''),i==m.pos and (m.reader and 'heading' or 'selected') or 'text')
    else add('','text') end
  end
end
local function empty_label(m)
  -- A new home holds no project and no task. Say what fills the board.
  local fresh=not m.pending and not m.stale and not m.filters[#m.filters] and #(m.data[m.view] or {})==0
  return fresh and m.view=='projects' and 'No projects yet. Reports appear here when the manager starts work.' or
    fresh and m.view=='tasks' and m.group==1 and 'No tasks yet. File one with jeeves intake, or ask the manager.' or
    m.pending and 'Loading...' or m.stale and 'Data unavailable. Press R to retry.' or
    m.filters[#m.filters] and 'No rows match '..(m.filters[#m.filters].name or m.filters[#m.filters].query) or
    m.view=='local-changes' and 'No local-only commits' or m.view=='housekeeping' and 'No cleanup candidates' or
    m.view=='projects' and (m.show_all and 'No projects' or 'No unread projects. Press a for all.') or m.view=='tasks' and (m.group==1 and 'No work' or 'No work in this group. Press v to switch groups.') or
    m.view=='decisions' and (on_target(m) and m.only.entry and
      (m.only.replied and 'Reply saved and marked read. Press q to close this tab.' or
        'This entry is read or changed. Press q to close this tab.') or 'All caught up') or m.view=='research' and 'No files available' or
    m.section=='unread' and 'All caught up — press v for Read or f for Files' or
    m.section=='log' and 'No Read entries. Press v for all entries.' or 'No report entries'
end
function M.rows(m,width,height,compact)
  if width<1 or height<1 then return {} end
  local result,measure = {},m.opts.width or fallback_width
  local function add(s,style)
    if #result<height then result[#result+1]={{text=clip(s,width,measure),style=style}} end
  end
  m.page = math.max(1,height-2)
  if m.progress then add(m.progress,'notice') else add(header(m,width,measure),'heading') end
  if m.mode=='links' then
    add(('Link %d/%d  Up/Down choose  Enter open  Esc cancel'):format(m.choice,#m.links),'footer')
    for _,row in ipairs(lines(m.links[m.choice],width,measure,true)) do add(row[1].text,'link') end
    return result
  end
  if m.mode=='copy' then
    local items=m.copies
    add(('Copy %d/%d  Enter or 1-9 copy  C all details  Esc cancel'):format(m.choice,#items),'footer')
    local shown=math.max(1,height-2)
    m.page=shown
    local first=math.max(0,math.min(#items-shown,m.choice-shown))
    for n=first+1,math.min(#items,first+shown) do
      local c=items[n]
      local head,rest=c.text:match('^([^\n]*)(.*)$')
      local _,more=rest:gsub('\n','')
      add((n==m.choice and '> ' or '  ')..(n<10 and n or ' ')..' '..c.kind..': '..head..
        (more>0 and '  (+'..more..(more==1 and ' line)' or ' lines)') or ''),n==m.choice and 'selected' or 'text')
    end
    return result
  end
  if m.mode=='pick' then
    local p=m.picker
    add('Project: '..p.query..'_  ('..#p.items..(#p.items==1 and ' match)' or ' matches)'),'footer')
    local shown=math.max(1,height-3)
    local first=math.max(0,math.min(#p.items-shown,p.choice-shown))
    for n=first+1,math.min(#p.items,first+shown) do
      local c=p.items[n]
      add((n==p.choice and '> ' or '  ')..c.name..' ('..c.count..')',n==p.choice and 'selected' or 'text')
    end
    if #p.items==0 then add('  No project matches','text') end
    while #result<height-1 do add('','text') end
    add(footer(m,width))
    return result
  end
  if m.mode=='confirm' then
    if m.confirm.review then
      local rows=lines(clean(m.confirm.question)..' [y/N]',width,measure,true)
      for line in m.confirm.review:gmatch('[^\n]+') do
        for _,part in ipairs(lines(clean(line),width,measure,true)) do table.insert(rows,part) end
      end
      m.offset=math.min(m.offset,math.max(0,#rows-m.page))
      for i=m.offset+1,math.min(#rows,m.offset+m.page) do add(rows[i][1].text,'heading') end
      m.visible=width>=20 and height>=4 and m.offset+m.page>=#rows
      add((width<20 or height<4) and 'Enlarge to confirm' or m.visible and 'y confirm | n/Esc cancel' or 'Down to review | n/Esc cancel','notice')
      return result
    end
    if m.confirm.external then
      local prompt=lines(m.confirm.question,width,measure,true)
      m.visible=width>=20 and #prompt+2<=height
      if m.visible then
        for _,part in ipairs(prompt) do add(part[1].text,'heading') end
        add('y confirm | any other key cancels','notice')
      else add('Enlarge to confirm','notice') end
      return result
    end
    return result
  end
  if height>=7 and m.view=='tasks' and m.counts and m.data.health and m.mode~='help' then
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
  local display = m.display or {}
  local split = browsing and #m.list>0 and m.page>=3
  local projects = m.view=='projects' and #m.list>0
  local list = browsing and not m.reader and m.page or 0
  local details = m.page-list
  if split then
    local available=m.page-1
    list=math.min(#display+(projects and 1 or 0),math.max(1,math.floor(available*0.4+0.5)))
    details=available-list
  end
  local compare=not compact and split and scopes[m.view] and width>=101 and height>=17
  local column=33
  local left=compare and width-column or width
  if projects and list>=2 then
    m.page=list
    project_rows(m,left,measure,add)
    list=m.page
  elseif list>0 then
    m.top=viewport(m.top or 0,(m.positions or {})[m.pos] or 1,#display,list)
    for n=1,list do
      local x = display[m.top+n]
      local label,style = '','text'
      if x and x.item then
        local selected = x.index==m.pos
        label = gutter(m,x.item,selected)..title(m,x.item)
        if selected then style=m.reader and 'heading' or 'selected' end
      elseif x then label,style=x.label,x.style end
      if #m.list==0 and n==1 then
        style='heading'
        label = empty_label(m)
      end
      local text,cells = clip(label,left,measure)
      if left>3 and measure(clean(label))>left then
        text,cells=clip(label,left-3,measure)
        text,cells=text..'...',cells+3
      end
      add(text..string.rep(' ',left-cells),style)
    end
  end
  if split then
    local focus=m.reader and ' Details ' or ' List '
    local legend=''
    if compare then
      compare_rows(m,result,list,column,measure)
      legend=({projects=' Unread reports',tasks=' Queue rank / min since progress',
        ['local-changes']=' Unpushed commits',housekeeping=' Status / cleanup review'})[m.view]..' '
      legend=legend..string.rep('─',column-#legend)
    end
    add(focus..string.rep('─',math.max(0,left-#focus))..legend,'divider')
  end
  m.page=(m.reader or not browsing) and details or list
  local body_rows = details>0 and lines(screen(m),width,measure) or {}
  m.has_links=false
  for _,row in ipairs(body_rows) do
    for _,span in ipairs(row) do if span.style=='link' then m.has_links=true; break end end
    if m.has_links then break end
  end
  m.scroll=math.min(m.scroll,math.max(0,#body_rows-details))
  for n=1,details do
    local part=body_rows[n+m.scroll]
    if #result<height-1 then result[#result+1]=part and #part>0 and part or {{text='',style='text'}} end
  end
  local progress
  if (not browsing or m.reader) and #body_rows>m.page then
    progress=(m.scroll+m.page)..'/'..#body_rows
  end
  add(footer(m,width,progress))
  return result
end
-- Read-only hooks for cockpit_ux.lua. The presentation layer draws from
-- these and replays keys through reduce. It never builds an effect itself.
M.ui={projects=projects,picker=function(m) return m.picker end,filter_label=filter_label,title=title,detail=function(m,width) return lines(screen(m),width,m.opts.width or fallback_width) end,
  screen=screen,lines=lines,
  measure=function(m) return m.opts.width or fallback_width end,clip=clip,viewport=viewport,footer=footer,
  scope=scope_text,empty=empty_label,view_name=view_name,workers=workers,marked=marked,scopes=scopes,
  markable=markable,can_push=can_push,can_shell=can_shell,cleanup=cleanup,label=item_label,basename=basename,
  words=words,prose=prose,comparison=comparison,is_marked=function(m,x) return m.marks[mark_key(m,x)] end}
function M.select(m,n)
  if m.mode~='list' or m.pending or m.progress or m.saved or #m.list==0 then return end
  m.notice,m.reader='',false
  select_row(m,math.max(1,n))
  return preview(m)
end
return M
