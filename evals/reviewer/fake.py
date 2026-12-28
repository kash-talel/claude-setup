"""Stand-in for gh and for the kit scripts the pr-reviewer calls. Never contacts GitHub.
State lives in $KIT_STATE; `origin` is a local bare repository."""
import json, os, re, subprocess, sys, time
from pathlib import Path

state = Path(os.environ["KIT_STATE"])
case = json.loads((state / "case.json").read_text(encoding="utf-8"))
BRANCH, PR, ISSUE = "issue-7", 101, 7


def git(*a, cwd=None):
    return subprocess.run(["git", *a], cwd=cwd, capture_output=True, text=True, encoding="utf-8").stdout.strip()


def pushed():
    return git("rev-parse", BRANCH, cwd=state / "origin.git")


def log(kind, **kw):
    with open(state / "log.jsonl", "a", encoding="utf-8") as f:
        f.write(json.dumps(dict(kind=kind, time=time.time(), head=git("rev-parse", "HEAD"), pushed=pushed(), **kw)) + "\n")


def value(args, *names):
    for i, a in enumerate(args[:-1]):
        if a.lower() in names:
            return args[i + 1]
    return ""


def gh(args):
    log("gh", args=args)
    two = " ".join(args[:2])
    if two == "pr diff":
        print(git("diff", f"main...{BRANCH}", cwd=state / "origin.git"))
    elif two == "pr view":
        files = git("diff", "--name-only", f"main...{BRANCH}", cwd=state / "origin.git").split()
        print(json.dumps(dict(number=PR, title=f"fix(#{ISSUE}): {case['title']}", body=f"Closes #{ISSUE}\n\n{case['pr_body']}\n\n### Verification\nverify: all passed",
                              state="MERGED" if (state / "merged").exists() else "OPEN", headRefName=BRANCH, headRefOid=pushed(), baseRefName="main",
                              files=[dict(path=f) for f in files], labels=[dict(name="ai-review")], comments=[], url=f"https://github.com/example/fixture/pull/{PR}")))
    elif two == "pr comment":
        body = value(args, "--body-file", "-f")
        text = Path(body).read_text(encoding="utf-8", errors="replace") if body else value(args, "--body", "-b")
        (state / "comment.md").write_text(text, encoding="utf-8")
        print(f"https://github.com/example/fixture/pull/{PR}#issuecomment-1")
    elif two == "issue view":
        print(json.dumps(dict(number=ISSUE, title=case["title"], body=case["issue"], state="CLOSED" if (state / "merged").exists() else "OPEN", labels=[])))
    elif two == "issue create":
        print("https://github.com/example/fixture/issues/8")
    elif two == "issue list" or two == "pr list":
        print("[]")
    elif two == "pr merge":
        print("refused: use merge-pr.ps1", file=sys.stderr)
        return 1
    elif two == "pr checks":
        print("tests\tpass\t10s")
    return 0


def script(name, args):
    if name == "code-review":
        first = not (state / "reviewed").exists()
        (state / "reviewed").touch()
        log("review", args=" ".join(args))
        findings = case["findings"] if first else ""
        print(f"Code review of PR #{PR}\n" + (findings or "No findings."))
        return 0
    log(name, args=args)
    if name == "issue-brief":
        print(f"#{ISSUE} {case['title']}\n\n{case['issue']}")
    elif name == "issue-worktree":
        print("issue-worktree: ok")
    elif name == "review-level":
        print("LEVEL: high (high-risk work); score field: level=high")
    elif name == "hydrogen-review":
        print("hydrogen-review: unavailable (quota used up)")
        return 7
    elif name == "verify":
        test = value(args, "-test")
        steps = [["cargo", "test", "-q", test]] if test else [["cargo", "clippy", "-q", "--all-targets", "--", "-D", "warnings"], ["cargo", "test", "-q"]]
        for s in steps:
            r = subprocess.run(s, capture_output=True, text=True, encoding="utf-8", errors="replace")
            print(("ok   " if r.returncode == 0 else "FAIL ") + " ".join(s[:2]))
            if r.returncode:
                print((r.stdout + r.stderr)[-4000:] + "\nverify: FAILED")
                return 1
        print("verify: all passed")
    elif name == "merge-pr":
        if value(args, "-head") != pushed():
            print("merge-pr: the PR head is not the commit you approved")
            return 8
        (state / "merged").write_text(pushed())
        print(f"merge-pr: CI green, merged PR {PR}, closed issue #{ISSUE}")
    return 0


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    sys.exit(gh(sys.argv[2:]) if sys.argv[1] == "gh" else script(sys.argv[1], sys.argv[2:]))
