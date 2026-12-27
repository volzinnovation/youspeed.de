'use strict'
// Independent strict reference. Never use on large networks. No graph adapter,
// shortest-path labels, event traversal or rule parser from the atlas.
function rule(raw) {
  if (raw === undefined) return () => null
  const [cap,when,...rest] = raw.split(' @ ')
  if (rest.length || !/^[1-9]\d*$/.test(cap) || !when) return null
  if (when === 'wet') return ({rain}) => rain ? Number(cap) : null
  if (!(when.startsWith('(') && when.endsWith(')'))) return null
  const body = when.slice(1,-1)
  const weekdays = body.startsWith('Mo-Fr ')
  const interval = weekdays ? body.slice(6) : body
  const limits = interval.split('-')
  if (limits.length !== 2 || !limits.every(s => /^([01]\d|2[0-3]):[0-5]\d$/.test(s))) return null
  const [open,close] = limits.map(s => Number(s.slice(0,2))*60 + Number(s.slice(3)))
  if (open === close || (weekdays && close < open)) return null
  return ({minute,weekday}) => {
    if (weekdays && weekday >= 5) return null
    const elapsed = (minute-open+1440)%1440
    return elapsed < (close-open+1440)%1440 ? Number(cap) : null
  }
}

// All supported events are at integral seconds. Advance to each next
// whole second, allowing a fractional first and last second on every arc.
function finish(edge,forward,entry,clock) {
  const base = edge[forward ? 5 : 6]
  if (!(base > 0) || clock.closedWays.has(edge[2])) return null
  const tags = edge[7]
  const apply = rule(tags[forward ? 'maxspeed:forward:conditional' : 'maxspeed:backward:conditional']
    ?? tags['maxspeed:conditional'])
  if (!apply) return null
  let t = entry, remaining = edge[8]
  while (remaining > 0) {
    const second = Math.floor(t)
    const stamp = clock.start + second
    const limit = apply({minute:Math.floor(stamp/60)%1440,
      weekday:(clock.day+Math.floor(stamp/86400))%7,
      rain:clock.flip !== null && second >= clock.flip ? !clock.wet : clock.wet})
    const rate = (limit ?? base)/3.6
    const available = (second+1-t)*rate
    if (remaining <= available) return t+remaining/rate
    remaining -= available
    t = second+1
  }
  return t
}

function enumerate(data,from,to,clock,offset=0) {
  if (data.nodes.length > 9 || data.edges.length > 24) throw RangeError('Reference size limit')
  if (!data.nodes[from] || !data.nodes[to] ||
      !Number.isInteger(clock.start) || clock.start<0 || clock.start>=86400 ||
      !Number.isInteger(clock.day) || clock.day<0 || clock.day>=7 ||
      !(clock.closedWays instanceof Set) || !Number.isFinite(offset) || offset<0 ||
      typeof clock.wet !== 'boolean' ||
      (clock.flip !== null && (!Number.isInteger(clock.flip) || clock.flip<=0)))
    throw RangeError('Clock or endpoint unavailable')
  const complete = []
  function visit(u,time,meters,seen,sections) {
    if (u === to) {
      complete.push({sections,meters,seconds:time-offset})
      return
    }
    for (const [i,row] of data.edges.entries()) {
      if (row[0] !== u && row[1] !== u) continue
      const forward = row[0] === u
      const v = row[forward ? 1 : 0]
      if (seen.includes(v)) continue
      const exit = finish(row,forward,time,clock)
      if (exit !== null) visit(v,exit,meters+row[8],seen.concat(v),sections.concat(i))
    }
  }
  visit(from,offset,0,[from],[])
  return complete.sort((a,b) => a.seconds-b.seconds)
}

module.exports={enumerate}
