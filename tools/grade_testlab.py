#!/usr/bin/env python3
"""Grade a Flow Dictate Test Lab export against the expected outputs.

Usage:
  python3 tools/grade_testlab.py FlowDictate-TestLab-<date>.json [--scripts App/TestLabScripts.json] [--out graded.json]

Each result is graded once per engine output (engineOutputs[].engine: "rules", "apple-fm", later "onboard-llm") and
for the final text. Grades follow the bench convention: Pass / Partial / Fail.
  Pass     same words (case, spacing and end punctuation ignored) and the same layout (paragraphs, list lines),
           or >= 0.95 word similarity with the same layout
  Partial  >= 0.75 word similarity, or every expected content word kept
  Fail     otherwise (e.g. dropped content, wrong correction applied)
"Kept" = share of the expected words present in the output, a quick check for dropped content.
Stephen's own self-grade (grade/note fields) is shown next to the automatic one.
"""
import argparse, difflib, json, re, sys
from collections import defaultdict

def words(s):
    return re.findall(r"[a-z0-9]+(?:'[a-z]+)?", s.lower().replace("\u2019", "'"))

def layout(s):
    s = s.strip()
    paras = len([p for p in re.split(r"\n\s*\n", s) if p.strip()])
    lines = s.splitlines()
    bullets = sum(1 for l in lines if re.match(r"\s*[-•*]\s", l))
    numbered = sum(1 for l in lines if re.match(r"\s*\d+[.)]\s", l))
    return (paras, bullets, numbered)

def grade(output, expected):
    if output is None:
        return "Fail", 0.0, 0.0
    ow, ew = words(output), words(expected)
    sim = difflib.SequenceMatcher(a=ow, b=ew, autojunk=False).ratio() if (ow or ew) else 1.0
    kept = (sum(1 for w in set(ew) if w in set(ow)) / len(set(ew))) if ew else 1.0
    same_layout = layout(output) == layout(expected)
    if (ow == ew and same_layout) or (sim >= 0.95 and same_layout):
        g = "Pass"
    elif sim >= 0.75 or kept >= 0.999:
        g = "Partial"
    else:
        g = "Fail"
    return g, sim, kept

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("export")
    ap.add_argument("--scripts", help="TestLabScripts.json, to grade against the current expected text")
    ap.add_argument("--out", help="write graded JSON here")
    a = ap.parse_args()
    export = json.load(open(a.export))
    expected_by_id = {}
    if a.scripts:
        expected_by_id = {p["id"]: p["expected"] for p in json.load(open(a.scripts))["prompts"]}

    print("App:", export.get("app"), "\nDevice:", export.get("device"), "\nSchema:", export.get("schemaVersion"))
    graded, totals = [], defaultdict(lambda: defaultdict(int))
    by_tag = defaultdict(lambda: defaultdict(int))
    for r in export.get("results", []):
        expected = expected_by_id.get(r["promptId"], r["expected"])
        runs = r.get("engineOutputs") or [{"engine": "rules", "text": r.get("rules")}]
        row = {"promptId": r["promptId"], "attempt": r.get("attempt", 1), "tags": r.get("tags", []),
               "finalEngine": r.get("engine", "apple-fm" if r.get("usedAI") else "rules"),
               "selfGrade": r.get("grade"), "note": r.get("note", ""), "engines": {}}
        for run in runs + [{"engine": "final", "text": r.get("final")}]:
            g, sim, kept = grade(run.get("text"), expected)
            row["engines"][run["engine"]] = {"grade": g, "similarity": round(sim, 3), "kept": round(kept, 3),
                                             "status": run.get("status", ""), "text": run.get("text")}
            totals[run["engine"]][g] += 1
            if run["engine"] == "final":
                for t in r.get("tags", []):
                    by_tag[t][g] += 1
        raw_kept = grade(r.get("raw", ""), expected)[2]
        row["rawKept"] = round(raw_kept, 3)
        graded.append(row)
        f = row["engines"]["final"]
        flag = "  <- speech lost words" if raw_kept < 0.8 else ""
        print(f'{r["promptId"]:<9} #{row["attempt"]} final={f["grade"]:<7} sim={f["similarity"]:.2f} kept={f["kept"]:.2f} '
              f'engine={row["finalEngine"]:<8} self={row["selfGrade"] or "-":<7} rawKept={raw_kept:.2f}{flag}')

    print("\nBy engine:")
    for eng, c in totals.items():
        n = sum(c.values())
        print(f"  {eng:<12} pass {c['Pass']}/{n}  partial {c['Partial']}  fail {c['Fail']}")
    print("\nFinal text by tag:")
    for tag, c in sorted(by_tag.items()):
        print(f"  {tag:<20} pass {c['Pass']}  partial {c['Partial']}  fail {c['Fail']}")
    if a.out:
        json.dump(graded, open(a.out, "w"), indent=2, ensure_ascii=False)
        print("\nWrote", a.out)

if __name__ == "__main__":
    sys.exit(main())
