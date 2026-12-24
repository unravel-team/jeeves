-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2026 Unravel.tech, Vedang Manerikar
-- Offline host for the lab's single-cell fixture alphabet.
local block,timer
local function width(s)
  local _,n=s:gsub('[^\128-\191]','')
  return n
end
local function style(spec)
  local codes=spec.bold and '1' or '0'
  for _,key in ipairs({'fg','bg'}) do
    if spec[key] then
      codes=codes..(key=='fg' and ';38;2' or ';48;2')
      for hex in spec[key]:gmatch('%x%x') do codes=codes..';'..tonumber(hex,16) end
    end
  end
  return function(s) return {text=s,codes=codes} end
end
local rex={block_type=function(t) block=t end,tui={style=style},text={width=width}}
dofile('scripts/rex-lab/block.lua')(rex,dofile('src/assets/rex/cockpit_core.lua'))
local self={cache={},redraw=function() end,after=function(_,_,callback) timer=callback end}
block.create(self)
local function render(w,h,ansi)
  local rows,ends={},{}
  for i=1,h do rows[i],ends[i]='',1 end
  local function print_at(_,x,y,span)
    local s=type(span)=='string' and span or span.text
    local next_x=x+width(s)
    if ansi and type(span)=='table' then s='\27['..span.codes..'m'..s..'\27[0m' end
    rows[y]=rows[y]..(' '):rep(x-ends[y])..s
    ends[y]=next_x
    return next_x
  end
  block.draw(self,{width=w,height=h,print=print_at})
  if ansi and w>=48 and h>=12 then rows[h]=rows[h]..' q quit' end
  if ansi then io.write('\27[H',table.concat(rows,'\27[K\r\n'),'\27[K'); io.flush()
  else print(table.concat(rows,'\n')) end
end
if arg[1]~='--stream' then
  block.key(self,{key=arg[1] or '3'})
  render(112,24,false)
  return
end
for line in io.lines() do
  local h,w,key=line:match('^(%d+) (%d+) (.*)$')
  if key=='' then
    if timer then local fire=timer; timer=nil; fire(self) end
  else block.key(self,{key=key=='\t' and 'tab' or key}) end
  render(tonumber(w),tonumber(h),true)
end
