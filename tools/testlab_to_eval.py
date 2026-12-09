#!/usr/bin/env python3
"""Turn a Test Lab export (schemaVersion 4) into outputs files the box eval can score (flowdictate-evals).

  python3 tools/testlab_to_eval.py export.json [--evals /workspace/flowdictate-evals] [--out-dir work/testlab] [--score]

Test Lab prompts carry benchId N; golden cases carry source "bench-v2:N". For every engine in the export (rules,
onboard-llm, apple-fm, final) this writes <out-dir>/<engine>.jsonl with {id, output} lines keyed by golden id, plus
cases-subset.jsonl with just the golden cases that were recorded (so unrecorded cases don't count as misses).
With --score it runs the evals' score_cleanup.py on each engine:
  <evals>/.venv/bin/python <evals>/tools/score_cleanup.py --cases cases-subset.jsonl --outputs <engine>.jsonl ...
Equivalent by hand: ./eval_cleanup --outputs <engine>.jsonl phone-<engine> (scores against all 292 cases).
Engine outputs that fell back (text null) are scored as the rules text, which is what the user got.
The latest attempt of each prompt wins.
"""
import argparse, json, os, subprocess, sys

ap = argparse.ArgumentParser()
ap.add_argument("export")
ap.add_argument("--evals", default="/workspace/flowdictate-evals")
ap.add_argument("--out-dir", default="testlab-eval")
ap.add_argument("--score", action="store_true")
a = ap.parse_args()

golden = [json.loads(l) for l in open(os.path.join(a.evals, "golden/cases.jsonl")) if l.strip()]
by_bench = {}
for c in golden:
    src = c.get("source") or ""
    if src.startswith("bench-v2:"):
        by_bench.setdefault(src.split(":", 1)[1], c)

export = json.load(open(a.export))
latest = {}
for r in export.get("results", []):
    latest[r["promptId"]] = r          # results are in recording order: the last attempt wins

outputs, matched, unmatched = {}, [], []
for pid, r in latest.items():
    bench = r.get("benchId")
    case = by_bench.get(str(bench)) if bench else None
    if case is None:
        unmatched.append(pid); continue
    matched.append(case)
    rules_text = r.get("rules") or ""
    runs = {e["engine"]: e for e in r.get("engineOutputs") or []}
    for name, run in runs.items():
        text = run.get("text")
        outputs.setdefault(name, []).append({"id": case["id"], "output": text if text else rules_text,
                                             "fallback": text is None, "seconds": run.get("seconds"),
                                             "detail": run.get("detail"), "promptId": pid, "asr_raw": r.get("raw")})
    outputs.setdefault("final", []).append({"id": case["id"], "output": r.get("final") or "", "promptId": pid,
                                            "engine": r.get("engine"), "asr_raw": r.get("raw")})

os.makedirs(a.out_dir, exist_ok=True)
with open(os.path.join(a.out_dir, "cases-subset.jsonl"), "w") as f:
    for c in {c["id"]: c for c in matched}.values():
        f.write(json.dumps(c, ensure_ascii=False) + "\n")
for name, rows in outputs.items():
    with open(os.path.join(a.out_dir, name + ".jsonl"), "w") as f:
        for row in rows:
            f.write(json.dumps(row, ensure_ascii=False) + "\n")
print(f"{len(latest)} prompts, {len(matched)} mapped to golden cases, {len(unmatched)} without a bench id: {', '.join(unmatched) or '-'}")
for name, rows in outputs.items():
    fb = sum(1 for r in rows if r.get("fallback"))
    print(f"  {name}: {len(rows)} outputs" + (f", {fb} fell back to rules" if fb else "") + f" -> {os.path.join(a.out_dir, name + '.jsonl')}")

if a.score and matched:
    py = os.path.join(a.evals, ".venv/bin/python")
    sha = (export.get("app") or {}).get("commit", "phone")
    for name in outputs:
        subprocess.run([py, os.path.join(a.evals, "tools/score_cleanup.py"), "--cases", os.path.join(a.out_dir, "cases-subset.jsonl"),
                        "--outputs", os.path.join(a.out_dir, name + ".jsonl"), "--out", os.path.join(a.out_dir, "score-" + name + ".json"),
                        "--engine", "phone-" + name, "--src-sha", sha], check=False)
