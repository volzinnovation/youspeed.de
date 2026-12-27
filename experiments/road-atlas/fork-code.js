'use strict'
// Synthetic Ost exercise. Only the reader sees the two timer settings.
// It sends one letter before either side learns the reply time.
function encode(periodUs,phaseUs,goal='stop') {
  if (!Number.isInteger(periodUs) || periodUs<31 || periodUs>58 ||
      !Number.isInteger(phaseUs) || phaseUs<0 || phaseUs>=periodUs ||
      !['stop','earliest'].includes(goal)) throw RangeError('Check timer settings')
  const first = periodUs+phaseUs // nominal time of index 1
  if (first>=62) return 'A'
  if (first===61) {
    if (periodUs===58) return 'C' // index 2 would fall at 119
    if (goal==='earliest') return 'D'
  }
  return 'B'
}

// The receiver can use only the letter and the actual time of its arrival.
// A valid refusal has a separate representation from a malformed message.
function decode(code,readyUs) {
  if (readyUs!==51 && readyUs!==52) throw RangeError('Check reply time')
  switch (code) {
    case 'A': return 1
    case 'B': return 2
    case 'C': return readyUs===51 ? 1 : null
    case 'D': return readyUs===51 ? 1 : 2
    default: throw RangeError('Check letter')
  }
}

// Compare independent labels. Each observer sends the band containing its
// value. Every reachable cell must have one fixed response for both times.
function splitTable(rows,periodStartsUs,phaseStartsUs,phaseWitnessesUs) {
  const table=periodStartsUs.map(()=>phaseStartsUs.map(()=>[]))
  for (const row of rows) {
    const i=periodStartsUs.findLastIndex(x=>x<=row.p)
    const j=phaseStartsUs.findLastIndex(x=>x<=row.f)
    table[i][j].push(row)
  }
  // Two compatible inputs can use different letters in the joint design.
  // Intersect all their admissible replies, preferring earlier pulses.
  let delayed=0
  const codeByBand=table.map(band=>band.map(cell=>{
    const code=['A','D','B','C'].find(c=>cell.every(row=>row.allowed.includes(c)))
    if (!cell.length || !code) throw Error('Check separate labels')
    for (const row of cell) {
      for (const r of [51,52]) if (decode(code,r)!==decode(row.firstCode,r)) delayed++
    }
    return code
  }).join(''))
  return {periodStartsUs,phaseStartsUs,codeByBand,delayed,
    incompatiblePeriodsUs:periodStartsUs,incompatiblePhasesUs:phaseWitnessesUs}
}

function comparison(inspect,goal,maxPeriodUs) {
  const rows=[]
  const refused=[]
  let delayed=0, maxExtraUs=0, missedByEarlyRule=0
  for (let p=31;p<=maxPeriodUs;p++) {
    const plans=[51,52].map(readyUs=>inspect({
      synthetic:true,lowUs:p,highUs:p,widthUs:1,readyUs}))
    for (let f=0;f<p;f++) {
      const code=encode(p,f,goal)
      let allowed=goal==='earliest' ? [code] : ['A','B','C','D']
      for (const plan of plans) {
        const r=plan.readyUs
        const tick=decode(code,r)
        const valid=k=>f+k*p>=r+10 && f+k*p<=118
        const first=[0,1,2,3].find(valid) ?? null
        allowed=allowed.filter(c=>{
          const k=decode(c,r)
          return k===null ? first===null : valid(k)
        })
        // At period 58 the old exact-phase planner rejects the entire
        // 52 µs table. Here the reader can preserve the other phases.
        if (plan.supported) {
          const band=plan.plan.find(b=>b.firstAnswer<=f && f<=b.lastAnswer)
          if (band.tick!==first) throw Error('Different shift plan')
        } else if (p!==58 || r!==52 || plan.alternative.kind!=='none' ||
                   plan.alternative.phaseUs!==3) throw Error('Different shift conflict')
        if (first===null) {
          if (tick!==null) throw Error('Expected refusal')
          refused.push({periodUs:p,phaseUs:f,readyUs:r})
        } else {
          if (tick===null || !valid(tick)) throw Error('Lost stop')
          if (tick!==first) {
            if (goal==='earliest') throw Error('Earlier pulse available')
            delayed++
            maxExtraUs=Math.max(maxExtraUs,(tick-first)*p)
          }
          if (!valid(p+f>=61 ? 1 : 2)) missedByEarlyRule++
        }
      }
      rows.push({p,f,code,allowed,firstCode:encode(p,f,'earliest')})
    }
  }
  const witnesses=[[57,0],[57,5]]
  if (maxPeriodUs===58) witnesses.push([58,3])
  if (goal==='earliest') witnesses.push([57,4])
  const range=(start,end)=>Array.from({length:end-start+1},(_,i)=>start+i)
  const separate=goal==='earliest'
    ? splitTable(rows,range(31,maxPeriodUs),[0,...range(3,30)],range(2,30))
    : maxPeriodUs===58
      ? splitTable(rows,[31,45,52,55,57,58],[0,3,4,5,7,10,17,31],[2,3,4,5,7,11,19,35])
      : splitTable(rows,[31,45,52,55,57],[0,5,7,10,17,31],[4,5,7,11,19,35])
  return {goal,maxPeriodUs,served:rows.length*2-refused.length,refused,delayed,maxExtraUs,
    missedByEarlyRule,letters:[...new Set(rows.map(row=>row.code))].sort(),
    incompatiblePairsUs:witnesses,separate}
}

function study() {
  const inspect=require('./fork-shift').createShift()
  return {synthetic:true,readyUs:[51,52],cases:[
    comparison(inspect,'stop',57),comparison(inspect,'stop',58),comparison(inspect,'earliest',58)]}
}

function card({cases:[,compact,fast]}) {
  const pulse=k=>k===null ? 'keine Zusage' : 'Impuls '+k
  return [
    'Takt 31–58 µs. Die Lesestelle kennt Takt und Versatz genau.',
    'Nur die Empfangsstelle kennt die Antwortzeit. Sie wartet auf den Buchstaben.',
    'Takt und Versatz in µs addieren.',
    'Ab 62 → A. Bis 60 → B.',
    'Bei 61 und Takt 58 → C.',
    'Bei 61 und kleinerem Takt → B im kurzen Alphabet, D für den frühesten Impuls.',
    'Buchstabe · nach 51 µs · nach 52 µs',
    ...fast.letters.map(c=>[c,pulse(decode(c,51)),pulse(decode(c,52))].join(' · ')),
    'In beiden Varianten passen '+fast.served+' Fälle. Bei anderen Antwortzeiten keine Zusage.',
    'D spart bei '+compact.delayed+' Antworten einen Takt, planmäßig bis zu '+compact.maxExtraUs+' µs.',
    'Bei unklaren Daten neu planen. Freigabe am Ziel erneut prüfen.'
  ].join('\n')
}

module.exports={encode,decode,study}
if (require.main===module) {
  const [mode,...args]=process.argv.slice(2)
  const number=x=>{
    if (!/^(0|[1-9]\d*)$/.test(x)) throw RangeError('Expected integer')
    return Number(x)
  }
  const title='Ost · Synthetisches Planspiel · Keine Fahranweisung\n'
  try {
    if (mode==='--json' && !args.length) console.log(JSON.stringify(study()))
    else if (mode==='--bericht' && !args.length) console.log(title+card(study()))
    else if (['--lesen','--frueh'].includes(mode) && args.length===2) {
      const code=encode(number(args[0]),number(args[1]),mode==='--frueh'?'earliest':'stop')
      console.log(title+'Ein Buchstabe für beide Antwortzeiten → '+code)
    } else if (mode==='--antwort' && args.length===2) {
      const tick=decode(args[0],number(args[1]))
      console.log(title+(tick===null ? 'Keine Zusage. Neu planen.' :
        'Im Modell passt Impuls '+tick+'. Freigabe am Ziel erneut prüfen.'))
    } else throw RangeError('Check arguments')
  } catch {
    console.error('Keine Zusage. Beispiel und Eingaben prüfen.')
    process.exitCode=2
  }
}
