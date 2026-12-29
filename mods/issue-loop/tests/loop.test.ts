import { expect, mock, test } from 'claude-code/testing'

const PR = 'https://github.com/o/r/pull/77'
const HEAD = 'a'.repeat(40)
const DONE = `✅ COMPLETED: Issue #1 ("a") resolved by claude/sonnet, PR merged.\n🔗 PR: ${PR}`
const OPEN = `?? APPROVED, NOT MERGED: Issue #1 ("a") by claude/sonnet; PR still open.\n?? PR: ${PR}\nMerge it: powershell -File .claude/scripts/merge-pr.ps1 -Pr 77 -Reviewed -Head ${HEAD}`
const OWNER = `?? APPROVED, NOT MERGED: Issue #1 ("a") by claude/sonnet; PR still open.\n?? PR: ${PR}\nMerge it on GitHub: ${PR}`
const UNPUSHED = `${OPEN}\nDo not merge yet: unpushed work`
const ASK = `YOUR DECISION NEEDED: Issue #1 ("a") by claude/sonnet, PR open.\nPR: ${PR}`
const NO_CHANGE = `✅ COMPLETED: Issue #1 ("a") resolved by claude/sonnet, no code change needed.\nWhy: main has it`
const FAILED = `Issue #1 ("a") was not completed by claude/sonnet: BLOCKED, labelled blocked.\nSUMMARY: APPROVED, NOT MERGED is quoted here`
const SETUP = `SETUP PROBLEM: Issue #1 ("a") was not worked on`

async function world($: any, on: any, prState = 'MERGED') {
  const clock = mock.clock(on)
  const w = { ran: [] as string[], prompts: [] as string[], logs: [] as string[], out: '', agents: [] as any[], clock }
  on('command.register', (_: any, e: any) => ({ value: { command: e.name } }))
  on('command.list', () => ({ value: [{ name: 'issue', description: '', source: 'user' }] }))
  on('command.run', (_: any, e: any) => { w.ran.push(e.command); return { text: '' } })
  on('session.start', (_: any, e: any) => ({ cwd: e.cwd }))
  on('session.end', (_: any, e: any) => ({ sessionId: e.sessionId }))
  on('prompt.submit', (_: any, e: any) => { w.prompts.push(e.text); return { text: e.text } })
  on('process.run', () => ({ value: { exitCode: 0, stdout: `${prState}\n`, stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }))
  on('tool.register', (_: any, e: any) => ({ value: { tool: `mcp__issue-loop__${e.name}` } }))
  on('agent.list', () => ({ value: w.agents }))
  on('ui.status', () => ({ value: undefined }))
  on('ui.log', (_: any, e: any) => { w.logs.push(e.text); return { value: undefined } })
  on('ui.notify', () => ({ value: { isSent: true, channel: 'x' } }))
  on('tool.call', () => ({ result: { stdout: w.out, stderr: '', interrupted: false } }))
  on('turn.complete', (_: any, e: any) => ({ text: e.answer }))
  await $.session.start({ cwd: '/', surface: 'terminal', isInteractive: true })
  return w
}
const start = async ($: any, w: any, args = '') => { await $.command.run({ command: 'issue-loop', args }); await w.clock.advance(5000) }
const turn = async ($: any, w: any, answer = 'x', extra: object = {}) => {
  await $.turn.complete({ answer, durationMs: 1, isAborted: false, turnId: 't', reason: 'answer', ...extra })
  await w.clock.advance(5000)
}
const run = async ($: any, w: any, script: string, out: string, agentId?: string) => {
  w.out = out
  await $.tool.call({ tool: 'PowerShell', command: `powershell -File .claude/scripts/${script} -Number 1`, ...(agentId ? { agentId } : {}) })
}
const D = 'dispatcher'
const pick = ($: any, w: any, out = '{"action":"dispatch"}') => run($, w, 'issue-next.ps1', out, D)
const finish = async ($: any, w: any, out: string) => {
  await pick($, w)
  await run($, w, 'issue-finish.ps1', out, D)
  await turn($, w, 'x', { agentId: D })
}

test('merged issue: the next one, and the conversation is never cleared', async ($: any, on: any) => {
  const w = await world($, on)
  await start($, w)
  expect(w.ran).toEqual(['issue'])
  await finish($, w, DONE)
  expect(w.ran).toEqual(['issue', 'issue'])
  expect(w.prompts.length).toBe(0)
})

test('the owner can talk, and press Esc, while an issue runs', async ($: any, on: any) => {
  const w = await world($, on)
  await start($, w)
  await turn($, w, '', { reason: 'aborted', isAborted: true })
  await pick($, w)
  await turn($, w, 'an answer to the owner')
  await turn($, w, '', { reason: 'aborted', isAborted: true })
  await run($, w, 'issue-finish.ps1', DONE)
  await turn($, w)
  expect(w.ran).toEqual(['issue'])
  expect(w.logs.length).toBe(0)
  await finish($, w, DONE)
  expect(w.ran).toEqual(['issue', 'issue'])
})

test('only the dispatcher decides the outcome, not its worker', async ($: any, on: any) => {
  const w = await world($, on)
  await start($, w)
  await pick($, w)
  await run($, w, 'issue-finish.ps1', FAILED, 'worker')
  await run($, w, 'issue-next.ps1', '{"action":"none"}', 'worker')
  await turn($, w, 'x', { agentId: 'worker' })
  await finish($, w, DONE)
  expect(w.ran).toEqual(['issue', 'issue'])
  expect(w.logs.length).toBe(0)
})

test('a dispatcher that waits is left alone, one that died ends the loop', async ($: any, on: any) => {
  const w = await world($, on)
  await start($, w)
  await pick($, w)
  w.agents = [{ id: D, status: 'waiting' }]
  await turn($, w, 'waiting for CI', { agentId: D })
  await w.clock.advance(60000)
  expect(w.logs.length).toBe(0)
  w.agents = [{ id: D, status: 'completed' }]
  await turn($, w, 'gave up', { agentId: D })
  await w.clock.advance(60000)
  expect(w.logs.join()).toContain('stopped without a result')
})

test('a dispatcher that ended early: the loop stays while its worker runs, then names the issue', async ($: any, on: any) => {
  const w = await world($, on)
  await start($, w)
  await pick($, w, '{"action":"dispatch","number":100}')
  w.agents = [{ id: D, type: 'issue-dispatcher', status: 'completed' }, { id: 'w', parentId: D, type: 'issue-worker', description: 'Resolve issue #100', status: 'waiting' }]
  await turn($, w, 'waiting for the worker', { agentId: D })
  await w.clock.advance(10 * 60000)
  expect(w.logs.length).toBe(0)
  expect(w.ran).toEqual(['issue'])
  w.agents = w.agents.map(a => ({ ...a, status: 'completed' }))
  await w.clock.advance(60000)
  expect(w.logs.join()).toContain('#100 stopped without a result')
  expect(w.logs.join()).toContain('/issue 100 force')
})

test('/issue is not started beside a live dispatcher, and stop works while it waits', async ($: any, on: any) => {
  const w = await world($, on)
  w.agents = [{ id: 'old', type: 'issue-dispatcher', status: 'running' }]
  await start($, w)
  await w.clock.advance(10 * 60000)
  expect(w.ran).toEqual([])
  w.agents = [{ id: 'old', type: 'issue-dispatcher', status: 'completed' }]
  await w.clock.advance(5000)
  expect(w.ran).toEqual(['issue'])
  await finish($, w, DONE)
  w.ran.length = 0
  w.agents = [{ id: 'typed', type: 'issue-dispatcher', status: 'waiting' }]
  await finish($, w, NO_CHANGE)
  await $.command.run({ command: 'issue-loop', args: 'stop' })
  await w.clock.advance(5000)
  expect(w.ran).toEqual([])
  expect(w.logs.join()).toContain('you asked it to stop')
  expect(w.logs.join()).toContain('#1: closed, no code change needed')
})

test('a finished dispatcher whose view is still open (idle) does not hold up the next issue', async ($: any, on: any) => {
  const w = await world($, on)
  await start($, w)
  w.agents = [{ id: D, type: 'issue-dispatcher', status: 'idle' }]
  await finish($, w, DONE)
  expect(w.ran).toEqual(['issue', 'issue'])
})

test('a dispatcher that ended without a result ends the loop while it is still listed as idle', async ($: any, on: any) => {
  const w = await world($, on)
  await start($, w)
  await pick($, w, '{"action":"dispatch","number":100}')
  w.agents = [{ id: D, type: 'issue-dispatcher', status: 'idle' }]
  await turn($, w, 'gave up', { agentId: D })
  await w.clock.advance(60000)
  expect(w.logs.join()).toContain('#100 stopped without a result')
})

test('approved but open: merges, waits for the result, goes on', async ($: any, on: any) => {
  const w = await world($, on)
  await start($, w)
  await finish($, w, OPEN)
  expect(w.prompts.length).toBe(1)
  expect(w.prompts[0]).toContain(`merge-pr.ps1 -Pr 77 -Reviewed -Head ${HEAD}`)
  await turn($, w, 'waiting for CI')
  expect(w.ran.length).toBe(1)
  await turn($, w, 'MERGE-RESULT #77: MERGED #77')
  expect(w.ran.length).toBe(2)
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
  expect(w.ran.length).toBe(4)
})

test('three failures in a row end it', async ($: any, on: any) => {
  const w = await world($, on)
  await start($, w)
  for (let i = 0; i < 3; i++) await finish($, w, FAILED)
  expect(w.prompts.length).toBe(0)
  expect(w.ran.length).toBe(3)
  expect(w.logs.join()).toContain('3 issues in a row')
})

test('asking Claude to stop ends it after the current issue', async ($: any, on: any) => {
  const w = await world($, on)
  const stop = (extra: object = {}) => $.tool.run({ tool: 'mcp__issue-loop__stop_after_current_issue', ...extra })
  expect(JSON.stringify(await stop())).toContain('not running')
  await start($, w)
  expect(JSON.stringify(await stop({ agentId: 'worker' }))).toContain('only the main conversation')
  await finish($, w, DONE)
  expect(w.ran).toEqual(['issue', 'issue'])
  expect(JSON.stringify(await stop())).toContain('will stop after the current issue')
  expect(w.logs.length).toBe(0)
  await finish($, w, DONE)
  expect(w.ran).toEqual(['issue', 'issue'])
  expect(w.logs.join()).toContain('you asked it to stop')
})

test('no issues, a setup problem, a count, stop, a stopped dispatcher and errors end it', async ($: any, on: any) => {
  const w = await world($, on)
  const ends = async (why: string, act: () => Promise<void>, args = '') => {
    w.ran.length = 0; w.logs.length = 0
    await start($, w, args)
    await act()
    expect(w.logs.join()).toContain(why)
    expect(w.ran).toEqual(['issue'])
  }
  const picks = async (out: string) => { await pick($, w, out); await turn($, w, 'x', { agentId: D }) }
  await ends('no open issues', () => picks('{"action":"none","pr":null}'))
  await ends('setup problem', () => picks('{"action":"setup","pr":null}'))
  await ends('setup problem', () => finish($, w, SETUP))
  await ends('1 issue(s) run', () => finish($, w, DONE), '1')
  await ends('you asked', async () => { await $.command.run({ command: 'issue-loop', args: 'stop' }); await finish($, w, DONE) })
  await ends('interrupted', async () => { await pick($, w); await turn($, w, '', { reason: 'aborted', isAborted: true, agentId: D }) })
  await ends('error', async () => { await pick($, w); await turn($, w, '', { reason: 'error', agentId: D }) })
})
