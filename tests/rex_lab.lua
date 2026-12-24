-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2026 Unravel.tech, Vedang Manerikar
-- Exercise the registered block, without providing Rex I/O or command APIs.
local block,timer
local function width(s)
  local _,n=s:gsub('[^\128-\191]','')
  return n
end
local rex={text={width=width},tui={style=function() return tostring end},block_type=function(t) block=t end}
dofile('scripts/rex-lab/block.lua')(rex,dofile('src/assets/rex/cockpit_core.lua'))
local self={cache={},redraw=function() end,after=function(_,delay,fn)
  assert(not timer and delay>0,'duplicate timer or unbounded refresh')
  timer=fn
end}
local function fire()
  local fn=timer
  timer=nil
  fn(self)
end
local function key(k) block.key(self,{key=k}) end
local function screen(w,h)
  local lines,ends={},{}
  local function paint(_,x,y,s)
    assert(y>=1 and y<=h and x>=(ends[y] or 1) and x+width(s)<=w+1,s)
    lines[y]=(lines[y] or '')..s
    ends[y]=x+width(s)
    return ends[y]
  end
  block.draw(self,{width=w,height=h,print=paint})
  for i=1,h do lines[i]=lines[i] or '' end
  return table.concat(lines,'\n')
end
block.create(self)
for i,metric in ipairs({'Unread reports','Queue rank','Min since progress','Local commits','Safe actions'}) do
  key(tostring(i))
  assert(screen(100,17):find(metric))
  assert(not screen(99,24):find(metric))
  for _,size in ipairs({{0,0},{6,1},{48,12},{72,15},{112,24}}) do screen(size[1],size[2]) end
  key('down')
  assert(screen(112,24):find('2 / 6'))
  key('tab')
  assert(screen(112,24):find('2 / 6   ·   Details'))
  key('?'); assert(screen(48,12):find('Freeze'))
  key('?')
  local before=screen(112,24)
  for _,k in ipairs({'x','P','y','Enter','r','J'}) do key(k) end
  assert(screen(112,24)==before)
end
key('5'); key('j'); key('j'); key('j')
assert(screen(112,24):find('DIRTY'))
key('space'); key('space'); fire()
key('space')
local frozen=screen(112,24)
fire()
assert(not timer and screen(112,24)==frozen)
key('space')
local running=screen(112,24)
fire()
assert(screen(112,24)~=running and screen(112,24):find('DIRTY'))
