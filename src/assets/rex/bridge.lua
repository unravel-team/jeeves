-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2026 Unravel.tech, Vedang Manerikar
-- Shared by the config actions and the optional block. Never eval CLI output.
return function(rex,home,exe,tool_dirs)
  local api = {}
  function api.call(method,args)
    local result,why = rex.call(method,args)
    if not result then error(why or method..' failed') end
    return result
  end
  function api.session(ctx)
    assert(not ctx.server and ctx.session_id and ctx.session_id~='', 'Select a local manager session')
    local host = api.call('server.status',{}).host_id
    assert(type(host)=='string' and host~='' and (not ctx.host_id or ctx.host_id==host),'Wrong manager host')
    local args = {session_id=ctx.session_id}
    -- Action streams are already attached. A plugin stream is not.
    local view
    if ctx.block_id then view = api.call('session.attach',args).view
    else view = api.call('session.view',args) end
    assert(view.session_id==ctx.session_id,'Session changed')
    return host,view
  end
  function api.blocks(view,host,creator,flavor)
    local matches = {}
    for _,win in ipairs(view.windows or {}) do
      for _,layer in ipairs(win.layers or {}) do
        for _,b in ipairs(layer.blocks or {}) do
          if b.creator_name==creator and b.flavor==flavor and b.host_id==host and
             (not b.host or b.host=='') and not b.availability and b.block_id and b.block_id~='' then
            matches[b.block_id] = win.window_id
          end
        end
      end
    end
    return matches
  end
  -- In preview.2 session.focus_block activates the enclosing window, but
  -- switching the visible session is a separate action on the user's app.
  function api.attach_view(sid)
    local attached=rex.call('session.attach',{session_id=sid})
    return attached and attached.view
  end
  local function select_session(ctx,target)
    local args={session_id=target.session_id,window_id=target.window_id}
    -- Return the selection with client.action instead of waiting for the
    -- invoking app to answer a second request while it handles the key.
    if ctx.origin=='key' or ctx.origin=='palette' then
      rex.client.queue('session.select',args)
      return true
    end
    local apps
    if ctx.client_id and ctx.client_id~='' then
      -- A disconnected caller must never redirect a jump to another app.
      apps={{client_id=ctx.client_id}}
    else
      -- Neither the block owner nor the first connected app identifies
      -- the display where an anonymous key event originated.
      local list=rex.call('client.list',{session_id=ctx.session_id,kinds={'app'}})
      if not list then return false,'Cannot list Rex apps. Reconnect and press g.' end
      apps=list.clients or {}
    end
    local switched,failure=false,nil
    for _,app in ipairs(apps) do
      local info=rex.call('client.inspect',{client_id=app.client_id})
      local supported=false
      for _,action in ipairs(info and info.actions or {}) do
        if action.name=='session.select' then
          supported=true
          local done,why=rex.call('client.perform',{client_id=app.client_id,action='session.select',
            args=args})
          if done and done.performed_by==app.client_id then
            switched=true
          elseif tostring(why):find('refused',1,true) or tostring(why):find('Remote Control',1,true) then
            failure='Remote Control disabled or refused. Allow it in Rex.'
          else
            failure=failure or 'Rex could not switch sessions. Check Remote Control and retry.'
          end
          break
        end
      end
      if not supported then failure=failure or 'Rex app unavailable or missing session selection.' end
    end
    if not switched then return false,failure or 'No available Rex app. Connect an app to this session.' end
    return true,failure and 'Some apps did not switch. '..failure
  end
  function api.focus_tab(ctx,window,id)
    local focused,why=rex.call('session.focus_block',{session_id=ctx.session_id,block_id=id})
    if not focused then return nil,why end
    local _,notice=select_session(ctx,{session_id=ctx.session_id,window_id=window})
    return focused,notice
  end
  function api.focus(ctx,target,creator,flavor)
    local sid=target.session_id
    local view=api.attach_view(sid)
    assert(view and view.session_id==sid,'Rex session unavailable. Press g to refresh.')
    assert(target.window_id and target.block_id and
      api.blocks(view,target.host_id,creator,flavor)[target.block_id]==target.window_id,
      'Rex window or block moved or closed. Press g to refresh.')
    if sid==ctx.session_id then
      local focused,notice=api.focus_tab(ctx,target.window_id,target.block_id)
      assert(focused,'Rex could not focus the pane. Press g to refresh.')
      return focused,notice
    end
    local ok,notice=select_session(ctx,target)
    if not ok then error(notice,0) end
    local focused=rex.call('session.focus_block',{session_id=sid,block_id=target.block_id})
    assert(focused,'Rex could not focus the pane. Press g to refresh.')
    return focused,notice
  end
  function api.run(argv,stdin)
    for _,key in ipairs({'JEEVES_HOST','JEEVES_FORWARDED','JEEVES_DEPUTY','JEEVES_WORKER_NAME',
        'JEEVES_WORKER_SESSION_ID','JEEVES_WORKER_PID'}) do
      assert((os.getenv(key) or '')=='','Rex inherited '..key..'; use a clean operator environment')
    end
    local cmd = {exe}
    for _,a in ipairs(argv) do cmd[#cmd+1]=a end
    cmd[#cmd+1]='--home'
    cmd[#cmd+1]=home
    -- worker stop waits for the agent to exit, up to the restart timeout.
    local timeout = (argv[1]=='tasks' or argv[1]=='local-changes' or argv[1]=='housekeeping' or argv[1]=='overview' or
      argv[1]=='read' or argv[1]=='worker') and 60 or 5
    local env
    if tool_dirs and tool_dirs~='' then
      env={PATH=tool_dirs..':'..(os.getenv('PATH') or '/usr/bin:/bin')}
    end
    local result = rex.exec(cmd,{timeout=timeout,stdin=stdin,env=env})
    local command = 'Jeeves '..argv[1]
    if result and result.timed_out then error(command..' timed out after '..timeout..'s',0) end
    if result and result.code==1 and ((argv[1]=='housekeeping' and argv[2]=='act') or
       (argv[1]=='tasks' and argv[2]=='close') or (argv[1]=='worker' and argv[2]=='stop')) then
      local ok,failure=pcall(rex.json.decode,result.stdout)
      if ok and failure and failure.status=='runtime_error' and type(failure.message)=='string' then
        error(failure.message,0)
      end
    end
    if result and result.code==1 and (argv[1]=='report' or argv[1]=='tasks') then
      local ok,failure = pcall(rex.json.decode,result.stdout)
      if ok and failure and failure.status=='runtime_error' and failure.message:match('^stale:') then error('stale',0) end
    end
    if not result or not result.ok or result.code~=0 then
      error(command..' failed'..(result and result.code and ' (exit '..result.code..')' or ''),0)
    end
    local obj = rex.json.decode((result.stdout:gsub('[\r\n]+$','')))
    assert(type(obj)=='table' and obj.status=='ok' and obj.schema==1,'Invalid Jeeves response')
    return obj
  end
  function api.export(x)
    local obj = api.run({'artifact',x.project,x.id,'--if-revision',x.revision,'--json'})
    local name = x.path:match('[^/]+$')
    assert(name and name~='.' and name~='..' and not name:find('%c'),'Unsafe evidence name')
    local suffix = '/evidence/'..x.revision..'/'..name
    assert(obj.item.id==x.id and obj.item.revision==x.revision and obj.viewer_path and
      obj.viewer_path:sub(1,1)=='/' and obj.viewer_path:sub(-#suffix)==suffix,'Export unavailable')
    return obj.viewer_path
  end
  function api.label(text)
    local n=0
    for start in text:gmatch('()[^\128-\191]') do
      n=n+1
      if n>128 then return text:sub(1,start-1) end
    end
    return text
  end
  function api.title(view,project)
    local names={projects='Projects',unread='Unread',decisions='Unread',tasks='Tasks',
      ['local-changes']='Local Changes',housekeeping='Housekeeping'}
    return api.label('Jeeves: '..(names[view] or project)..(view=='research' and ' / Files' or ''))
  end
  function api.window(session,label,layout)
    return api.call('session.new_window',{session_id=session,window_label=label,focus=true,layout=layout})
  end
  local browser = 'com.superlogical.fs.browser'
  local function folder(path,label)
    return {block={flavor=browser,label=label,options={working_dir=path}}}
  end

  -- Inspect every layer. A renamed terminal window is not a reader, and a
  -- cockpit that moved next to a managed shell must not acquire new panes.
  local function destination(win,host,board,folder_label)
    local anchor,pane,packet
    for _,layer in ipairs(win.layers) do
      for _,b in ipairs(layer.blocks) do
        if b.host_id~=host or (b.host and b.host~='') or b.availability then return end
        if board and b.block_id==board then anchor=board
        elseif b.flavor==browser then
          if not board then anchor=anchor or b.block_id end
          if b.label==folder_label then pane=b.block_id
          elseif (b.label or ''):find('^Jeeves evidence/') then packet=b.block_id end
        else return end
      end
    end
    return anchor,pane,packet
  end
  local function installed(tool)
    -- Only constant tool names enter the probe. Paths always travel as argv.
    local result=rex.exec({'/bin/sh','-c','command -v '..tool},{timeout=3})
    assert(result and not result.timed_out,'Cannot check for '..tool)
    return result.ok and result.code==0
  end
  function api.external(path)
    local done=false
    if installed('rex') then
      local r=rex.exec({'rex','open','--autostart=false',path},{timeout=30})
      assert(r and not r.timed_out,'rex open timed out')
      done=r.ok and r.code==0
      if not done then
        -- Match the diagnostic, not a filename or a second line of usage text.
        local message=(r.stderr or ''):match('^%s*([^\r\n]+)') or ''
        local reason=message:lower():match('^[^/]*'):gsub('_',' '):gsub('no connected ','no ')
        if not (reason:find('%f[%a]no clients?%f[%A]') or reason:find('%f[%a]no apps?%f[%A]')
            or reason:find('%f[%a]not connected%f[%A]')) then
          error('rex open failed'..(message~='' and ': '..message or ''),0)
        end
      end
    end
    if not done then
      local system=rex.exec({'uname','-s'},{timeout=3})
      local tool=system and system.stdout:match('^Darwin') and 'open' or 'xdg-open'
      local r=rex.exec({tool,path},{timeout=10})
      assert(r and r.ok and r.code==0,tool..' failed')
    end
    return 'Opened '..path:match('[^/]+$')..' with OS default app'
  end
  local function place(ctx,block,tab,direction,ratio)
    local layout={block=block}
    local made=tab and api.window(ctx.session_id,api.label(tab),layout) or
      api.call('session.new_split',{session_id=ctx.session_id,anchor_id=ctx.block_id,
        direction=direction,side='after',ratio=ratio,focus=true,layout=layout})
    local id=made.block_ids[1]
    assert(id and id~='','Missing viewer block')
    if tab then return api.focus_tab(ctx,made.window_id,id) end
    api.call('session.focus_block',{session_id=ctx.session_id,block_id=id})
  end
  local function shell(label,options)
    options.exit={on_completion=true,quick_exit_threshold_ms=0}
    return {flavor='com.superlogical.terminal.shell',label=api.label(label),options=options}
  end
  function api.view(ctx,path,kind,new_tab)
    local name=path:match('[^/]+$')
    local tab=new_tab and ((kind=='markdown' and 'Notes: ' or 'View: ')..name)
    local function viewer(block)
      -- Rex measures the top (before) pane, which holds the board.
      place(ctx,block,tab,'vertical',0.25)
    end
    if kind=='image' then
      viewer({flavor='com.superlogical.viewer.file',label=api.label('view: '..name),options={path=path}})
      return
    end
    assert(kind=='markdown' or kind=='text','Unsupported viewer')
    -- Leave Rex's login shell enabled. The plugin's PATH can be launchd's.
    local command={'/bin/sh','-c',[[
if [ "$2" = markdown ] && command -v glow >/dev/null; then exec glow -p "$1"; fi
if command -v bat >/dev/null; then exec bat --paging=always "$1"; fi
exec less -R "$1"
]],'viewer',path,kind}
    viewer(shell('view: '..name,{command=command}))
  end

  local function resolve(value,base)
    if not value or value=='' or #value>4096 then return end
    if value:find('^file:///') then
      if value:find('[?#%s]') or value:gsub('%%[%x][%x]',''):find('%%') then return end
      value=value:sub(8):gsub('%%(%x%x)',function(hex) return string.char(tonumber(hex,16)) end)
      if value:find('%%[%x][%x]') then return end
    elseif value:find('^[%a][%w+.-]*:') then return end
    if value:find('[%c\\]') or value:find('\194[\128-\159]') or value:find('//')
        or ('/'..value..'/'):find('/%.%./') then return end
    if value:sub(1,1)~='/' then
      if not base then return end
      value=base:gsub('/$','')..'/'..value:gsub('^%./','')
    end
    return value
  end
  local function probe(argv)
    local r=rex.exec(argv,{timeout=3})
    if r and r.ok and r.code==0 and not r.timed_out then return r.stdout or '' end
  end
  local function regular(path)
    if not path or not probe({'/bin/test','-f',path}) then return end
    local real=probe({'/bin/realpath',path})
    if real==path..'\n' then return path end
    -- macOS aliases its temporary directory to /private/tmp.
    if path:find('^/tmp/') and real=='/private'..path..'\n' then return '/private'..path end
  end
  function api.inspect(value,core)
    local path=assert(regular(resolve(value)),'Select a regular server file without symlinks or traversal')
    local mime=assert(probe({'/usr/bin/file','-b','--mime-type',path}),'Cannot check file type')
    local text=mime:find('^text/') or mime:find('^application/json') or mime:find('^application/xml')
      or mime:find('^application/javascript') or mime:find('empty')
    return path,core.viewer(path,text and 'text/plain' or 'binary')
  end
  local function prompt(value,why)
    if not value and why and why~='cancelled' then
      error(why=='no_client' and 'Connect a Rex client to choose a file.' or 'File prompt failed: '..why,0)
    end
    return value
  end
  local function source(ctx)
    local host,view=api.session(ctx)
    local window=api.blocks(view,host,'com.superlogical.terminal','com.superlogical.terminal.shell')[ctx.block_id]
    for _,win in ipairs(view.windows) do
      if window and window==view.active_window_id and win.window_id==window and win.focused_block_id==ctx.block_id then
        return host
      end
    end
    error('Select a focused local terminal pane',0)
  end
  local function candidates(content,base)
    -- Discard OSC payloads, including hidden targets. Never replay captured VT.
    local visible=content:gsub('\27%]([^\7\27]*)\7',' '):gsub('\27%][^\27]*\27\\',' ')
      :gsub('\27%[[0-?]*[ -/]*[@-~]','')
    local tokens,items,seen={},{},{}
    for token in visible:gmatch("[^%s<>\"'()]+") do
      local value=token:gsub('^%[',''):gsub('[,.;%]%}]+$','')
      if value:find('/') or value:find('^[%w_.-]+%.[%w]+$') then
        local path=resolve(value,base)
        if path then tokens[#tokens+1]=path end
      end
    end
    local checked=0
    for i=#tokens,1,-1 do
      local path=tokens[i]
      if not seen[path] then
        checked=checked+1
        local file=regular(path)
        if file and not seen[file] then
          items[#items+1]={id=tostring(#items+1),title=file}
          seen[file]=true
        end
        seen[path]=true
        if checked==64 then break end
      end
    end
    return items
  end
  function api.from_pane(ctx,core)
    local host=source(ctx)
    local pane={session_id=ctx.session_id,block_id=ctx.block_id}
    local capture=api.call('com.superlogical.terminal.format',{session_id=ctx.session_id,block_id=ctx.block_id,
      args={format='vt',area={from={tag='active',x=0,y=0}},unwrap=true,trim=true,max_bytes=65536}})
    assert(not capture.id and #capture.content<=65536,'Incomplete pane capture. Reduce the pane size.')
    local pwd=api.call('com.superlogical.terminal.pwd',pane)
    local base=resolve(pwd.pwd)
    local items=candidates(capture.content,base)
    local path
    if #items==0 then
      local value=prompt(rex.ui.input{title='Server file on '..host..(base and ' (relative to '..base..')' or ' (absolute path)')})
      if value then path=assert(resolve(value,base),'Invalid server path') end
    else
      local id=prompt(rex.ui.pick{title='View file on '..host,items=items})
      if id then path=assert(items[tonumber(id)],'Invalid choice').title end
    end
    if not path then return end
    local file,kind=api.inspect(path,core)
    if kind=='external' then
      local answer=prompt(rex.ui.input{title=core.question(file:match('[^/]+$'))})
      if answer~='y' then return end
    end
    assert(source(ctx)==host and regular(file)==file,'File or pane changed')
    if kind=='external' then api.external(file)
    else api.view(ctx,file,kind,true) end
  end
  function api.terminal(ctx,path,pushes,op)
    assert(path:sub(1,1)=='/' and not path:find('%c'),'Invalid terminal directory')
    local options={cwd=path}
    if pushes then
      -- Only positional arguments carry data. Never evaluate a repository name.
      -- Keep Rex's login shell enabled so /bin/sh inherits the user's PATH.
      -- The first three arguments name the board and the batch. The rest is the
      -- approved plan, eleven per repository: path, jj or git, remote, remote URL,
      -- bookmark, remote ref, commit to push, bookmark commit, remote ref commit,
      -- the revision that must still be the commit, and 1 to move the bookmark.
      -- The script checks the whole plan again before it changes anything.
      options.command={'/bin/sh','-c',[[
session=$1 board=$2 op=$3 pushed=0 current=0 moved=0
shift 3
report() {
  command -v rex >/dev/null 2>&1 && rex --autostart=false api call block.method \
    "{\"session_id\":\"$session\",\"block_id\":\"$board\",\"method\":\"pushed\",\"args\":{\"op\":$op,\"done\":$pushed,\"current\":$current,\"code\":$1,\"stage\":$2,\"moved\":$moved}}" >/dev/null 2>&1
}
run() { printf '$ %s\n' "$*"; "$@"; }
# stop STAGE CODE MESSAGE. Stages: 1 refused before any change, 2 failed before the
# push command ran. After the push command, the remote decides: 3 its ref did not
# change, 4 it holds the commit although the command failed, 5 it holds another
# commit, 6 it cannot be read. moved says what happened to the bookmark here:
# 1 the split moved it, 2 a fetch changed it, 3 both.
stop() {
  printf '%s\nStopping here. Opening a shell.\n' "$3" >&2
  report "$2" "$1"
  exec "${SHELL:-/bin/zsh}" -l
}
refuse() { stop 1 1 "Refused: $1 Nothing pushed here. Press g on the board to plan again."; }
# jj repositories use jj commands only. Git commands are for repositories with no .jj directory.
# jjid REVSET [OPERATION]. With an operation, jj reads that state of the repository and no later one.
jjid() {
  if [ -n "$2" ]; then jj --at-op="$2" log --no-graph -r "$1" -T 'commit_id ++ "\n"'
  else jj --ignore-working-copy log --no-graph -r "$1" -T 'commit_id ++ "\n"'; fi
}
jjurl() {
  jj --ignore-working-copy git remote list | while read -r known rest; do [ "$known" != "$remote" ] || printf '%s' "$rest"; done
}
# jj reads a remote ref only with a fetch, here of the one bookmark. A fetch can also
# change the local bookmark: forward to the remote's commit, or into a conflict.
jjfetch() {
  drift=
  was=$(jjid "bookmarks(exact:\"$name\")")
  run jj git fetch --remote "$remote" --branch "$name" || return 1
  there=$(jjid "remote_bookmarks(exact:\"$name\", exact:\"$remote\")")
  now=$(jjid "bookmarks(exact:\"$name\")")
  [ "$now" != "$was" ] || return 0
  moved=$((moved | 2))
  case "$now" in *[!0-9a-f]*|'') now='no single commit' ;; esac
  drift=" The fetch changed bookmark $name here: it was at ${was:-no commit} and is now at $now."
  printf 'Note:%s\n' "$drift"
}
# Git reads the ref from the approved URL itself, not from a remote name or a local copy.
gitread() {
  there=
  listed=$(git ls-remote -- "$url" "$ref") || return 1
  there=$(printf '%s\n' "$listed" | while read -r id known; do [ "$known" != "$ref" ] || printf '%s' "$id"; done)
  return 0
}
# Git rewrites a URL that starts with a url.*.insteadOf or pushInsteadOf value. The
# approved URL goes to Git as it is, so no rule may match it. A rule that another
# process adds after this read, and before git push, is not seen.
gitfinal() {
  git config --null --get-regexp '^url\..*\.(pushinsteadof|insteadof)$' | tr '\0' '\n' | {
    while IFS= read -r rule; do
      case "$url" in "$rule"*) exit 1 ;; esac
    done
    exit 0
  }
}
current() {
  [ "$there" = "$commit" ] || return 1
  printf 'Already current: %s on %s holds %s. Nothing to push.\n' "$ref" "$remote" "$commit"
  pushed=$((pushed+1)) current=$((current+1))
}
while [ "$#" -gt 0 ]; do
  path=$1 vcs=$2 remote=$3 url=$4 name=$5 ref=$6 commit=$7 mine=$8 theirs=$9
  shift 9
  head=$1 move=$2
  shift 2
  printf '\n=== %s ===\n' "$path"
  moved=0 drift= blind=
  cd "$path" || refuse "Cannot enter $path."
  if [ "$vcs" = jj ]; then
    [ "$(jjurl)" = "$url" ] || refuse "Remote $remote no longer points to $url."
    [ "$(jjid "bookmarks(exact:\"$name\")")" = "$mine" ] || refuse "Bookmark $name is no longer at $mine."
    [ -z "$head" ] || [ "$(jjid "$head")" = "$commit" ] || refuse "$head is no longer $commit."
    [ "$(jjid "remote_bookmarks(exact:\"$name\", exact:\"$remote\")")" = "$theirs" ] ||
      refuse "$name@$remote is no longer at $theirs."
    # The local state matches the review. Now read the remote. The fetch pushes nothing.
    jjfetch || stop 2 1 "Push failed: jj cannot fetch $name from $remote. No push command ran. Nothing pushed here."
    current && continue
    [ "$there" = "$theirs" ] ||
      refuse "$ref on $remote is at ${there:-no single commit}, not at $theirs as reviewed.$drift"
    if [ -n "$move" ]; then
      # No --allow-backwards: jj itself refuses to move the bookmark back or sideways.
      run jj bookmark set "$name" -r "$commit" ||
        stop 2 "$?" "Push failed: jj did not move bookmark $name. No push command ran. Nothing pushed here."
      moved=$((moved | 1))
    fi
    # Pin one jj operation. The last checks and the push read the bookmark and the
    # remote ref from that operation, so a later move of the bookmark cannot change the push.
    at=$(jj --ignore-working-copy op log --no-graph -n 1 -T 'id ++ "\n"')
    case "$at" in *[!0-9a-f]*|'') stop 2 1 "Push failed: jj did not name its current operation. No push command ran. Nothing pushed here." ;; esac
    [ "$(jjid "bookmarks(exact:\"$name\")" "$at")" = "$commit" ] &&
      [ "$(jjid "remote_bookmarks(exact:\"$name\", exact:\"$remote\")" "$at")" = "$theirs" ] ||
      stop 2 1 "Push failed: bookmark $name is not at $commit, or $name@$remote is not at $theirs. No push command ran. Nothing pushed here."
    # jj reads the URL of the remote at the push. No jj option fixes it, so read it before and after.
    # This finds a changed URL after the push. It does not prevent the push, and it does not
    # see a pushInsteadOf rule of Git, which jj does not list.
    [ "$(jjurl)" = "$url" ] ||
      stop 2 1 "Push failed: remote $remote no longer points to $url. No push command ran. Nothing pushed here."
    # jj pushes with a lease on the remote ref of the pinned operation, which is the reviewed one.
    run jj --at-op="$at" git push --remote "$remote" --bookmark "$name"
    code=$?
    [ "$(jjurl)" = "$url" ] || blind="remote $remote no longer points to $url, so the push can be in another repository"
  else
    [ ! -e .jj ] || refuse "This is a jj repository. Git commands do not run here."
    [ "$(git remote get-url --push --all "$remote" 2>/dev/null)" = "$url" ] ||
      refuse "Remote $remote no longer pushes to $url."
    gitfinal || refuse "A url.*.insteadOf or pushInsteadOf rule of Git rewrites $url."
    gitread || refuse "Cannot read $ref from $url."
    current && continue
    [ "$there" = "$theirs" ] || refuse "$ref on $remote is at ${there:-no commit}, not at $theirs as reviewed."
    [ "$(git symbolic-ref -q HEAD)" = "refs/heads/$name" ] || refuse "HEAD is no longer on branch $name."
    [ "$(git rev-parse -q --verify 'HEAD^{commit}')" = "$commit" ] || refuse "HEAD is no longer $commit."
    [ "$(git for-each-ref --format='%(upstream:remotename) %(upstream:remoteref)' "refs/heads/$name")" = "$remote $ref" ] ||
      refuse "The upstream of $name is no longer $ref on $remote."
    tracking=$(git for-each-ref --format='%(upstream)' "refs/heads/$name")
    [ -n "$tracking" ] && [ "$(git rev-parse -q --verify "$tracking^{commit}")" = "$theirs" ] ||
      refuse "The local copy of $ref on $remote is no longer at $theirs."
    git merge-base --is-ancestor "$theirs" "$commit" || refuse "$commit does not contain $theirs."
    # One commit to one ref at the approved URL, not at a remote name that can change.
    # The lease holds the remote ref at the reviewed commit, which the pushed commit
    # contains, so this can only be a fast-forward.
    run git push --no-follow-tags --recurse-submodules=no "--force-with-lease=$ref:$theirs" -- "$url" "$commit:$ref"
    code=$?
  fi
  # The exit status of a push is not its outcome: a remote can take a push and the
  # answer can get lost. Read the ref from the remote again, after every push command.
  # Only the remote can say what it holds. Do not push again and do not undo here.
  if [ -n "$blind" ]; then
    stop 6 "$code" "Push outcome unknown (exit $code): $blind. Inspect the remote before you retry."
  elif [ "$vcs" = jj ]; then jjfetch; else gitread; fi ||
    stop 6 "$code" "Push outcome unknown (exit $code): cannot read $ref from $remote. Inspect the remote before you retry."
  if [ "$there" = "$commit" ]; then
    [ "$code" -eq 0 ] ||
      stop 4 "$code" "Push landed: the push command failed (exit $code), but $ref on $remote holds $commit."
    printf 'Verified: %s on %s holds %s.\n' "$ref" "$remote" "$commit"
    pushed=$((pushed+1))
    continue
  fi
  [ $((moved & 1)) -eq 0 ] || drift=" Bookmark $name moved to $commit here and stays there.$drift"
  [ "$there" != "$theirs" ] ||
    stop 3 "$code" "Not pushed (exit $code): $ref on $remote is still at $theirs. The remote did not change.$drift"
  stop 5 "$code" "Push not verified (exit $code): $ref on $remote is at ${there:-no single commit}, not at $commit and not at $theirs as reviewed.$drift"
done
moved=0
# A missing rex command must not turn a finished push into a failure.
report 0 0 || true
]],'jeeves-push',ctx.session_id,ctx.block_id,string.format('%d',op)}
      local function word(value) return type(value)=='string' and value~='' and not value:find('%c') end
      local function id(value) return type(value)=='string' and #value>=40 and not value:find('%X') end
      local function plain(value) return word(value) and not value:find('[^%w._/+-]') and value:sub(1,1)~='-' end
      assert(ctx.session_id:match('^[%w:_.-]+$') and ctx.block_id:match('^[%w:_.-]+$'),'Invalid board')
      assert(type(op)=='number' and op%1==0 and op>=0,'Invalid push operation')
      for _,job in ipairs(pushes) do
        local jj=job.action=='jj'
        assert(job.target:sub(1,1)=='/' and word(job.target) and (jj or job.action=='git') and
          plain(job.remote) and word(job.url) and word(job.bookmark) and (plain(job.bookmark) or not jj) and
          word(job.ref) and job.ref:find('^refs/heads/.') and
          id(job.commit) and id(job.local_commit) and id(job.remote_commit) and job.commit~=job.remote_commit and
          (job.head==(jj and '@-' or 'HEAD') or (jj and job.head=='')) and type(job.move)=='boolean' and
          (job.move and jj or job.local_commit==job.commit),'Invalid push')
        for _,value in ipairs({job.target,job.action,job.remote,job.url,job.bookmark,job.ref,job.commit,
            job.local_commit,job.remote_commit,job.head,job.move and '1' or ''}) do
          table.insert(options.command,value)
        end
      end
    end
    local label=(pushes and 'push: ' or 'shell: ')..(path:match('[^/]+$') or '/')
    place(ctx,shell(label,options),nil,'horizontal')
  end
  function api.browse(ctx,host,view,path)
    local function focus(id)
      assert(id and id~='','Missing browser block')
      api.call('session.focus_block',{session_id=ctx.session_id,block_id=id})
    end
    local label = 'Jeeves evidence'
    local directory = path:match('^(.+)/[^/]+$')
    local parent,leaf = directory:match('([^/]+)/([^/]+)$')
    -- Twelve characters of the 64-character revision identify a packet in a pane title.
    if parent=='evidence' then leaf=leaf:sub(1,12) end
    local folder_label = 'Jeeves '..parent..'/'..leaf
    local anchor,pane,packet
    for _,win in ipairs(view.windows) do
      local board,existing,old=destination(win,host,ctx.block_id,folder_label)
      if board then anchor,pane,packet=board,existing,old; break end
      if win.label==label then
        local target,folder_id,previous=destination(win,host,nil,folder_label)
        if target then anchor,pane,packet=target,folder_id,previous end
      end
    end
    if pane then focus(pane); return end
    local layout=folder(directory,folder_label)
    if anchor then
      local made = api.call('session.new_split',{session_id=ctx.session_id,anchor_id=anchor,
        direction='horizontal',side='after',focus=true,layout=layout})
      -- One packet browser serves a window. Close the earlier one last: it can be the anchor.
      if packet then api.call('block.close',{session_id=ctx.session_id,block_id=packet}) end
      focus(made.block_ids[1])
      return
    end
    local made=api.window(ctx.session_id,label,layout)
    api.focus_tab(ctx,made.window_id,made.block_ids[1])
  end
  return api
end
