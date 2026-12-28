"""Where agent time and tokens go, per project, from the local Claude Code transcripts.

Usage: python tools/audit-logs.py [--days 30] [--project <part of the folder name>] [--json]
                                  [--root ~/.claude/projects]
Read-only and offline. Prints counts and command names, never message text or command arguments.
Transcripts are deleted after cleanupPeriodDays (default 30); set it higher in ~/.claude/settings.json.

Tool hours add up overlapping (parallel) calls. "Unread" is an estimate: a subagent that was still
active more than 60 s after its parent's last reply. Reviewer figures count Skill(code-review) calls
and the git commit/push commands around them in each pr-reviewer transcript.
"""
import argparse, json, os, re, sys, time
from collections import Counter, defaultdict
from concurrent.futures import ProcessPoolExecutor
from datetime import datetime
from pathlib import Path

TOKENS = ("input_tokens", "output_tokens", "cache_read_input_tokens", "cache_creation_input_tokens")


def stamp(s):
    return datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp()


def command_name(cmd):
    """A script name or the kind of command. Never arguments."""
    m = re.search(r"([\w-]+\.ps1)\b", cmd)
    if m:
        return m.group(1)
    m = re.search(r"(?:^|[;&|\n]\s*)(cargo|npm|npx|pnpm|git|gh|python|sleep|claude|node)\b(?:\s+([a-z][a-z-]*))?", cmd)
    if not m:
        return "other"
    return " ".join(x for x in m.groups() if x) if m.group(1) in ("cargo", "npm", "git", "gh") else m.group(1)


def scan(path):
    r = dict(path=path, uses={}, results={}, usage={}, last=None, last_reply=None, events=[], bad=0)
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            try:
                o = json.loads(line)
                t = stamp(o["timestamp"])
            except (ValueError, KeyError, TypeError, AttributeError):
                r["bad"] += not line.strip().startswith("{")
                continue
            r["last"] = t
            m = o.get("message")
            if not isinstance(m, dict):
                continue
            blocks = [b for b in m.get("content") or [] if isinstance(b, dict)] if isinstance(m.get("content"), list) else []
            if o.get("type") == "assistant":
                r["last_reply"] = t
                if m.get("id") and isinstance(m.get("usage"), dict):
                    r["usage"][m["id"]] = {k: m["usage"].get(k) or 0 for k in TOKENS}
                for b in blocks:
                    if b.get("type") != "tool_use" or b["id"] in r["uses"]:
                        continue
                    i = b.get("input") or {}
                    cmd = str(i.get("command", ""))
                    shell = b["name"] in ("Bash", "PowerShell")
                    r["uses"][b["id"]] = (t, b["name"], command_name(cmd) if shell else "", bool(i.get("run_in_background")))
                    if b["name"] == "Skill" and "code-review" in str(i.get("skill", "")):
                        r["events"].append("R")
                    for word, mark in (("commit", "C"), ("push", "P")):
                        if shell and re.search(r"\bgit\b[^\n;|&]*\b" + word + r"\b", cmd):
                            r["events"].append(mark)
            elif o.get("type") == "user":
                for b in blocks:
                    if b.get("type") == "tool_result":
                        r["results"].setdefault(b.get("tool_use_id"), (t, bool(b.get("is_error"))))
    return r


def percentile(values, p):
    values = sorted(values)
    return values[min(len(values) - 1, int(len(values) * p))]


def project_of(path, root):
    name = Path(path).relative_to(root).parts[0]
    return re.sub(r"--claude-worktrees-.*$", "", name)


def summarize(logs):
    by_path = {os.path.normpath(r["path"]): r for r in logs}
    out = dict(logs=len(logs), unparsable=sum(r["bad"] for r in logs), subagents=0, unread=0)
    tokens, scripts, seen, msgs = defaultdict(Counter), defaultdict(list), set(), set()
    errors, tool_seconds, tool_calls = Counter(), 0.0, 0
    rv = Counter()
    for r in logs:
        meta_path = Path(r["path"][: -len(".jsonl")] + ".meta.json")
        role = "main"
        if meta_path.exists():
            meta = json.loads(meta_path.read_text(encoding="utf-8"))
            role = meta.get("agentType", "unknown")
            out["subagents"] += 1
            folder = meta_path.parent
            parent = folder / f"agent-{meta['parentAgentId']}.jsonl" if meta.get("parentAgentId") else Path(str(folder.parent) + ".jsonl")
            p = by_path.get(os.path.normpath(str(parent)))
            if p and p["last_reply"] and r["last"] and r["last"] - p["last_reply"] > 60:
                out["unread"] += 1
        for i, u in r["usage"].items():
            if i not in msgs:
                msgs.add(i)
                tokens[role].update(u)
        for i, (t, name, script, background) in r["uses"].items():
            if i in seen or i not in r["results"]:
                continue
            seen.add(i)
            secs = r["results"][i][0] - t
            tool_seconds += secs
            tool_calls += 1
            if script and not background:
                scripts[script].append(secs)
                errors[script] += r["results"][i][1]
        if role == "pr-reviewer":
            s = "".join(r["events"])
            rv["runs"] += 1
            rv["reviews"] += s.count("R")
            rv["fixed_after_review"] += bool(re.search("R.*C", s))
            rv["rereview_before_push"] += bool(re.search("R.*C+R", s))
            rv["and_again_after_push"] += bool(re.search("R.*C+R+C*P+.*R", s))
    out.update(tool_calls=tool_calls, tool_hours=round(tool_seconds / 3600, 2), reviewer=dict(rv),
               tokens={k: dict(v) for k, v in tokens.items()},
               scripts={k: dict(calls=len(v), hours=round(sum(v) / 3600, 2), p50=round(percentile(v, .5), 1),
                                p95=round(percentile(v, .95), 1), errors=errors[k])
                        for k, v in sorted(scripts.items(), key=lambda x: -sum(x[1]))[:12]})
    return out


def show(name, s):
    print(f"\n== {name}: {s['logs']} logs, {s['subagents']} subagents ({s['unread']} maybe unread), "
          f"{s['tool_hours']} h in {s['tool_calls']} tool calls")
    if s["unparsable"]:
        print(f"   {s['unparsable']} lines could not be read")
    total = sum(t.get("cache_read_input_tokens", 0) for t in s["tokens"].values()) or 1
    for role, t in sorted(s["tokens"].items(), key=lambda x: -x[1].get("cache_read_input_tokens", 0))[:6]:
        print(f"   {role:<18} cache-read {t.get('cache_read_input_tokens', 0) / 1e6:8.1f}M ({t.get('cache_read_input_tokens', 0) / total:4.0%})"
              f"  output {t.get('output_tokens', 0) / 1e6:6.2f}M")
    r = s["reviewer"]
    if r.get("runs"):
        print(f"   reviewer: {r['runs']} runs, {r['reviews'] / r['runs']:.1f} reviews each; re-reviewed before pushing "
              f"{r['rereview_before_push']} of {r['fixed_after_review']} runs with fixes, and again after the push {r['and_again_after_push']}")
    for k, v in s["scripts"].items():
        print(f"   {k:<24} {v['calls']:5} calls {v['hours']:6.2f} h  p50 {v['p50']:6.1f}s  p95 {v['p95']:6.1f}s  errors {v['errors']}")


def main():
    a = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    a.add_argument("--root", default=str(Path.home() / ".claude" / "projects"))
    a.add_argument("--days", type=float, default=30)
    a.add_argument("--project", default="")
    a.add_argument("--json", action="store_true")
    a = a.parse_args()
    root, since = Path(a.root), time.time() - a.days * 86400
    files = [str(f) for f in root.rglob("*.jsonl") if f.stat().st_mtime >= since and "journal" not in f.name
             and a.project.lower() in f.relative_to(root).parts[0].lower() and "-Temp-" not in f.relative_to(root).parts[0]]
    if not files:
        print("audit: no transcripts match")
        return 1
    with ProcessPoolExecutor(min(4, os.cpu_count() or 1)) as pool:
        logs = list(pool.map(scan, files, chunksize=4))
    groups = defaultdict(list)
    for r in logs:
        groups[project_of(r["path"], root)].append(r)
    result = {k: summarize(v) for k, v in sorted(groups.items(), key=lambda x: -len(x[1]))}
    if a.json:
        print(json.dumps(result, indent=1))
    else:
        for k, v in result.items():
            show(k, v)
    return 0


if __name__ == "__main__":
    sys.exit(main())
