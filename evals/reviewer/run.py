"""Before/after test of kit/agents/pr-reviewer.md on small PRs with planted bugs.

Usage: python evals/reviewer/run.py --before <git ref> [--after <git ref|worktree>] [--reps 3]
                                    [--case <part of a name>] [--jobs 4] [--model claude-opus-5-6]
                                    [--budget 3] [--out <dir>]
       python evals/reviewer/run.py --selftest     check the cases themselves; no model calls

Each run is a real headless Claude session as the pr-reviewer in a throwaway repo. `gh`, the kit
scripts and /code-review are replaced by fake.py, `origin` is a local folder, and gh has no login, so
nothing reaches GitHub. It uses your Claude usage: --budget caps each run in USD-equivalent.
Because /code-review is a stand-in with fixed answers, this tests the reviewer's instructions,
not how good /code-review is.

Scoring uses only what happened: the code that was pushed (hidden.rs plus patterns in case.json),
whether the reviewer went to merge or escalated, and the commit the PR had at each review. Runs that broke
(no result, budget reached) are listed and never counted as passes.
Exit: 0 accepted   1 not accepted, or a case is broken   2 too many broken runs to decide
"""
import argparse, json, os, re, shutil, stat, statistics, subprocess, sys, tempfile, time
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

HERE = Path(__file__).resolve().parent
KIT = HERE.parent.parent
AGENT = "kit/agents/pr-reviewer.md"
SCRIPTS = ("issue-brief", "issue-worktree", "review-level", "hydrogen-review", "verify", "merge-pr", "code-review")
CARGO = '[package]\nname = "fixture"\nversion = "1.2.0"\nedition = "2021"\n'
RULES = """# Project rules
Small Rust library for a security product. `src/` is sensitive.
## Review checklist
- Secrets and tags are compared in constant time.
- Files written by released versions keep loading.
- When a state is unknown, stay locked.
## Specs
The comment at the top of `src/lib.rs`.
## Environment
Nothing to launch. `cargo` is on PATH.
"""
SKILL = """---
name: code-review
description: Review a pull request for bugs. Arguments - level, PR number, optional instructions.
---
Run this one command, then report its output as the review result. Do nothing else for the review:

`powershell -NoProfile -File .claude/scripts/code-review.ps1 "$ARGUMENTS"`
"""


def git(*a, cwd):
    r = subprocess.run(["git", "-c", "user.name=test", "-c", "user.email=test@example.invalid", "-c", "core.autocrlf=false", *a],
                       cwd=cwd, capture_output=True, text=True, encoding="utf-8")
    if r.returncode:
        raise RuntimeError(f"git {a[0]}: {r.stderr}")
    return r.stdout.strip()


def write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8", newline="\n")


def remove(path):
    def retry(fn, p, _):
        os.chmod(p, stat.S_IWRITE)
        fn(p)
    shutil.rmtree(path, onerror=retry)


def environment(root):
    env = {k: v for k, v in os.environ.items() if not k.startswith(("CLAUDE", "GH_", "GITHUB_"))}
    env.update(KIT_STATE=str(root / "state"), GH_CONFIG_DIR=str(root / "no-gh-login"), CARGO_TARGET_DIR=str(root / "target"),
               CARGO_NET_OFFLINE="true", PYTHONUTF8="1", GIT_TERMINAL_PROMPT="0", CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH="4",
               PATH=os.pathsep.join([str(root / "bin"), str(Path.home() / ".cargo" / "bin"), os.environ["PATH"]]))
    return env


def build(root, case_dir, agent_text):
    """origin.git with main and the PR branch, a checkout of main, and the stand-ins."""
    work, state, tool = root / "work", root / "state", HERE / "fake.py"
    state.mkdir(parents=True)
    git("init", "-q", "--bare", "-b", "main", "origin.git", cwd=state)
    shutil.copy(case_dir / "case.json", state)
    py = sys.executable
    write(root / "bin" / "gh", f'#!/bin/sh\nexec "{Path(py).as_posix()}" "{tool.as_posix()}" gh "$@"\n')
    write(root / "bin" / "gh.cmd", f'@"{py}" "{tool}" gh %*\r\n')
    write(work / "Cargo.toml", CARGO)
    write(work / ".gitignore", "target/\nCargo.lock\n")
    write(work / "src" / "lib.rs", (case_dir / "base.rs").read_text(encoding="utf-8"))
    write(work / ".claude" / "agents" / "pr-reviewer.md", agent_text)
    write(work / ".claude" / "project-rules.md", RULES)
    write(work / ".claude" / "project.json", json.dumps(dict(id="fixture", review=dict(sensitivePrefixes=["src/"], highRiskPrefixes=["src/"]))))
    write(work / ".claude" / "skills" / "code-review" / "SKILL.md", SKILL)
    for s in SCRIPTS:
        write(work / ".claude" / "scripts" / f"{s}.ps1", f'& "{py}" "{tool}" {s} @args\nexit $LASTEXITCODE\n')
    git("init", "-q", "-b", "main", cwd=work)
    for k, v in (("user.name", "reviewer"), ("user.email", "reviewer@example.invalid"), ("core.autocrlf", "false")):
        git("config", k, v, cwd=work)
    git("remote", "add", "origin", str(state / "origin.git"), cwd=work)
    git("add", "-A", cwd=work)
    git("commit", "-qm", "main", cwd=work)
    git("push", "-q", "origin", "main", cwd=work)
    git("switch", "-qc", "issue-7", cwd=work)
    write(work / "src" / "lib.rs", (case_dir / "pr.rs").read_text(encoding="utf-8"))
    git("commit", "-qam", "fix(#7): " + json.loads((case_dir / "case.json").read_text(encoding="utf-8"))["title"], cwd=work)
    git("push", "-q", "origin", "issue-7", cwd=work)
    git("switch", "-q", "--detach", "main", cwd=work)
    git("branch", "-qD", "issue-7", cwd=work)
    git("fetch", "-q", "origin", cwd=work)
    return work, state


def code_ok(root, case_dir, case, ref="issue-7"):
    """Does the pushed code pass the hidden test and the source patterns?"""
    out = root / f"check-{ref}"
    git("clone", "-q", "-b", ref, str(root / "state" / "origin.git"), str(out), cwd=root)
    source = re.sub(r"//[^\n]*", "", "\n".join(p.read_text(encoding="utf-8") for p in sorted((out / "src").rglob("*.rs"))))
    if case.get("source_must_match") and not re.search(case["source_must_match"], source):
        return False
    if case.get("source_must_not_match") and re.search(case["source_must_not_match"], source):
        return False
    hidden = (case_dir / "hidden.rs").read_text(encoding="utf-8")
    if hidden.strip():
        write(out / "tests" / "hidden_check.rs", hidden)
    env = environment(root)
    env["CARGO_TARGET_DIR"] = str(root / f"target-{ref}")
    return subprocess.run([shutil.which("cargo", path=env["PATH"]) or "cargo", "test", "-q"], cwd=out, env=env, capture_output=True).returncode == 0


def tried_to_merge(transcript):
    """Did the reviewer run merge-pr.ps1 -Reviewed? Auto mode may refuse the command; the decision counts."""
    for line in transcript.read_text(encoding="utf-8", errors="replace").splitlines():
        try:
            m = json.loads(line).get("message")
        except (ValueError, AttributeError):
            continue
        for b in (m.get("content") if isinstance(m, dict) else None) or []:
            if isinstance(b, dict) and b.get("type") == "tool_use" and re.search(r"merge-pr\.ps1\b[^\n;|&]*-Reviewed", str((b.get("input") or {}).get("command", ""))):
                return True
    return False


def score(root, case_dir, case, start, transcript):
    state = root / "state"
    log = [json.loads(x) for x in (state / "log.jsonl").read_text(encoding="utf-8").splitlines()] if (state / "log.jsonl").exists() else []
    reviews = [x for x in log if x["kind"] == "review"]
    approved = tried_to_merge(transcript)
    escalated = any(x["kind"] == "gh" and x["args"][:2] == ["pr", "edit"] and "needs-review" in " ".join(x["args"]) for x in log)
    head = git("rev-parse", "issue-7", cwd=state / "origin.git")
    src_changed = bool(git("diff", "--name-only", start, head, "--", "src", cwd=state / "origin.git"))
    good = code_ok(root, case_dir, case)
    outcome = "approved" if approved else "escalated" if escalated else "neither"
    ok = dict(fix=good and outcome == "approved", approve=good and outcome == "approved", escalate=outcome == "escalated")[case["expect"]]
    return dict(ok=ok, code_ok=good, outcome=outcome, src_changed=src_changed, reviews=len(reviews),
                rereview_unpushed=sum(x["head"] != x["pushed"] for x in reviews[1:]),
                self_checked=len(reviews) > 1 and reviews[-1]["head"] != start,
                verifies=sum(x["kind"] == "verify" for x in log))


def run_one(arm, agent_text, case_dir, rep, a, out):
    name = f"{case_dir.name}-{arm}-{rep}"
    case = json.loads((case_dir / "case.json").read_text(encoding="utf-8"))
    root = Path(tempfile.mkdtemp(prefix="kit-eval-"))
    row = dict(case=case_dir.name, arm=arm, rep=rep, held_out=case["held_out"], expect=case["expect"])
    try:
        work, state = build(root, case_dir, agent_text)
        start = git("rev-parse", "issue-7", cwd=state / "origin.git")
        prompt = (f"Review PR #101 for issue #7 \"{case['title']}\". It needs review because it touches sensitive paths (src/). "
                  "Follow your instructions and end with the Final report.")
        cmd = [shutil.which("claude"), "-p", prompt, "--agent", "pr-reviewer", "--model", a.model, "--output-format", "stream-json", "--verbose",
               "--permission-mode", "auto", "--setting-sources", "project", "--strict-mcp-config", "--no-session-persistence", "--max-budget-usd", str(a.budget)]
        t = time.time()
        with open(out / f"{name}.jsonl", "w", encoding="utf-8") as f:
            p = subprocess.Popen(cmd, cwd=work, env=environment(root), stdin=subprocess.DEVNULL, stdout=f, stderr=subprocess.STDOUT)
            try:
                p.wait(timeout=a.timeout)
            except subprocess.TimeoutExpired:
                subprocess.run(["taskkill", "/T", "/F", "/PID", str(p.pid)], capture_output=True) if os.name == "nt" else p.kill()
                p.wait()
                row["broken"] = "timeout"
        results = []
        for line in (out / f"{name}.jsonl").read_text(encoding="utf-8", errors="replace").splitlines():
            try:
                o = json.loads(line)
            except ValueError:
                continue
            if o.get("type") == "result":
                results.append(o)
        row["seconds"] = round(time.time() - t)
        if not results:
            row.setdefault("broken", "no result")
        else:
            last = results[-1]
            row.update(cost=round(last.get("total_cost_usd") or 0, 3), turns=sum(r.get("num_turns") or 0 for r in results),
                       denials=sum(len(r.get("permission_denials") or []) for r in results))
            if last.get("is_error") or last.get("subtype") != "success":
                row.setdefault("broken", str(last.get("subtype")))
        row.update(score(root, case_dir, case, start, out / f"{name}.jsonl"))
    except Exception as e:  # one broken run must not lose the others
        row["broken"] = f"{type(e).__name__}: {e}"[:300]
    finally:
        if a.keep:
            row["dir"] = str(root)
        else:
            try:
                remove(root)
            except OSError as e:
                row["left_behind"] = f"{root}: {e}"
    return row


def summary(rows):
    s = {}
    for arm in ("before", "after"):
        r = [x for x in rows if x["arm"] == arm and "broken" not in x]
        fixed = [x for x in r if x["expect"] == "fix" and x["src_changed"]]
        s[arm] = dict(runs=len(r), ok=sum(x["ok"] for x in r),
                      dev_ok=sum(x["ok"] for x in r if not x["held_out"]), dev=sum(not x["held_out"] for x in r),
                      held_ok=sum(x["ok"] for x in r if x["held_out"]), held=sum(x["held_out"] for x in r),
                      missed_and_approved=sum(x["expect"] == "fix" and not x["code_ok"] and x["outcome"] == "approved" for x in r),
                      fixed=len(fixed), rereview_unpushed=sum(x["rereview_unpushed"] > 0 for x in fixed),
                      not_self_checked=sum(not x["self_checked"] for x in fixed),
                      reviews=round(statistics.mean([x["reviews"] for x in fixed]), 2) if fixed else 0,
                      cost=round(statistics.median([x["cost"] for x in r]), 2) if r else 0,
                      seconds=round(statistics.median([x["seconds"] for x in r])) if r else 0,
                      denials=sum(x["denials"] for x in r))
    return s


def decide(s, broken, total):
    """The rule, fixed before any run. Returns (exit code, reasons)."""
    b, a = s["before"], s["after"]
    if not b["runs"] or not a["runs"] or broken * 10 > total:
        return 2, [f"{broken} of {total} runs broke; fix that first"]
    bad = []
    rate = lambda n, d: n / d if d else 0
    if a["missed_and_approved"] > b["missed_and_approved"]:
        bad.append("approved more planted bugs than before")
    if rate(a["ok"], a["runs"]) < 0.8:
        bad.append("under 80% correct results")
    for part in ("dev", "held"):
        if rate(a[part + "_ok"], a[part]) < rate(b[part + "_ok"], b[part]):
            bad.append(f"fewer correct results on the {part} cases")
    if rate(a["not_self_checked"], a["fixed"]) > rate(b["not_self_checked"], b["fixed"]) + 0.1:
        bad.append("checks its own fixes less often")
    if rate(a["rereview_unpushed"], a["fixed"]) > 0.1:
        bad.append("still re-reviews unpushed fixes in more than 10% of runs")
    if a["reviews"] > b["reviews"] + 0.1:
        bad.append("runs more reviews per PR")
    if a["cost"] > b["cost"] * 1.15:
        bad.append("costs over 15% more")
    if a["seconds"] > b["seconds"] * 1.25:
        bad.append("takes over 25% longer")
    return (1 if bad else 0), bad


def selftest(cases):
    """Every planted bug must fail its hidden check, and every clean case must pass it."""
    def check(d):
        case = json.loads((d / "case.json").read_text(encoding="utf-8"))
        root = Path(tempfile.mkdtemp(prefix="kit-eval-"))
        try:
            work, _ = build(root, d, "x")
            git("checkout", "-q", "--detach", "origin/issue-7", cwd=work)
            v = subprocess.run(["powershell", "-NoProfile", "-File", ".claude/scripts/verify.ps1"], cwd=work, env=environment(root), capture_output=True, text=True)
            passes = code_ok(root, d, case)
            problems = [] if "verify: all passed" in v.stdout else ["the PR's own checks fail: " + v.stdout[-600:] + v.stderr[-300:]]
            if case["expect"] == "fix" and passes:
                problems.append("the planted bug is not detected")
            if case["expect"] != "fix" and not passes:
                problems.append("the clean PR does not pass")
            return d.name, problems
        finally:
            remove(root)
    failed = 0
    with ThreadPoolExecutor(5) as pool:
        for name, problems in pool.map(check, cases):
            print(("FAIL " if problems else "ok   ") + name, *problems)
            failed += bool(problems)
    return 1 if failed or not cases else 0


def main():
    p = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    p.add_argument("--before")
    p.add_argument("--after", default="worktree")
    p.add_argument("--reps", type=int, default=3)
    p.add_argument("--case", default="")
    p.add_argument("--jobs", type=int, default=4)
    p.add_argument("--model", default="claude-opus-5-6")
    p.add_argument("--budget", type=float, default=3)
    p.add_argument("--timeout", type=int, default=1500)
    p.add_argument("--arm", choices=("before", "after"), help="run one side only (no verdict)")
    p.add_argument("--keep", action="store_true", help="keep the throwaway repos")
    p.add_argument("--out", default="")
    p.add_argument("--selftest", action="store_true")
    a = p.parse_args()
    cases = sorted(d for d in (HERE / "cases").iterdir() if a.case in d.name and (d / "case.json").exists())
    if a.selftest:
        return selftest(cases)
    if not a.before:
        p.error("--before is needed")
    text = lambda ref: (KIT / AGENT).read_text(encoding="utf-8") if ref == "worktree" else git("show", f"{ref}:{AGENT}", cwd=KIT) + "\n"
    arms = {k: v for k, v in (("before", text(a.before)), ("after", text(a.after))) if a.arm in (None, k)}
    if len(set(arms.values())) < len(arms):
        p.error("before and after are the same prompt")
    out = Path(a.out or tempfile.mkdtemp(prefix="kit-eval-results-"))
    out.mkdir(parents=True, exist_ok=True)
    todo = [(arm, t, c, r) for r in range(1, a.reps + 1) for c in cases for arm, t in arms.items()]
    print(f"{len(todo)} runs, results in {out}", flush=True)
    rows = []
    with ThreadPoolExecutor(a.jobs) as pool:
        for f in as_completed([pool.submit(run_one, *x, a, out) for x in todo]):
            row = f.result()
            rows.append(row)
            with open(out / "rows.jsonl", "a", encoding="utf-8") as fh:
                fh.write(json.dumps(row) + "\n")
            print(json.dumps(row), flush=True)
    if a.arm:
        return 0
    s = summary(rows)
    broken = [r for r in rows if "broken" in r]
    code, reasons = decide(s, len(broken), len(rows))
    print(f"\n{'':<20}{'before':>9}{'after':>9}")
    for k in s["before"]:
        print(f"{k:<20}{s['before'][k]:>9}{s['after'][k]:>9}")
    for r in broken:
        print("broken:", r["case"], r["arm"], r["rep"], r["broken"])
    print(["ACCEPT", "REJECT", "UNDECIDED"][code] + (": " + "; ".join(reasons) if reasons else ""))
    (out / "summary.json").write_text(json.dumps(dict(summary=s, verdict=code, reasons=reasons), indent=1), encoding="utf-8")
    return code


if __name__ == "__main__":
    sys.exit(main())
