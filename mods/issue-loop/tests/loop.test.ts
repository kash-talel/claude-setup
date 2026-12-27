import { expect, mock, test } from 'claude-code/testing'

const PR = 'https://github.com/o/r/pull/77'
const HEAD = 'a'.repeat(40)
const DONE = `✅ COMPLETED: Issue #1 ("a") resolved by claude/sonnet, PR merged.\n🔗 PR: ${PR}`
const OPEN = `?? APPROVED, NOT MERGED: Issue #1 ("a") by claude/sonnet; PR still open.\n?? PR: ${PR}\nMerge it: powershell -File .claude/scripts/merge-pr.ps1 -Pr 77 -Reviewed -Head ${HEAD}`
const OWNER = `?? APPROVED, NOT MERGED: Issue #1 ("a") by claude/sonnet; PR still open.\n?? PR: ${PR}\nMerge it on GitHub: ${PR}`
const UNPUSHED = `${OPEN}\nDo not merge yet: unpushed work`
const ASK = `YOUR DECISION NEEDED: Issue #1 ("a") by claude/sonnet, PR open.\nPR: ${PR}`
const FAILED = `Issue #1 ("a") was not completed by claude/sonnet: BLOCKED, labelled blocked.\nSUMMARY: APPROVED, NOT MERGED is quoted here`
const SETUP = `SETUP PROBLEM: Issue #1 ("a") was not worked on`

async function world($: any, on: any, prState = 'MERGED') {
  const clock = mock.clock(on)
  const w = { ran: [] as string[], prompts: [] as string[], logs: [] as string[], out: '', clock }
  on('command.register', (_: any, e: any) => ({ value: { command: e.name } }))
  on('command.list', () => ({ value: [{ name: 'issue', description: '', source: 'user' }] }))
  on('command.run', (_: any, e: any) => { w.ran.push(e.command); return { text: '' } })
  on('session.start', (_: any, e: any) => ({ cwd: e.cwd }))
  on('session.end', (_: any, e: any) => ({ sessionId: e.sessionId }))
  on('prompt.submit', (_: any, e: any) => { w.prompts.push(e.text); return { text: e.text } })
  on('process.run', () => ({ value: { exitCode: 0, stdout: `${prState}\n`, stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }))
  on('ui.status', () => ({ value: undefined }))
  on('ui.log', (_: any, e: any) => { w.logs.push(e.text); return { value: undefined } })
  on('ui.notify', () => ({ value: { isSent: true, channel: 'x' } }))
  on('tool.call', () => ({ result: { stdout: w.out, stderr: '', interrupted: false } }))
  on('turn.complete', (_: any, e: any) => ({ text: e.answer }))
  await $.session.start({ cwd: '/', surface: 'terminal', isInteractive: true })
  return w
}
const start = async ($: any, w: any, args = '') => { await $.command.run({ command: 'issue-loop', args }); await w.clock.advance(1000) }
const turn = async ($: any, w: any, answer = 'x', extra: object = {}) => {
  await $.turn.complete({ answer, durationMs: 1, isAborted: false, turnId: 't', reason: 'answer', ...extra })
  await w.clock.advance(1000)
}
const finish = async ($: any, w: any, out: string, script = 'issue-finish.ps1') => {
  w.out = out
  await $.tool.call({ tool: 'PowerShell', command: `powershell -File .claude/scripts/${script} -Number 1` })
  await turn($, w)
}

test('merged issue: clear, then the next one', async ($: any, on: any) => {
  const w = await world($, on)
  await start($, w)
  expect(w.ran).toEqual(['clear', 'issue'])
  await turn($, w, 'waiting for the worker')
  expect(w.ran.length).toBe(2)
  await finish($, w, DONE)
  expect(w.ran).toEqual(['clear', 'issue', 'clear', 'issue'])
  expect(w.prompts.length).toBe(0)
})

test('approved but open: merges, waits for the result, goes on', async ($: any, on: any) => {
  const w = await world($, on)
  await start($, w)
  await finish($, w, OPEN)
  expect(w.prompts.length).toBe(1)
  expect(w.prompts[0]).toContain(`merge-pr.ps1 -Pr 77 -Reviewed -Head ${HEAD}`)
  await turn($, w, 'waiting for CI')
  expect(w.ran.length).toBe(2)
  await turn($, w, 'MERGE-RESULT #77: MERGED #77')
  expect(w.ran.length).toBe(4)
})

test('a merge GitHub does not confirm is reported, not claimed', async ($: any, on: any) => {
  const w = await world($, on, 'OPEN')
  await start($, w, '1')
  await finish($, w, OPEN)
  await turn($, w, 'MERGE-RESULT #77: MERGED #77')
  expect(w.logs.join()).toContain('still NOT merged')
})

test('owner decisions and unpushed work are never merged', async ($: any, on: any) => {
  const w = await world($, on)
  await start($, w)
  await finish($, w, ASK)
  await finish($, w, UNPUSHED)
  await finish($, w, OWNER)
  expect(w.prompts.length).toBe(0)
  expect(w.ran.length).toBe(8)
})

test('three failures in a row end it', async ($: any, on: any) => {
  const w = await world($, on)
  await start($, w)
  for (let i = 0; i < 3; i++) await finish($, w, FAILED)
  expect(w.prompts.length).toBe(0)
  expect(w.ran.length).toBe(6)
  expect(w.logs.join()).toContain('3 issues in a row')
})

test('no issues, a setup problem, a count, stop, Esc and errors end it', async ($: any, on: any) => {
  const w = await world($, on)
  const ends = async (why: string, act: () => Promise<void>, args = '') => {
    w.ran.length = 0; w.logs.length = 0
    await start($, w, args)
    await act()
    expect(w.logs.join()).toContain(why)
    expect(w.ran).toEqual(['clear', 'issue'])
  }
  await ends('no open issues', () => finish($, w, '{"action":"none","pr":null}', 'issue-next.ps1'))
  await ends('setup problem', () => finish($, w, SETUP))
  await ends('1 issue(s) run', () => finish($, w, DONE), '1')
  await ends('you asked', async () => { await $.command.run({ command: 'issue-loop', args: 'stop' }); await finish($, w, DONE) })
  await ends('interrupted', () => turn($, w, '', { reason: 'aborted', isAborted: true }))
  await ends('error', () => turn($, w, '', { reason: 'error' }))
})
