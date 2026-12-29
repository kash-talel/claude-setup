// /issue-loop [N | stop]: /issue, merge if approved but left open, repeat.
//
// /issue runs in the background as a subagent (the dispatcher), so the owner can keep talking to
// Claude meanwhile: the loop follows the dispatcher's own turns and never clears the conversation.
// The outcome is read from what issue-next.ps1 / issue-finish.ps1 print in the dispatcher, never
// from the model's words. The loop lives in this module's memory: a reload or a restart ends it.
import type { EngineInterface, Register } from 'claude-code'

type Outcome =
  | { kind: 'done' | 'no-change' | 'question' | 'failed' | 'setup' | 'none'; issue: string }
  | { kind: 'unmerged'; issue: string; pr: string; head: string; hasUnpushedWork: boolean }

type Loop = {
  max: number
  ran: number
  failuresInARow: number
  isStopping: boolean
  phase: 'starting' | 'issue' | 'merging'
  dispatcher: string // the agent that ran issue-next.ps1; '' until it has
  issue: string // the issue it picked, for the messages
  outcome: Outcome | null
  mergingPr: string
  step: number
  log: string[]
}

const MAX_FAILURES = 3
const STALL_MS = 3 * 60 * 60 * 1000
const MERGE_MS = 60 * 60 * 1000
const REST_MS = 15 * 1000

export function parseFinish(out: string): Outcome | null {
  const issue = /Issue #(\d+)/.exec(out)?.[1] ?? '?'
  // The banner's own headline only: the report under it can quote anything.
  const head = /(COMPLETED|YOUR DECISION NEEDED|APPROVED, NOT MERGED|SETUP PROBLEM): Issue #|Issue #\d+ .*was not completed by/.exec(out)
  if (!head) return null
  switch (head[1]) {
    case 'COMPLETED':
      return { kind: /COMPLETED: Issue #.*, no code change needed\./.test(out) ? 'no-change' : 'done', issue }
    case 'YOUR DECISION NEEDED':
      return { kind: 'question', issue }
    case 'SETUP PROBLEM':
      return { kind: 'setup', issue }
    case 'APPROVED, NOT MERGED': {
      const pr = /\/pull\/(\d+)/.exec(out)?.[1]
      if (!pr) return { kind: 'failed', issue }
      // The commit the reviewer approved, from the merge command the banner prints. None: the owner merges it.
      const head = new RegExp(`merge-pr\\.ps1 -Pr ${pr} -Reviewed -Head ([0-9a-f]{40})\\b`).exec(out)?.[1] ?? ''
      return { kind: 'unmerged', issue, pr, head, hasUnpushedWork: out.includes('Do not merge yet') }
    }
    default:
      return { kind: 'failed', issue }
  }
}

let loop: Loop | null = null

function status($: EngineInterface, text: string) {
  $.ui.status(loop ? `issue-loop: ${text}${loop.isStopping ? ' (stopping after this)' : ''}` : undefined)
}

function end($: EngineInterface, why: string) {
  if (!loop) return
  const text = [`issue-loop ended: ${why}`, ...loop.log].join('\n')
  loop = null
  $.ui.status(undefined)
  $.ui.log(text)
  void $.ui.notify(text, { title: 'issue-loop' }).catch(() => {})
}

// Commands and prompts may not be queued from inside a hook the turn waits on.
function later($: EngineInterface, mine: Loop, ms: number, work: () => Promise<void> | void) {
  const step = mine.step
  $.clock.after(ms, async () => {
    if (loop !== mine || mine.step !== step) return
    try {
      await work()
    } catch (error) {
      if (loop === mine) end($, `could not continue (${String(error)})`)
    }
  })
}

// `idle` has ended too: a finished agent is listed so for 30 seconds, and for as long as the owner has
// its view open. One that waits for its own background work is `waiting`.
const isLive = (a: { status: string }) => !['idle', 'completed', 'failed', 'killed'].includes(a.status)

function startIssue($: EngineInterface, mine: Loop) {
  mine.step += 1
  mine.phase = 'starting'
  mine.outcome = null
  mine.dispatcher = ''
  mine.issue = ''
  whenFree($, mine)
}

// While another dispatcher lives (the last one still ending, one from before /clear, or an /issue
// the owner typed), /issue would run in the foreground and two workers could touch the same files.
function whenFree($: EngineInterface, mine: Loop) {
  later($, mine, 3000, async () => {
    const isBusy = (await $.agent.list()).some(a => a.type === 'issue-dispatcher' && isLive(a))
    if (loop !== mine) return
    if (isBusy) {
      if (mine.isStopping) return end($, 'you asked it to stop')
      status($, 'waiting for an earlier /issue to end')
      return whenFree($, mine)
    }
    mine.phase = 'issue'
    mine.ran += 1
    status($, `run ${mine.ran}${mine.max === Infinity ? '' : ` of ${mine.max}`}`)
    later($, mine, STALL_MS, () => {
      void $.ui.notify('This issue has been running for 3 hours. Have a look.', { title: 'issue-loop' }).catch(() => {})
    })
    await $.command.run({ command: 'issue' })
  })
}

function finishIssue($: EngineInterface, mine: Loop, line: string, isFailure: boolean) {
  mine.log.push(line)
  mine.failuresInARow = isFailure ? mine.failuresInARow + 1 : 0
  if (mine.isStopping) return end($, 'you asked it to stop')
  if (mine.failuresInARow >= MAX_FAILURES) return end($, `${MAX_FAILURES} issues in a row did not finish`)
  if (mine.ran >= mine.max) return end($, `${mine.ran} issue(s) run`)
  startIssue($, mine)
}

// The dispatcher ended a turn without a result. Waiting for a background command is fine; ended is not.
// It should not end before its worker or reviewer. If it did, the loop stays until they have ended too:
// starting another issue beside them, or saying it is over, would both be wrong.
function checkDispatcher($: EngineInterface, mine: Loop) {
  const id = mine.dispatcher
  later($, mine, REST_MS, async () => {
    if (mine.outcome || mine.dispatcher !== id) return
    const agents = await $.agent.list()
    if (loop !== mine || mine.outcome) return
    if (agents.some(a => a.id === id && isLive(a))) return
    const child = agents.find(a => a.parentId === id && isLive(a))
    if (child) {
      status($, `the /issue run for #${mine.issue} stopped early, "${child.description}" is still running`)
      return checkDispatcher($, mine)
    }
    end($, `the /issue run for #${mine.issue || '?'} stopped without a result. Its PR, if it opened one, has had no review: /issue ${mine.issue || '<number>'} force picks it up`)
  })
}

async function isMerged($: EngineInterface, pr: string) {
  try {
    const r = await $.process.run(['gh', 'pr', 'view', pr, '--json', 'state', '--jq', '.state'])
    return r.exitCode === 0 && r.stdout.trim() === 'MERGED'
  } catch {
    return false
  }
}

async function settleMerge($: EngineInterface, mine: Loop) {
  const pr = mine.mergingPr
  mine.step += 1
  const step = mine.step
  const merged = await isMerged($, pr)
  if (loop !== mine || mine.step !== step) return
  const issue = mine.outcome?.issue ?? '?'
  finishIssue($, mine, merged ? `#${issue}: merged (PR #${pr})` : `#${issue}: PR #${pr} approved but still NOT merged`, !merged)
}

function merge($: EngineInterface, mine: Loop, pr: string, head: string) {
  mine.step += 1
  mine.phase = 'merging'
  mine.mergingPr = pr
  status($, `merging PR #${pr}`)
  later($, mine, MERGE_MS, () => settleMerge($, mine))
  later($, mine, 500, async () => {
    await $.prompt.submit({
      text:
        `The owner started /issue-loop, which merges PRs the pr-reviewer approved but left open. PR #${pr} is one. Run exactly:\n` +
        `powershell -NoProfile -File .claude/scripts/merge-pr.ps1 -Pr ${pr} -Reviewed -Head ${head}\n` +
        'with run_in_background: true (CI can take 30+ minutes) and wait for its notification; never poll. ' +
        'If it is refused or fails, do not merge any other way and do not change code. ' +
        `When it has ended, finish with one line: "MERGE-RESULT #${pr}: " followed by the script's last line or the reason.`,
    })
  })
}

// Marks the loop to end after the current issue; the person gets there by command or by saying so.
function stopAfterThis($: EngineInterface) {
  if (!loop) return 'issue-loop is not running, so it will not start another issue. An issue already being worked on still finishes.'
  loop.isStopping = true
  status($, `run ${loop.ran}`)
  return 'issue-loop will stop after the current issue.'
}

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    await $.command.register({
      name: 'issue-loop',
      description: 'Run /issue again and again in the background, and merge approved PRs left open',
      argumentHint: '[how many | stop]',
      immediate: true,
    })
    // The loop does not read the chat: without this, "stop after this issue" said to Claude is lost.
    await $.tool.register({
      name: 'stop_after_current_issue',
      title: 'Stop issue-loop',
      description:
        'Ends /issue-loop after the issue it is working on. Call it when the user asks, in any words, to stop the loop, ' +
        'to finish the current issue and then stop, or not to start another issue: the loop is a separate program and ' +
        'does not see the chat. It does not interrupt the current issue. Tell the user what it answers.',
      isDeferred: false,
    })
    return next(e)
  })

  on('command.run', { command: 'issue-loop' }, async ($, e) => {
    const arg = e.args.trim().toLowerCase()
    if (arg === 'stop') {
      return { text: stopAfterThis($) }
    }
    if (arg !== '' && !/^[1-9]\d*$/.test(arg)) return { text: 'Usage: /issue-loop, /issue-loop 5, or /issue-loop stop' }
    if (loop) return { text: `issue-loop is already on run ${loop.ran}. /issue-loop stop ends it.` }
    if (!(await $.command.list()).some(c => c.name === 'issue')) {
      return { text: 'This project has no /issue command. Start Claude in a project that has the kit.' }
    }
    loop = {
      max: arg === '' ? Infinity : Number(arg),
      ran: 0, failuresInARow: 0, isStopping: false,
      phase: 'starting', dispatcher: '', issue: '', outcome: null, mergingPr: '', step: 0, log: [],
    }
    startIssue($, loop)
    return { text: 'issue-loop started in the background; you can keep talking to Claude. /issue-loop stop ends it after the current issue.' }
  })

  on('tool.run', { tool: 'mcp__issue-loop__stop_after_current_issue' }, async ($, e) => {
    // The person's own conversation only: an issue's text must not end the loop through an agent.
    if (e.agentId !== undefined) return { deny: 'only the main conversation can stop issue-loop' }
    return { result: stopAfterThis($) }
  })

  on('tool.call', async ($, e, next) => {
    const ran = await next(e)
    if (!loop || loop.phase !== 'issue' || e.agentId === undefined) return ran
    if (e.tool !== 'PowerShell' && e.tool !== 'Bash') return ran
    const command = String((e as { command?: unknown }).command ?? '')
    const out = String((ran.result as { stdout?: unknown } | undefined)?.stdout ?? '')
    // The first agent to pick an issue is the dispatcher. Its worker or reviewer may run or print
    // these scripts too (in the kit's own repository), and that is not the outcome.
    if (loop.dispatcher === '' && command.includes('issue-next.ps1')) loop.dispatcher = e.agentId
    if (loop.dispatcher !== e.agentId) return ran
    if (command.includes('issue-next.ps1')) loop.issue = /"number":(\d+)/.exec(out)?.[1] ?? loop.issue
    if (command.includes('issue-finish.ps1')) loop.outcome = parseFinish(out) ?? loop.outcome
    else if (command.includes('issue-next.ps1') && /"action":"(none|parked)"/.test(out)) loop.outcome = { kind: 'none', issue: '' }
    else if (command.includes('issue-next.ps1') && /"action":"setup"/.test(out)) loop.outcome = { kind: 'setup', issue: '?' }
    return ran
  })

  on('turn.complete', async ($, e, next) => {
    const result = await next(e)
    if (!loop || loop.phase === 'starting') return result
    // While an issue runs only the dispatcher's turns count: the main conversation is the owner's.
    if (loop.phase === 'issue' ? loop.dispatcher === '' || e.agentId !== loop.dispatcher : e.agentId !== undefined) return result
    if (e.reason !== 'answer') {
      end($, e.reason === 'aborted' ? 'interrupted' : `Claude stopped with an ${e.reason} (usage limit or API problem?)`)
      return result
    }
    const mine = loop
    if (mine.phase === 'merging') {
      if (e.answer.includes(`MERGE-RESULT #${mine.mergingPr}:`)) void settleMerge($, mine)
      return result
    }
    const o = mine.outcome
    if (!o) {
      checkDispatcher($, mine) // waiting on CI or agy, or gone
      return result
    }
    if (o.kind === 'unmerged') {
      if (o.hasUnpushedWork) finishIssue($, mine, `#${o.issue}: PR #${o.pr} not merged, it has unpushed work`, true)
      else if (!o.head) finishIssue($, mine, `#${o.issue}: PR #${o.pr} approved, waits for you on GitHub`, false)
      else merge($, mine, o.pr, o.head)
    } else if (o.kind === 'none') end($, 'no open issues left')
    else if (o.kind === 'setup') {
      mine.log.push(`#${o.issue}: setup problem`)
      end($, 'setup problem, the same issue would be picked again')
    } else if (o.kind === 'no-change') finishIssue($, mine, `#${o.issue}: closed, no code change needed`, false)
    else if (o.kind === 'done') finishIssue($, mine, `#${o.issue}: merged`, false)
    else if (o.kind === 'question') finishIssue($, mine, `#${o.issue}: needs YOUR decision, left open`, false)
    else finishIssue($, mine, `#${o.issue}: failed or blocked, labelled and skipped`, true)
    return result
  })

  on('session.end', ($, e, next) => {
    if (loop) end($, 'the conversation was cleared or closed')
    return next(e)
  })
}
