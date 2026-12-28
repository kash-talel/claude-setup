# tools/audit-logs.py on a small made-up history, and the accept/reject rule of the reviewer eval. Needs python.
. (Join-Path $PSScriptRoot 'lib.ps1')
$root = New-TempDir
$proj = Join-Path $root 'C--demo'
$sub = "$proj\s1\subagents"
New-Item -ItemType Directory -Path $sub | Out-Null
$utf8 = New-Object Text.UTF8Encoding($false)

function Entry([string]$type, [int]$sec, $content, [string]$id = '') {
    $m = @{ content = @($content) }
    if ($id) { $m.id = $id; $m.usage = @{ input_tokens = 1; output_tokens = 10; cache_read_input_tokens = 100; cache_creation_input_tokens = 0 } }
    return @{ type = $type; timestamp = ([datetime]'2026-01-01T00:00:00Z').ToUniversalTime().AddSeconds($sec).ToString('yyyy-MM-ddTHH:mm:ss.fffZ'); message = $m } | ConvertTo-Json -Depth 8 -Compress
}
function Use([string]$id, [string]$name, $in) { return @{ type = 'tool_use'; id = $id; name = $name; input = $in } }
function Res([string]$id, [bool]$bad = $false) { return @{ type = 'tool_result'; tool_use_id = $id; is_error = $bad; content = 'SECRET-OUTPUT' } }

# The parent replies last at 10 s. One reviewer works on until 200 s, the other stops at 20 s.
[IO.File]::WriteAllLines("$proj\s1.jsonl", @((Entry 'assistant' 10 (Use 'p1' 'Agent' @{}) 'm0')), $utf8)
$late = @(
    (Entry 'assistant' 0 (Use 't1' 'Skill' @{ skill = 'code-review' }) 'm1'), (Entry 'user' 1 (Res 't1')),
    (Entry 'assistant' 2 (Use 't2' 'Bash' @{ command = 'git add a && git commit -m SECRET-ARG' }) 'm2'), (Entry 'user' 3 (Res 't2')),
    (Entry 'assistant' 4 (Use 't3' 'Skill' @{ skill = 'code-review' }) 'm3'), (Entry 'user' 5 (Res 't3')),
    (Entry 'assistant' 6 (Use 't4' 'Bash' @{ command = 'git push origin HEAD:x' }) 'm4'), (Entry 'user' 7 (Res 't4')),
    (Entry 'assistant' 8 (Use 't5' 'Bash' @{ command = 'powershell -File .claude/scripts/verify.ps1 SECRET-ARG' }) 'm5'), (Entry 'user' 200 (Res 't5' $true)),
    (Entry 'user' 200 (Res 't5' $true)), 'not json')
[IO.File]::WriteAllLines("$sub\agent-a.jsonl", $late, $utf8)
[IO.File]::WriteAllLines("$sub\agent-b.jsonl", @((Entry 'assistant' 20 (Use 't6' 'Skill' @{ skill = 'code-review' }) 'm6')), $utf8)
foreach ($n in 'a', 'b') { [IO.File]::WriteAllText("$sub\agent-$n.meta.json", '{"agentType":"pr-reviewer","toolUseId":"p1"}', $utf8) }

$text = (@(& python "$KitRoot\tools\audit-logs.py" --root $root --json) -join "`n")
Check 'audit exits 0' ($LASTEXITCODE -eq 0)
$a = ($text | ConvertFrom-Json).'C--demo'
Check 'counts subagents and the unread one' ($a.subagents -eq 2 -and $a.unread -eq 1) $text
Check 'counts reviews and the early re-review' ($a.reviewer.runs -eq 2 -and $a.reviewer.reviews -eq 3 -and $a.reviewer.rereview_before_push -eq 1 -and $a.reviewer.and_again_after_push -eq 0) $text
Check 'times a script once, with its error' ($a.scripts.'verify.ps1'.calls -eq 1 -and $a.scripts.'verify.ps1'.errors -eq 1 -and $a.scripts.'verify.ps1'.p50 -eq 192) $text
Check 'adds up tokens per role' ($a.tokens.'pr-reviewer'.output_tokens -eq 60 -and $a.tokens.main.output_tokens -eq 10) $text
Check 'reports the unreadable line' ($a.unparsable -eq 1) $text
Check 'never prints arguments or output' ($text -notmatch 'SECRET')
& python "$KitRoot\tools\audit-logs.py" --root $root --project nothing | Out-Null
Check 'no match exits 1' ($LASTEXITCODE -eq 1)

# The verdict rule, on made-up results.
$rule = @'
import sys
sys.path.insert(0, sys.argv[1])
from run import summary, decide
def row(arm, **k):
    r = dict(arm=arm, held_out=False, expect="fix", ok=True, code_ok=True, outcome="approved", src_changed=True, reviews=2,
             rereview_unpushed=0, self_checked=True, cost=1.0, seconds=60, denials=0)
    r.update(k); return r
def verdict(after, broken=0, **k):
    rows = [row("before", rereview_unpushed=1) for _ in range(10)] + [row("after") for _ in range(9)] + [row("after", **after)]
    rows += [row("after", held_out=True, **k), row("before", held_out=True)]
    return decide(summary(rows), broken, len(rows))[0]
assert verdict({}) == 0
assert verdict(dict(ok=False, code_ok=False)) == 1
assert verdict({}, ok=False) == 1
assert verdict(dict(self_checked=False), self_checked=False) == 1
assert verdict(dict(rereview_unpushed=1), rereview_unpushed=1) == 1
assert verdict({}, broken=5) == 2
bad = [row(a, ok=False) for a in ("before", "after")]
assert decide(summary(bad), 0, 2)[0] == 1
print("rule ok")
'@
[IO.File]::WriteAllText("$root\rule.py", $rule, $utf8)
$r = @(& python "$root\rule.py" "$KitRoot\evals\reviewer")
Check 'the eval verdict rule' ($LASTEXITCODE -eq 0 -and "$r" -match 'rule ok') "$r"

Remove-Item -Recurse -Force -LiteralPath $root
Complete-Tests
