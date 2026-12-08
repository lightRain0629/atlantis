#!/usr/bin/env python3
"""Scores capture-eval JSON lines against Eval/cases.json.

usage: score.py CONTEXT.json RESULTS.jsonl [CASES.json]

A case is "core" right when the first operation's kind, amount, currency and
account(s) match (or, for a question case, a question came back with no
operations). It is "full" right when the category, counterparty and rate also match.
"""
import datetime, json, os, sys
from collections import defaultdict

ctx = json.load(open(sys.argv[1]))
results = [json.loads(l) for l in open(sys.argv[2]) if l.strip().startswith("{")]
cases_path = sys.argv[3] if len(sys.argv) > 3 else os.path.join(os.path.dirname(__file__), "cases.json")
cases = {c["text"]: c for c in json.load(open(cases_path))}
acct = {a["id"]: a["name"] for a in ctx["accounts"]}
cat = {c["id"]: c["name"] for c in ctx["categories"]}
aliases = {}
for p in ctx.get("counterparties") or []:
    for n in [p["name"], *(p.get("aliases") or [])]:
        aliases[n.lower()] = p["name"]


CYRILLIC = dict(zip("абвгдеёжзийклмнопрстуфхцчшщыэюя",
                    ["a", "b", "v", "g", "d", "e", "e", "zh", "z", "i", "y", "k", "l", "m", "n", "o", "p", "r", "s", "t",
                     "u", "f", "h", "ts", "ch", "sh", "sch", "y", "e", "yu", "ya"]))


def latin(name):
    """Батыр and Batyr are the same person for scoring."""
    return "".join(CYRILLIC.get(ch, ch) for ch in name.lower() if ch not in "ъь").strip()


def judge(exp, ops, questions):
    if exp.get("question"):
        ok = not ops and bool(questions)
        return ok, ok, "question" if ok else f"{len(ops)} ops, {len(questions)} questions"
    if not ops:
        ok = bool(exp.get("or_question")) and bool(questions)
        return ok, ok, "question (accepted)" if ok else "no operation"
    op = ops[0]
    misses = []
    if op.get("kind") != exp["kind"]: misses.append(f"kind={op.get('kind')}")
    if float(op.get("amount") or 0) != float(exp["amount"]): misses.append(f"amount={op.get('amount')}")
    if op.get("currency") != exp["currency"]: misses.append(f"currency={op.get('currency')}")
    if acct.get(op.get("account_id")) != exp["account"]: misses.append(f"account={acct.get(op.get('account_id'))}")
    if "to_account" in exp and acct.get(op.get("to_account_id")) != exp["to_account"]:
        misses.append(f"to_account={acct.get(op.get('to_account_id'))}")
    core = not misses
    if "category" in exp and cat.get(op.get("category_id")) != exp["category"]:
        misses.append(f"category={cat.get(op.get('category_id'))}")
    if "counterparty" in exp:
        name = ((op.get("counterparty") or {}).get("name") or "")
        if latin(aliases.get(name.lower(), name)) != latin(exp["counterparty"]):
            misses.append(f"counterparty={name}")
    if "rate" in exp and float(op.get("rate") or 0) != float(exp["rate"]):
        misses.append(f"rate={op.get('rate')}")
    if "date" in exp:
        want = (datetime.date.fromisoformat(ctx["today"]) - datetime.timedelta(days=1)).isoformat()
        if op.get("date") != want: misses.append(f"date={op.get('date')}")
    count = exp.get("count", 1)
    if len(ops) != count: misses.append(f"{len(ops)} ops (want {count})")
    return core, not misses, "ok" if not misses else ", ".join(misses)


by_lang = defaultdict(lambda: [0, 0, 0])
load = next((r for r in results if r.get("event") == "load"), {})
done = next((r for r in results if r.get("event") == "done"), {})
rows = [r for r in results if r.get("event") == "case"]
print(f"model {load.get('model')}  load {load.get('load_ms', 0):.0f} ms  weights {load.get('weights_mb', 0):.0f} MB  "
      f"footprint after load {load.get('footprint_after_load_mb', 0):.0f} MB  peak {done.get('peak_footprint_mb', 0):.0f} MB")
for r in rows:
    exp = cases[r["text"]]["expect"]
    if "error" in r:
        core, full, why = False, False, r["error"]
    else:
        core, full, why = judge(exp, r.get("operations") or [], r.get("questions") or [])
    s = by_lang[(cases[r["text"]].get("set", "base"), r["lang"])]
    s[0] += 1; s[1] += core; s[2] += full
    timing = f"{r.get('total_ms', 0):6.0f} ms (prompt {r.get('prompt_tokens', 0)} tok/{r.get('prompt_ms', 0):.0f} ms, gen {r.get('generated_tokens', 0)} tok {r.get('generate_tps', 0):.1f} t/s)"
    print(f"{'✓' if full else ('~' if core else '✗')} [{r['lang']}] {r['text'][:48]:48} {timing}  {why}")
tot = [sum(v[i] for v in by_lang.values()) for i in range(3)]
print("  ".join(f"{k[0]}/{k[1]}: core {v[1]}/{v[0]} full {v[2]}/{v[0]}" for k, v in sorted(by_lang.items())) +
      f"  | all: core {tot[1]}/{tot[0]} full {tot[2]}/{tot[0]}")
warm = [r for r in rows if r.get("reused_tokens")]
if warm:
    avg = lambda k: sum(r.get(k, 0) for r in warm) / len(warm)
    print(f"warm parse (prefix cached): avg {avg('total_ms'):.0f} ms, generation {avg('generate_tps'):.1f} tok/s; "
          f"first (cold prompt) {rows[0].get('total_ms', 0):.0f} ms, prompt {rows[0].get('prompt_tps', 0):.0f} tok/s")
