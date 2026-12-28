'use strict'
// One synthetic job, two dispatchers. Only the trusted register can
// record a departure. No fee, order, vehicle operation or receipt of it.
const dispatch = require('./freiburg-dispatch')
const start = 3412800, last = 4244000
const hold = reason=>({reason,selected:null,finishUs:null})

// Retain a revision even on a failed check. Retain disagreement at that
// revision too. Never carry forward a previous positive as today's proof.
function observed(old,input) {
  const {witness,releaseUs,events} = input
  const head = {...old.head,atUs:releaseUs}
  const answers = {}
  for (const key of ['A','B']) {
    const delivered = events.filter(e=>e.entrance===key && e.receivedUs<=releaseUs)
    head[key] = Math.max(head[key],witness[key],...delivered.map(e=>e.issuedUs))
    const seen = new Set(head[key]===old.head[key]?old.answers[key]:[])
    for (const e of delivered) if (e.issuedUs===head[key]) seen.add(e.throughUs)
    answers[key] = seen
  }
  return {head,answers}
}

function create() {
  const compare = dispatch.create()
  return function job(deadlineUs=8000000) {
    const original = dispatch.save(undefined,deadlineUs)
    const claims = new WeakMap()
    let state = {head:JSON.parse(original).checkpoint,answers:{A:new Set(),B:new Set()}}
    let assignment = {driver:1}, spent = false

    function assign(driver) {
      if (spent || ![1,2].includes(driver)) return false
      // Record each assignment separately, including a return to the same driver.
      assignment = {driver}
      return true
    }

    function prepare(team,sheet=original) {
      if (spent || !['north','south'].includes(team) || sheet!==original) return null
      const ticket = Object.freeze({driver:assignment.driver})
      claims.set(ticket,{team,assignment})
      return ticket
    }

    // The supervisor supplies observations at use, independently of
    // either dispatcher. A callback can model another operation while
    // waiting for the reply. Never issue an ETA to the losing caller.
    function depart(team,ticket,observe) {
      if (spent) return hold('spent')
      const row = claims.get(ticket)
      claims.delete(ticket)
      if (!row || row.team!==team) return hold('invalid')
      if (row.assignment!==assignment) return hold('reassigned')
      const before = state
      const input = structuredClone(typeof observe==='function'?observe():observe)
      if (spent) return hold('spent')
      if (row.assignment!==assignment) return hold('reassigned')
      if (before!==state) return hold('stale')
      if (!input || input.deadlineUs!==deadlineUs) return hold('invalid')
      if (input.releaseUs<state.head.atUs) return hold('stale')
      const sheet = dispatch.save(state.head,deadlineUs)
      let decision
      try {
        decision = compare(input,sheet)
      } catch (e) {
        if (e instanceof RangeError) return hold('invalid')
        throw e
      }
      if (!input.witness || input.witness.atUs!==input.releaseUs) {
        state = {...state,head:{...state.head,atUs:input.releaseUs}}
        return hold(input.witness?'stale':'unsupported')
      }
      state = observed(state,input)
      if (Object.values(state.answers).some(set=>set.size>1)) {
        const events = input.events.filter(e=>state.answers[e.entrance].size<=1)
        decision = compare({...input,events},dispatch.save(state.head,deadlineUs))
      }
      if (!decision.selected) return hold(decision.reason)
      spent = true
      return {reason:'released',selected:decision.selected,finishUs:decision.finishUs}
    }
    return {assign,prepare,depart,spent:()=>spent}
  }
}

// The correction overtakes two earlier notices. In the alternate job
// A is withdrawn again just before B is available. The final A notice
// is still in transit. Its issue is known in the trusted register.
function snapshot(atUs=last,alternate=false,deadlineUs=8000000) {
  if (!Number.isSafeInteger(atUs) || atUs<start || atUs>17928000) throw RangeError('Zeit prüfen')
  const x = dispatch.example()
  x.releaseUs = atUs
  x.deadlineUs = deadlineUs
  x.witness = {atUs,A:atUs<3900000?start:atUs<4000000?3900000:4000000,B:start}
  if (alternate && atUs>=last) {
    x.witness.A = last
    x.events.push({entrance:'A',state:'withheld',issuedUs:last,receivedUs:4400000,throughUs:null})
    if (atUs>last) {
      x.witness.B = last+1
      x.events.push({entrance:'B',state:'open',issuedUs:last+1,receivedUs:last+1,throughUs:9000000})
    }
  }
  x.events = x.events.filter(e=>e.receivedUs<=atUs)
  return x
}

function exercise() {
  const job = create()
  const rows = []
  function add(name,result) { rows.push({name,...result}) }
  const register = job()
  const north = register.prepare('north')
  register.assign(2)
  add('Fahrerwechsel',register.depart('north',north,snapshot(3900000)))
  add('Widerruf vor dem Hinweis',register.depart('south',register.prepare('south'),snapshot(3900000)))
  const n = register.prepare('north'), s = register.prepare('south')
  add('Nord mit neuer Prüfung',register.depart('north',n,snapshot()))
  add('Süd ohne Rückmeldung von Nord',register.depart('south',s,snapshot()))
  for (const target of [8000000,9000000]) {
    const next = job(target)
    next.assign(2)
    const first = next.prepare('north'), second = next.prepare('south')
    add('A zurückgezogen, Ziel bei '+target/1e6+' s',next.depart('north',first,snapshot(last,true,target)))
    add('B eine Mikrosekunde später',next.depart('south',second,snapshot(last+1,true,target)))
  }
  const {attribution} = require('./check-holdouts').snapshot('freiburg').source
  return {synthetic:true,rows,attribution}
}

function report(result) {
  const labels = {spent:'Bereits vergeben. Keine zweite Fahrt.',
    reassigned:'Neue Zuordnung. Bitte erneut prüfen.',unsupported:'Aktueller Nachweis fehlt.',
    deadline:'Zielzeit verfehlt.'}
  const lines = ['Freiburg · Zwei Leitstellen, eine Modellfahrt',
    'Synthetische Beispiele, keine Navigation. Nord und Süd sehen dasselbe alte Blatt.',
    'Eine ausgebliebene Rückmeldung sagt nichts darüber, ob das Fahrzeug gefahren ist.',
    'Ziel bei 8 s ab Start. Widerruf bei 3,9 s, verspätete Meldung bei 4,2 s.',
    'Die Korrektur von 4 s liegt ab 4,1 s vor. Letzter Start für A bei 4,244 s.']
  for (const [i,row] of result.rows.entries()) {
    if (i===4 || i===6) lines.push('','Neuer Modellauftrag · Wechsel bei 4,244 s. B braucht noch 4,62 s.')
    const action = row.selected?'Einmal vergeben über '+row.selected+' · Ziel bei '+
      (row.finishUs/1e6).toFixed(6).replace('.',',')+' s.':labels[row.reason]
    lines.push(row.name+' · '+action)
  }
  return lines.concat('',result.attribution).join('\n')
}

if (require.main===module) {
  const [mode='--bericht',...rest] = process.argv.slice(2)
  if (rest.length || !['--bericht','--json'].includes(mode)) throw RangeError('Eingabe prüfen')
  const result = exercise()
  console.log(mode==='--json'?JSON.stringify(result):report(result))
}

module.exports={create,snapshot,exercise,report}
