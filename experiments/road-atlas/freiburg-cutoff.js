'use strict'
// One reviewed approval. The reviewer's stop can arrive before registration.
// All three workers go through this gate. A lost answer is read, never re-run.
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const {randomUUID} = require('node:crypto')
const {DatabaseSync} = require('node:sqlite')
const {setup,review,cancel,retry,successorDesk} = require('./freiburg-receipt')
const {attempt,time,attribution} = require('./freiburg-restart')
const {approve,reissue,claim} = require('./freiburg-reissue')
const check = ok=>{if (!ok) throw RangeError('Stopp und Ersatzauftrag gemeinsam prüfen')}
const actions = ['A','C','X']
const orders = ['ACX','AXC','CAX','CXA','XAC','XCA']
const identity = (job,tickets)=>JSON.stringify(job.slice(1).concat(tickets||[]))
const blocked = (approval,stop)=>JSON.stringify({blocked:approval,stop})
const ledger = folder=>path.join(folder,'gate.db')

function prepare(folder,terms) {
  return createGate(folder,terms)
}

function createGate(folder,terms,tickets) {
  const {file,initial,driver} = setup(folder)
  attempt(file,initial,'north',()=>4000000,driver)
  const request = review(file,driver,initial)
  check(cancel(file,driver,initial,request)==='cancelled')
  const input = [folder,initial,request,terms]
  const approval = approve(...input)
  fs.closeSync(fs.openSync(ledger(folder),'wx',0o600))
  const db = new DatabaseSync(ledger(folder))
  try {
    db.exec(`PRAGMA synchronous=FULL; BEGIN IMMEDIATE;
      CREATE TABLE permit (id INTEGER PRIMARY KEY CHECK(id=1), paper TEXT NOT NULL) STRICT;
      CREATE TABLE history (n INTEGER PRIMARY KEY CHECK(n BETWEEN 1 AND 3),
        task TEXT UNIQUE NOT NULL, answer TEXT NOT NULL, receipt TEXT) STRICT`)
    db.prepare('INSERT INTO permit VALUES(1,?)').run(identity([...input,approval],tickets))
    db.exec('COMMIT')
  } finally {db.close()}
  return [...input,approval]
}

// Compare both books to the committed prefix before trusting an old answer.
// A crash between a change in the books and the gate commit stops the desk.
// Never fill in missing decisions from the operator's next request.
function audit(job,rows,tickets) {
  const [folder,initial,request,,approval] = job
  const args = ['authority.db','driver.db'].map(f=>path.join(folder,f))
  check(retry(...args,initial,request)==='cancelled')
  const answers = {}
  let release = false, north = null, stop = null
  for (const [i,{n,task,answer,receipt}] of rows.entries()) {
    check(n===i+1 && actions.includes(task) && !Object.hasOwn(answers,task))
    if (task!=='X' || (!tickets && answers.A!=='registered')) check(receipt===null)
    if (task==='A') check(answer===(answers.X?'blocked':'registered'))
    if (task==='C') {
      if (answers.X) check(answer==='cancelled')
      else if (!answers.A) check(answer==='unregistered')
      else {
        check(['released','deadline','unsupported'].includes(answer))
        north = answer
        release = answer==='released'
      }
    }
    if (task==='X') {
      check(answer===(release?'too-late':'cancelled'))
      stop = receipt
      if (tickets) {
        // A pre-registration hold stores the request ID directly. Otherwise
        // bind the gate to the ID independently recorded in both books.
        answers.owner = answers.A==='registered'?JSON.parse(stop)?.id:stop
        check(tickets.includes(answers.owner))
      }
    }
    answers[task] = answer
  }
  if (answers.A==='registered') {
    const desk = successorDesk(...job)
    const view = desk.read()
    check(view.outcomes[0]===north && view.outcomes[1]===null &&
      view.cancellation===answers.X)
    if (answers.X) check(desk.recover(stop)===answers.X)
  } else {
    // Even an older reissue writer must see the occupied slot after X.
    const files = fs.readdirSync(folder)
    check(!files.includes('second') && files.includes('successor')===!!answers.X)
    if (answers.X) {
      const file = path.join(folder,'successor')
      const s = fs.lstatSync(file)
      check(s.isFile() && !(s.mode & 0o077) &&
        fs.readFileSync(file,'utf8')===blocked(approval,answers.owner))
    }
  }
  return answers
}

// A, C and X each identify exactly one operation for this permit. Repeating
// C after an early refusal cannot turn the refused request into a booking.
function act(job,task,clock) {
  return operate(job,task,clock)
}

// A conflict can be inferred from just the winning record. Only a separate
// submission gives us evidence for the other ticket. Keep this optional
// receipt in the same gate transaction, apart from the decision history.
function secondReceipt(db,approval,tickets,seen) {
  const entry = db.prepare("SELECT type FROM sqlite_schema WHERE name='second_stop' COLLATE NOCASE").get()
  if (!entry) return false
  check(entry.type==='table' && seen.X)
  const rows = db.prepare('SELECT approval=? AND winner=? AND other=? AS matches FROM second_stop LIMIT 2')
    .all(approval,seen.owner,tickets.find(t=>t!==seen.owner))
  check(rows.length===1 && rows[0].matches===1)
  return true
}

function operate(job,task,clock,tickets,{id,readOnly=false,withReceipt=false,snapshot=false}={}) {
  check(actions.includes(task) && Array.isArray(job) && job.length===5)
  const [folder,,,,approval] = job
  const file = ledger(folder)
  const s = fs.lstatSync(file)
  check(s.isFile() && !(s.mode & 0o077))
  const db = new DatabaseSync(file,{readOnly})
  try {
    db.exec('PRAGMA busy_timeout=10000')
    db.exec(readOnly?'PRAGMA query_only=ON; BEGIN':'PRAGMA synchronous=FULL; BEGIN IMMEDIATE')
    // Node's SQLite reader can truncate TEXT at an embedded NUL. Compare
    // exact papers in SQL and reject such suffixes before decoding history.
    check(db.prepare('SELECT 1 FROM permit WHERE id=1 AND paper=?').get(identity(job,tickets)))
    const rows = ()=>{
      const entries = db.prepare(`SELECT *, instr(task || answer || coalesce(receipt,''),char(0)) AS nul
        FROM history ORDER BY n LIMIT 4`).all()
      check(entries.every(row=>row.nul===0))
      return entries
    }
    const prior = rows()
    const seen = audit(job,prior,tickets)
    let recorded = withReceipt && secondReceipt(db,approval,tickets,seen)
    if (snapshot) {
      // Pin the first decision and the competing receipt in one gate read.
      // A or C after the first stop cannot change that decision.
      check(readOnly && withReceipt && task==='X')
      const end = prior.findIndex(row=>row.task==='X')+1
      const prefix = prior.slice(0,end).map(({task,answer,receipt})=>[task,answer,receipt])
      db.exec('COMMIT')
      return {owner:seen.owner,decision:seen.X,prefix,recorded}
    }
    let answer = seen[task], receipt = null
    if (task==='X' && tickets && seen.X && seen.owner!==id) answer = 'conflict'
    if (!answer && readOnly) answer = 'unknown'
    if (!answer) {
      if (task==='A') {
        if (seen.X) answer = 'blocked'
        else {
          check(reissue(...job))
          answer = 'registered'
        }
      } else if (task==='C') {
        if (seen.X) answer = 'cancelled'
        else if (!seen.A) answer = 'unregistered'
        else answer = claim(...job,'north',clock).result.reason
      } else if (seen.A) {
        const desk = successorDesk(...job)
        receipt = desk.read(id).request
        answer = desk.submit(receipt)
      } else {
        receipt = id??null
        fs.writeFileSync(path.join(folder,'successor'),blocked(approval,id),
          {mode:0o600,flag:'wx',flush:true})
        answer = 'cancelled'
      }
      db.prepare('INSERT INTO history VALUES(?,?,?,?)').run(prior.length+1,task,answer,receipt)
      check(audit(job,rows(),tickets)[task]===answer)
    }
    if (withReceipt && answer==='conflict' && !readOnly && !recorded) {
      db.exec(`CREATE TABLE second_stop (approval TEXT PRIMARY KEY, winner TEXT NOT NULL,
        other TEXT NOT NULL CHECK(other<>winner)) STRICT`)
      db.prepare('INSERT INTO second_stop VALUES(?,?,?)').run(approval,seen.owner,id)
      recorded = secondReceipt(db,approval,tickets,seen)
    }
    db.exec('COMMIT')
    if (!withReceipt) return answer
    if (answer==='unknown') return {answer:'unrecorded',receipt:'unconfirmed'}
    return {answer,receipt:answer==='conflict' && !recorded?'unconfirmed':'recorded'}
  } finally {db.close()}
}

// Two pre-issued tickets. Keep the roster at the gate and each exact
// paper with its respective supervisor. A read cannot initiate a stop.
function preparePair(folder,terms) {
  const tickets = [randomUUID(),randomUUID()]
  return {job:createGate(folder,terms,tickets),tickets}
}

function pairDesk(pair) {
  return paired(pair,false)
}

function deliveryDesk(pair) {
  return paired(pair,true)
}

function checkTickets(tickets) {
  check(Array.isArray(tickets) && tickets.length===2 && tickets[0]!==tickets[1] &&
    Array.from(tickets).every(id=>typeof id==='string' && id.length===36))
}

// Private desk observation. Never include the raw prefix in a report.
function stopSnapshot({job,tickets}) {
  checkTickets(tickets)
  return operate(job,'X',undefined,tickets,{readOnly:true,withReceipt:true,snapshot:true})
}

function paired({job,tickets},withReceipt) {
  checkTickets(tickets)
  function answer(id,readOnly) {
    check(tickets.includes(id))
    return operate(job,'X',undefined,tickets,{id,readOnly,withReceipt})
  }
  return {
    register:()=>operate(job,'A',undefined,tickets),
    claim:clock=>operate(job,'C',clock,tickets),
    submit:id=>answer(id,false),
    recover:id=>{
      try {return answer(id,true)}
      catch {return withReceipt?{answer:'unknown',receipt:'unknown'}:'unknown'}
    }
  }
}

function trial(deadlineUs,withdrawUs,reserveUs,start,order,root=os.tmpdir()) {
  check(time(start) && orders.includes(order))
  const folder = fs.mkdtempSync(path.join(root,'atlas-cutoff-'))
  try {
    const terms = {deadlineUs,withdrawUs,reserveUs}
    const job = prepare(folder,terms)
    let samples = 0
    for (const task of order) act(job,task,()=>{samples++;return start})
    // All replies were lost. Delayed duplicates arrive in a different order.
    const decision = act(job,'X')
    const outcome = act(job,'C')
    const approved = act(job,'A')==='registered'
    check(samples===Number(order==='ACX'))
    return {...terms,start,order,approved,claim:outcome,decision,retry:act(job,'X'),
      final:decision==='too-late'?'spent':'cancelled'}
  } finally {fs.rmSync(folder,{recursive:true})}
}

function exercise(root=os.tmpdir()) {
  const t = 4244000
  const schedules = [[8000000,null,null],[7999999,null,null],[9000000,t,t+1]]
  return {synthetic:true,rows:schedules.flatMap(args=>orders.map(o=>trial(...args,t,o,root))),attribution}
}

function report({rows,attribution}) {
  const label = {unregistered:'noch nicht erfasst',cancelled:'schon gestoppt',
    released:'vergeben',deadline:'zu spät',unsupported:'Beleg fehlt'}
  return ['Freiburg · Was gilt nach drei verlorenen Antworten?',
    'A erfasst den Ersatzauftrag. C prüft für Nord. X stoppt den Auftrag.',
    'Jede Zeile beginnt neu. Nord prüft frühestens bei 4,244000 s.',
    ...rows.map(r=>[r.order,'Ziel '+r.deadlineUs+' µs',
      r.approved?'erfasst':'Erfassung gesperrt','Nord '+label[r.claim],
      r.final==='spent'?'Stopp zu spät':'Stopp bestätigt'].join(' · ')),
    'Eine frühe Ablehnung bleibt auch nach der Erfassung bestehen. Keine neue Prüfung durch Wiederholung.',
    'Nur Modellentscheidungen. Keine Fahrtbestätigung, Navigation oder Abrechnung.',attribution].join('\n')
}

module.exports={prepare,act,preparePair,pairDesk,deliveryDesk,stopSnapshot,trial,exercise,report}
if (require.main===module) {
  const [mode='--bericht',...rest] = process.argv.slice(2)
  check(!rest.length && ['--bericht','--json'].includes(mode))
  const result = exercise()
  console.log(mode==='--json'?JSON.stringify(result):report(result))
}
