// /issue-loop [N | stop]: /clear, /issue, merge if approved but left open, repeat.
//
// The outcome is read from what issue-next.ps1 / issue-finish.ps1 print, never from the model's
// words. The loop lives in this module's memory: a reload or a restart ends it.
import type { EngineInterface, Register } from 'claude-code'

type Outcome =
  | { kind: 'done' | 'question' | 'failed' | 'setup' | 'none'; issue: string }
  | { kind: 'unmerged'; issue: string; pr: string; head: string; hasUnpushedWork: boolean }

type Loop = {
  max: number
  ran: number
  failuresInARow: number
  isStopping: boolean
  phase: 'clearing' | 'issue' | 'merging'
  outcome: Outcome | null
  mergingPr: string
  step: number
  log: string[]
}

const MAX_FAILURES = 3
const STALL_MS = 3 * 60 * 60 * 1000
const MERGE_MS = 60 * 60 * 1000

export function parseFinish(out: string): Outcome | null {
  const issue = /Issue #(\d+)/.exec(out)?.[1] ?? '?'
  // The banner's own headline only: the report under it can quote anything.
  const head = /(COMPLETED|YOUR DECISION NEEDED|APPROVED, NOT MERGED|SETUP PROBLEM): Issue #|Issue #\d+ .*was not completed by/.exec(out)
  if (!head) return null
  switch (head[1]) {
    case 'COMPLETED':
      return { kind: 'done', issue }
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

function startIssue($: EngineInterface, mine: Loop) {
  mine.step += 1
  mine.phase = 'clearing'
  mine.outcome = null
  later($, mine, 500, async () => {
    await $.command.run({ command: 'clear' })
    if (loop !== mine) return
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

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    await $.command.register({
      name: 'issue-loop',
      description: 'Run /issue again and again: merge approved PRs left open, /clear, next issue',
      argumentHint: '[how many | stop]',
      immediate: true,
    })
    return next(e)
  })

  on('command.run', { command: 'issue-loop' }, async ($, e) => {
    const arg = e.args.trim().toLowerCase()
    if (arg === 'stop') {
      if (!loop) return { text: 'issue-loop is not running.' }
      loop.isStopping = true
      status($, `run ${loop.ran}`)
      return { text: 'issue-loop will stop after the current issue. Press Esc to stop right now.' }
    }
    if (arg !== '' && !/^[1-9]\d*$/.test(arg)) return { text: 'Usage: /issue-loop, /issue-loop 5, or /issue-loop stop' }
    if (loop) return { text: `issue-loop is already on run ${loop.ran}. /issue-loop stop ends it.` }
    if (!(await $.command.list()).some(c => c.name === 'issue')) {
      return { text: 'This project has no /issue command. Start Claude in a project that has the kit.' }
    }
    loop = {
      max: arg === '' ? Infinity : Number(arg),
      ran: 0, failuresInARow: 0, isStopping: false,
      phase: 'clearing', outcome: null, mergingPr: '', step: 0, log: [],
    }
    startIssue($, loop)
    return { text: 'issue-loop started. /issue-loop stop ends it after the current issue; Esc ends it now.' }
  })

  on('tool.call', async ($, e, next) => {
    const ran = await next(e)
    if (!loop || loop.phase !== 'issue' || e.agentId !== undefined) return ran
    if (e.tool !== 'PowerShell' && e.tool !== 'Bash') return ran
    const command = String((e as { command?: unknown }).command ?? '')
    const out = String((ran.result as { stdout?: unknown } | undefined)?.stdout ?? '')
    if (command.includes('issue-finish.ps1')) loop.outcome = parseFinish(out) ?? loop.outcome
    else if (command.includes('issue-next.ps1') && /"action":"none"/.test(out)) loop.outcome = { kind: 'none', issue: '' }
    return ran
  })

  on('turn.complete', async ($, e, next) => {
    const result = await next(e)
    if (!loop || e.agentId !== undefined || loop.phase === 'clearing') return result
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
    if (!o) return result // still waiting on its worker, reviewer or CI
    if (o.kind === 'unmerged') {
      if (o.hasUnpushedWork) finishIssue($, mine, `#${o.issue}: PR #${o.pr} not merged, it has unpushed work`, true)
      else if (!o.head) finishIssue($, mine, `#${o.issue}: PR #${o.pr} approved, waits for you on GitHub`, false)
      else merge($, mine, o.pr, o.head)
    } else if (o.kind === 'none') end($, 'no open issues left')
    else if (o.kind === 'setup') {
      mine.log.push(`#${o.issue}: setup problem`)
      end($, 'setup problem, the same issue would be picked again')
    } else if (o.kind === 'done') finishIssue($, mine, `#${o.issue}: merged`, false)
    else if (o.kind === 'question') finishIssue($, mine, `#${o.issue}: needs YOUR decision, left open`, false)
    else finishIssue($, mine, `#${o.issue}: failed or blocked, labelled and skipped`, true)
    return result
  })

  on('session.end', ($, e, next) => {
    if (loop && loop.phase !== 'clearing') end($, 'the conversation was cleared or closed')
    return next(e)
  })
}
