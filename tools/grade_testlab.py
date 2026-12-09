#!/usr/bin/env python3
"""Grade a Flow Dictate Test Lab export (schemaVersion 1 to 4) against the expected outputs.

  python3 tools/grade_testlab.py export.json [--scripts App/TestLabScripts.json] [--out graded.json] [--md graded.md]

Every result is graded per engine output (engineOutputs[].engine: rules, onboard-llm, apple-fm; from v4 the Test Lab
runs every engine on every recording) and for the final text. A model engine whose text is null fell back to the rules
(its status and detail say why: unavailable, guard reason, timeout); it is graded as the rules text the user would have
got and counted under fallbacks. onboard-llm detail (model, backend, guard, tokensOut, prefill/generate ms) is summarised.
For the box eval's scorer, see tools/testlab_to_eval.py. Grades:
  Pass     same words (numbers/ordinals normalised: "thirty"="30", "12th"="12", "$25"="25 dollars"), same sentence
           breaks (. ? !), same layout (paragraphs, bullet/numbered lines)
  Partial  similar (word similarity >= 0.80) but a word, a sentence break or the layout is off
  Fail     similar < 0.80, or a spoken correction ("no wait", "scratch that", "make that") is still in the text
Each non-pass gets a cause:
  speech   the recognizer lost or misheard words (expected words missing from the raw transcript itself)
  cleanup  the transcript had them but the output dropped, added or kept words wrongly
  format   words are right but sentence breaks or layout differ
"""
import argparse, difflib, json, re, sys
from collections import Counter, defaultdict

ONES = {w: i for i, w in enumerate("zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen".split())}
TENS = {w: 10 * i for i, w in enumerate("x x twenty thirty forty fifty sixty seventy eighty ninety".split()) if w != "x"}
ORD = {"first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7, "eighth": 8, "ninth": 9, "tenth": 10,
       "eleventh": 11, "twelfth": 12, "thirteenth": 13, "fourteenth": 14, "fifteenth": 15, "twentieth": 20, "thirtieth": 30}
FILLERS = {"um", "uh", "er", "ah", "umm", "uhh", "hmm"}
CORRECTION = [r"\bno wait\b", r"\bscratch that\b", r"\bmake that\b", r"\bwait no\b", r"\bstrike that\b", r"\bdelete that\b"]

def tokens(s):
    s = s.lower().replace("\u2019", "'")
    s = re.sub(r"\$\s?(\d[\d,]*(?:\.\d+)?)", r"\1 dollars", s)
    s = re.sub(r"(\d+)(st|nd|rd|th)\b", r"\1", s)
    s = re.sub(r"(\d),(\d)", r"\1\2", s)
    raw = re.findall(r"[a-z0-9]+(?:'[a-z]+)?", s)
    out, i = [], 0
    while i < len(raw):
        w = raw[i]
        if w in TENS and i + 1 < len(raw) and raw[i + 1] in ONES and 0 < ONES[raw[i + 1]] < 10:
            out.append(str(TENS[w] + ONES[raw[i + 1]])); i += 2; continue
        if w in ONES: out.append(str(ONES[w]))
        elif w in TENS: out.append(str(TENS[w]))
        elif w in ORD: out.append(str(ORD[w]) if i + 1 >= len(raw) or True else w)
        elif w in ("dollar", "dollars"): out.append("dollars")
        elif w == "pm" or w == "am": out.append(w)
        else: out.append(w)
        i += 1
    return out

def content_words(s):
    return [w for w in tokens(s) if w not in FILLERS]

def sentence_marks(s):
    """Sequence of sentence terminators, one per sentence."""
    s = re.sub(r"\b(?:[a-z0-9]+\.)+(?:com|org|net|io)\b|[\w.]+@[\w.]+", "x", s)
    return re.findall(r"[.?!]+(?=\s|$)", s.strip() + ("" if re.search(r"[.?!]$", s.strip()) else " ")) or []

def layout(s):
    s = s.strip(); lines = s.splitlines()
    paras = len([p for p in re.split(r"\n\s*\n", s) if p.strip()])
    bullets = sum(1 for l in lines if re.match(r"\s*[-•*]\s", l))
    numbered = sum(1 for l in lines if re.match(r"\s*\d+[.)]\s", l))
    return (paras, bullets, numbered)

def diff_words(out, exp, raw, script=""):
    ow, ew, rw = Counter(content_words(out)), Counter(content_words(exp)), set(content_words(raw))
    sw = set(tokens(script))
    missing = list((ew - ow).elements()); extra = list((ow - ew).elements())
    speech_missing = [w for w in missing if w not in rw]
    cleanup_missing = [w for w in missing if w in rw]
    heard_wrong = [w for w in extra if w in rw and sw and w not in sw]   # in the transcript but never spoken
    kept_unremoved = [w for w in extra if w in rw and (not sw or w in sw)]
    added = [w for w in extra if w not in rw]
    return speech_missing + ["(heard %s)" % w for w in heard_wrong], cleanup_missing, kept_unremoved, added

def grade(output, expected, raw, script=""):
    if output is None:
        return {"grade": "Fail", "sim": 0.0, "cause": ["no output"]}
    ow, ew = content_words(output), content_words(expected)
    sim = difflib.SequenceMatcher(a=ow, b=ew, autojunk=False).ratio() if (ow or ew) else 1.0
    low = output.lower()
    residue = [m for m in CORRECTION if re.search(m, low) and not re.search(m, expected.lower())]
    marks_ok = sentence_marks(output) == sentence_marks(expected)
    layout_ok = layout(output) == layout(expected)
    causes = []
    sm, cm, ku, ad = diff_words(output, expected, raw, script)
    if sm: causes.append("speech: misheard/lost " + ", ".join(sm))
    if cm: causes.append("cleanup: dropped " + ", ".join(cm))
    if ku: causes.append("cleanup: kept " + ", ".join(ku))
    if ad: causes.append("cleanup: added " + ", ".join(ad))
    if residue: causes.append("cleanup: spoken correction left in text")
    if not (sm or cm or ku or ad) and not (marks_ok and layout_ok):
        causes.append("format: " + ("sentence breaks" if not marks_ok else "") + (" layout" if not layout_ok else ""))
    if ow == ew and marks_ok and layout_ok: g = "Pass"
    elif residue or sim < 0.80: g = "Fail"
    else: g = "Partial"
    return {"grade": g, "sim": round(sim, 3), "cause": causes}

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("export"); ap.add_argument("--scripts"); ap.add_argument("--out"); ap.add_argument("--md")
    a = ap.parse_args()
    export = json.load(open(a.export))
    exp_by_id = {}
    if a.scripts:
        exp_by_id = {p["id"]: p["expected"] for p in json.load(open(a.scripts))["prompts"]}
    results = export.get("results", [])
    rows, per_engine, per_cat, per_cat_engine = [], defaultdict(Counter), defaultdict(Counter), defaultdict(lambda: defaultdict(Counter))
    fallbacks, timings, causes_total = Counter(), defaultdict(list), Counter()
    engine_fallbacks, guard_reasons, backends, tok_rates = Counter(), Counter(), Counter(), defaultdict(list)
    wins = Counter()
    for r in results:
        expected = exp_by_id.get(r["promptId"], r["expected"])
        runs = r.get("engineOutputs") or [{"engine": "rules", "text": r.get("rules"), "status": "ok"}]
        cat = r["promptId"].split("-")[0]
        row = {"promptId": r["promptId"], "attempt": r.get("attempt", 1), "category": cat, "tags": r.get("tags", []),
               "script": r["script"], "raw": r["raw"], "expected": expected, "final": r["final"],
               "finalEngine": r.get("engine", "apple-fm" if r.get("usedAI") else "rules"),
               "selfGrade": r.get("grade"), "note": r.get("note", ""), "aiStatus": r.get("aiStatus", ""),
               "speechSeconds": r.get("speechSeconds"), "cleanupSeconds": r.get("cleanupSeconds"),
               "style": r.get("style"), "engines": {}}
        raw_g = grade(r.get("raw", ""), expected, r.get("raw", ""))
        row["rawVsExpectedSim"] = raw_g["sim"]
        for run in runs + [{"engine": "final", "text": r.get("final"), "status": r.get("aiStatus", "")}]:
            fell_back = run["engine"] not in ("rules", "final") and run.get("text") is None
            res = grade(run.get("text") if not fell_back else (r.get("rules") or None), expected, r.get("raw", ""), r["script"])
            res.update({"status": run.get("status", ""), "text": run.get("text"), "seconds": run.get("seconds"),
                        "fallback": fell_back, "detail": run.get("detail")})
            d = run.get("detail") or {}
            if fell_back: engine_fallbacks[run["engine"]] += 1
            if d.get("guard") and d["guard"] != "ok":
                for g in d["guard"].split("; "): guard_reasons[run["engine"] + ": " + g.split(":")[0]] += 1
            if d.get("backend"): backends[run["engine"] + " " + d["backend"]] += 1
            if d.get("tokensOut") and d.get("generateMs") and int(d["generateMs"]) > 0:
                tok_rates[run["engine"] + " " + d.get("backend", "?")].append(int(d["tokensOut"]) * 1000 / int(d["generateMs"]))
            row["engines"][run["engine"]] = res
            per_engine[run["engine"]][res["grade"]] += 1
            per_cat_engine[cat][run["engine"]][res["grade"]] += 1
            if run["engine"] == "final":
                per_cat[cat][res["grade"]] += 1
                for c in res["cause"]: causes_total[c.split(":")[0] + ":" + c.split(":")[1].split()[0]] += 1
            if run["engine"] not in ("rules", "final") and run.get("seconds") is not None:
                timings[run["engine"]].append(run["seconds"])
            if fell_back:
                fallbacks[run["engine"] + ": " + run.get("status", "?")[:90]] += 1
        row["cause"] = row["engines"]["final"]["cause"]
        engines_here = {k: v for k, v in row["engines"].items() if k != "final"}
        if engines_here:
            best = max(v["sim"] for v in engines_here.values())
            for k, v in engines_here.items():
                if v["sim"] == best: wins[k] += 1
        rows.append(row)
    n = len(results)
    ai_used = sum(1 for r in results if r.get("engine", "") not in ("rules",))
    summary = {
        "app": export.get("app"), "device": export.get("device"), "schemaVersion": export.get("schemaVersion"),
        "settings": export.get("settings") or {k: export.get(k) for k in ("appleAutoPunctuation", "boostQuietSpeech") if k in export},
        "recordings": n, "aiUsed": ai_used, "aiFallbacks": n - ai_used, "fallbackReasons": dict(fallbacks),
        "byEngine": {k: dict(v) for k, v in per_engine.items()},
        "engineFallbacks": dict(engine_fallbacks), "guardRejections": dict(guard_reasons), "backends": dict(backends),
        "tokensPerSecond": {k: round(sum(v) / len(v), 1) for k, v in tok_rates.items()},
        "bestOrTiedOnCase": dict(wins),
        "byCategory": {c: dict(v) for c, v in per_cat.items()},
        "byCategoryEngine": {c: {e: dict(v) for e, v in d.items()} for c, d in per_cat_engine.items()},
        "causes": dict(causes_total.most_common()),
        "timingsSeconds": {k: {"mean": round(sum(v) / len(v), 2), "max": round(max(v), 2)} for k, v in timings.items()},
        "meanSpeechSeconds": round(sum(r.get("speechSeconds", 0) for r in results) / max(n, 1), 1),
        "selfGrades": dict(Counter(r.get("grade") or "none" for r in results)),
    }
    out = {"summary": summary, "cases": rows}
    if a.out: json.dump(out, open(a.out, "w"), indent=2, ensure_ascii=False)
    md = render_md(summary, rows)
    if a.md: open(a.md, "w").write(md)
    print(md)

def fmt(c): return f"pass {c.get('Pass',0)} / partial {c.get('Partial',0)} / fail {c.get('Fail',0)}"

def render_md(s, rows):
    L = ["# Test Lab scorecard", "", f"App {s['app']}", f"Device {s['device']}", "",
         f"{s['recordings']} recordings. AI engine produced the final text on {s['aiUsed']}, fell back to rules on {s['aiFallbacks']}."]
    if s["settings"]: L.append(f"Settings: {s['settings']}")
    L += ["", "## By engine (pass / partial / fail)"]
    for e, c in s["byEngine"].items(): L.append(f"- **{e}**: {fmt(c)}")
    L += ["", "## Engine head-to-head", f"- best or tied best (word similarity) per recording: {s['bestOrTiedOnCase']}",
          f"- fell back to rules: {s['engineFallbacks'] or 'none'}", f"- guard rejections: {s['guardRejections'] or 'none'}",
          f"- backends: {s['backends'] or '-'}", f"- tokens/s: {s['tokensPerSecond'] or '-'}"]
    L += ["", "## By category, final text"]
    for c, v in sorted(s["byCategory"].items()): L.append(f"- {c}: {fmt(v)}")
    L += ["", "## By category and engine"]
    for c, d in sorted(s["byCategoryEngine"].items()):
        L.append(f"- {c}: " + "; ".join(f"{e} {fmt(v)}" for e, v in d.items() if e != "final"))
    L += ["", "## Failure causes (final text)"] + [f"- {k}: {v}" for k, v in s["causes"].items()]
    L += ["", "## AI fallbacks", *([f"- {k}: {v}" for k, v in s["fallbackReasons"].items()] or ["- none"])]
    L += ["", "## Timings", f"- mean speech {s['meanSpeechSeconds']} s"] + [f"- {k}: mean {v['mean']} s, max {v['max']} s" for k, v in s["timingsSeconds"].items()]
    L += ["", f"Self-grades: {s['selfGrades']}", "", "## Cases"]
    for r in rows:
        f = r["engines"]["final"]
        eng = ", ".join(f"{k}={v['grade']}" for k, v in r["engines"].items() if k != "final")
        L += ["", f"### {r['promptId']} #{r['attempt']} — final **{f['grade']}** ({eng}); self: {r['selfGrade'] or '-'}",
              f"- said: {r['script']}", f"- heard: {r['raw']}", f"- output: {r['final']!r}", f"- expected: {r['expected']!r}"]
        if r["cause"]: L.append("- cause: " + "; ".join(r["cause"]))
        if r["note"]: L.append(f"- Stephen's note: {r['note']}")
        texts = {k: v.get("text") for k, v in r["engines"].items() if k not in ("final",)}
        if len(set(t for t in texts.values() if t)) > 1:
            for k, v in r["engines"].items():
                if k == "final": continue
                L.append(f"- {k} ({v['grade']}, {v.get('seconds') or 0:.1f} s): " + (repr(v["text"]) if v.get("text") is not None else "fell back: " + v.get("status", "")))
        else:
            for k, v in r["engines"].items():
                if v.get("fallback"): L.append(f"- {k} fell back: {v.get('status', '')}")
    return "\n".join(L)

if __name__ == "__main__":
    sys.exit(main())
