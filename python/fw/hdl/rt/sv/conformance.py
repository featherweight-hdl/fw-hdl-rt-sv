"""Runs fw-hdl-spec conformance scenarios on rt-sv under Verilator.

For each scenario directory (``top.sv``, ``expect.json``, ``meta.json``) it
builds ``fw_elab #(scenario::top)`` with rt-sv's ``fw_hdl_pkg``, runs it with
``+fw_netlist=<path>``, and compares the result with ``expect.json``:

- an expectation with ``objects`` is a full netlist, compared whole after
  canonicalization (:func:`canonical`);
- otherwise only ``diagnostics`` is compared;
- a process scenario's ``trace`` runs the edge loop for its ``edges``
  (``+fw_edges``), and its ``rows``, if any, are compared with the run's
  (``+fw_trace``).

The exit status must be non-zero exactly when an ``FW-E-`` diagnostic is
expected. Scenarios marked ``"static-only": true`` are skipped, as are
scenarios that need a feature rt-sv does not implement yet (``features`` in
``meta.json``, not in :data:`FEATURES`).

Usage::

    python -m fw.hdl.rt.sv.conformance --spec <fw-hdl-spec dir> [--work DIR]
        [-j N] [-k SUBSTR ...]
"""
import argparse
import concurrent.futures
import difflib
import json
import os
import shutil
import subprocess
import sys

from . import sv_dir

# Not fw_elab #(scenario::top): see the Verilator note in fw_elab.sv.
WRAPPER = ("module fw_elab_top;\n"
           "    initial fw_hdl_pkg::__fw_rt::main(scenario::top::create(\"top\", null));\n"
           "endmodule\n")

# With fe-sv's acc packages (fw.hdl.gen.acc: per package, then the
# per-design step), initialized before elaboration: rt-sv's netlist writer
# then gets canonical type and value text from acc.
ACC_PACKAGES = ("fw_hdl_pkg", "fw_hdl_std_pkg", "scenario")
ACC_DESIGN = "scenario_top_acc"
WRAPPER_ACC = ("module fw_elab_top;\n"
               "    initial begin\n"
               "        " + ACC_DESIGN + "::init();\n"
               "        fw_hdl_pkg::__fw_rt::main(scenario::top::create(\"top\", null));\n"
               "    end\n"
               "endmodule\n")


def gen_acc(d, meta, spec_dir, wd):
    """Writes the scenario's acc packages (fe-sv elaborates it statically):
    one per package of ACC_PACKAGES, then the per-design one. Returns
    (paths or None, note)."""
    try:
        from fw.hdl.fe.sv import elaborate
        from fw.hdl.gen.acc import acc_package_name, gen_acc_design, gen_acc_package
    except ImportError as e:
        return None, "no fe-sv (%s)" % e
    paths, skipped = [], []
    try:
        r = elaborate([os.path.join(d, "top.sv")], top="scenario::top",
                      incdirs=[d, os.path.join(os.path.dirname(d), "_lib")],
                      rtl=[os.path.join(d, f) for f in meta.get("rtl", [])], spec=spec_dir)
        if r.rt is None or r.rt.top is None:
            return None, "fe-sv did not elaborate it"
        pkgs = [p for p in ACC_PACKAGES if r.rt.comp.getPackage(p) is not None]
        srcs = []
        for p in pkgs:
            sv, sk = gen_acc_package(r.rt.comp, p)
            srcs.append((acc_package_name(p), sv))
            skipped += sk
        sv, sk = gen_acc_design(r.rt, ACC_DESIGN, pkgs)
        srcs.append((ACC_DESIGN, sv))
        skipped += sk
    except Exception as e:      # an fe-sv limit: compare with type text masked
        return None, "fe-sv: %s" % e
    for n, sv in srcs:
        p = os.path.join(wd, n + ".sv")
        with open(p, "w") as fp:
            fp.write(sv)
        paths.append(p)
    return paths, ("skipped types: " + ", ".join(sorted(set(skipped)))) if skipped else ""


# The optional features of the spec that rt-sv implements (meta.json
# "features"). "domains" arrives with core-domains-plan.md D2, "protocols"
# with protocol-kit-plan.md K2, "processes" with layer2-plan.md P2.3.
FEATURES = {"domains", "protocols", "processes"}

# Process scenarios that need run() or fw_time, which arrive with
# layer2-plan.md P2.4; skipped until then.
PENDING = {}


def canonical(nl) -> str:
    """The canonical text of a netlist: keys sorted, two-space indent."""
    return json.dumps(nl, indent=2, sort_keys=True) + "\n"


def scenarios(conf_dir, filters=()):
    out = []
    for name in sorted(os.listdir(conf_dir)):
        d = os.path.join(conf_dir, name)
        if not os.path.isfile(os.path.join(d, "top.sv")):
            continue
        if filters and not any(f in name for f in filters):
            continue
        meta = {}
        mp = os.path.join(d, "meta.json")
        if os.path.isfile(mp):
            with open(mp) as fp:
                meta = json.load(fp)
        out.append((name, d, meta))
    return out


def _positional(nl):
    """A copy of netlist nl whose protocol params are lists of values: SV
    has a specialization's parameter values but not their names, so rt-sv
    keys them by position."""
    if "protocols" not in nl:
        return nl
    nl = dict(nl)
    nl["protocols"] = {k: dict(v, params=list(v.get("params", {}).values()))
                       for k, v in nl["protocols"].items()}
    return nl


_T = "*"     # masked type text


def _kinds(m):
    """A map keyed by domain kind name, as a sorted list of its values."""
    return sorted(json.dumps(v, sort_keys=True) for v in m.values())


def mask_types(nl):
    """A copy of netlist nl with its type text masked (netlist.md,
    "Type text at run time is informative"): the comparison for a run-time
    implementation that has no static front end's names. Value text is
    kept."""
    nl = json.loads(json.dumps(nl))
    if "top" in nl:
        nl["top"] = _T
    for o in nl.get("objects", []):
        o["type"] = _T
        if "protocol" in o:
            o["protocol"] = _T
        for k in ("assoc", "provides"):
            if k in o:
                o[k] = _kinds(o[k])
        e = o.get("extern")
        if e is not None:
            for p in e.get("domain_pins", {}).values():
                p["kind"] = _T
            for p in e.get("params", {}).values():
                p["type"] = _T
    if "protocols" in nl:
        recs = []
        for r in nl["protocols"].values():
            recs.append(json.dumps({
                "prefix": r.get("prefix"),
                "apis": sorted(a["dir"] for a in r.get("apis", [])),
                "bundles": len(r.get("bundles", [])),
                "converters": sorted(c.get("role", "") for c in r.get("converters", [])),
            }, sort_keys=True))
        nl["protocols"] = sorted(recs)
    return nl


def compare(expect, got, mask=True):
    """Returns a list of difference lines; empty when they match. ``mask``
    masks type text on both sides (a run without a static front end's
    names)."""
    if "objects" in expect:
        if mask:
            a, b = canonical(mask_types(expect)), canonical(mask_types(got))
        else:
            a, b = canonical(_positional(expect)), canonical(_positional(got))
    else:
        a = canonical(expect.get("diagnostics", []))
        b = canonical(got.get("diagnostics", []))
    if a == b:
        return []
    return list(difflib.unified_diff(a.splitlines(), b.splitlines(),
                                     "expect", "rt-sv", lineterm="", n=1))


def run_one(name, d, spec_dir, work, verilator="verilator", plusargs=(), expect=None,
            acc=True, meta=None):
    """Builds and runs one scenario. Returns (status, detail lines).
    ``plusargs`` are passed to the run (``fw_dom_sev=...``); ``expect``
    replaces the scenario's expect.json."""
    wd = os.path.join(work, name)
    if os.path.isdir(wd):
        shutil.rmtree(wd)
    os.makedirs(wd)
    rt = sv_dir()
    ri, note = gen_acc(d, meta or {}, spec_dir, wd) if acc else (None, "")
    with open(os.path.join(wd, "fw_elab_top.sv"), "w") as fp:
        fp.write(WRAPPER_ACC if ri else WRAPPER)
    cmd = [verilator, "--binary", "-Wno-fatal", "-Wno-lint", "-Wno-style",
           "--top-module", "fw_elab_top", "-Mdir", os.path.join(wd, "obj"),
           "-o", "Vfw_elab",
           "-I" + rt, "-I" + os.path.join(spec_dir, "bindings", "sv"),
           "-I" + d,                       # the scenario's own includes
           "-I" + os.path.join(os.path.dirname(d), "_lib"),  # shared test protocols
           "-I" + os.path.join(spec_dir, "std"),
           os.path.join(rt, "fw_hdl_pkg.sv"), os.path.join(rt, "fw_elab.sv"),
           os.path.join(spec_dir, "std", "fw_hdl_std_pkg.sv"),  # fw_rv_if
           os.path.join(d, "top.sv")] + (ri or []) + [os.path.join(wd, "fw_elab_top.sv")]
    with open(os.path.join(wd, "build.log"), "w") as log:
        r = subprocess.run(cmd, stdout=log, stderr=subprocess.STDOUT, cwd=wd)
    if r.returncode != 0:
        return "FAIL", ["build failed: %s" % os.path.join(wd, "build.log")]
    nl_path = os.path.join(wd, "netlist.json")
    if expect is None:
        with open(os.path.join(d, "expect.json")) as fp:
            expect = json.load(fp)
    trace = expect.get("trace")
    tr_path = os.path.join(wd, "trace.json")
    if trace:
        plusargs = list(plusargs) + ["fw_edges=%d" % trace["edges"],
                                     "fw_trace_clock=" + trace["clock"],
                                     "fw_trace=" + tr_path]
        if trace.get("signals"):
            plusargs.append("fw_trace_sigs=" + ",".join(trace["signals"]))
    with open(os.path.join(wd, "run.log"), "w") as log:
        r = subprocess.run([os.path.join(wd, "obj", "Vfw_elab"), "+fw_netlist=" + nl_path]
                           + ["+" + a for a in plusargs],
                           stdout=log, stderr=subprocess.STDOUT, cwd=wd)
    try:
        with open(nl_path) as fp:
            got = json.load(fp)
    except (OSError, ValueError) as e:
        return "FAIL", ["no netlist (%s): %s" % (e, os.path.join(wd, "run.log"))]
    with open(os.path.join(wd, "netlist.canon.json"), "w") as fp:
        fp.write(canonical(got))
    detail = compare(expect, got, mask=ri is None)
    if acc and ri is None and detail:
        detail.append("(type text masked: %s)" % note)
    if trace and "rows" in trace:
        try:
            with open(tr_path) as fp:
                gt = json.load(fp)
        except (OSError, ValueError) as e:
            gt = {"rows": []}
            detail.append("no trace (%s)" % e)
        if gt.get("rows") != trace["rows"]:
            detail.extend(difflib.unified_diff(
                [json.dumps(x) for x in trace["rows"]], [json.dumps(x) for x in gt.get("rows", [])],
                "expect rows", "rt-sv rows", lineterm="", n=1))
    want_err = any(x["id"].startswith("FW-E-") for x in expect.get("diagnostics", []))
    if want_err != (r.returncode != 0):
        detail.append("exit status %d, but errors were %sexpected" % (r.returncode, "" if want_err else "not "))
    return ("PASS" if not detail else "FAIL"), detail


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--spec", required=True, help="the fw-hdl-spec directory")
    ap.add_argument("--work", default="rt-sv-conformance", help="work directory")
    ap.add_argument("-j", "--jobs", type=int, default=os.cpu_count() or 4)
    ap.add_argument("-k", action="append", default=[], help="run scenarios whose name contains this")
    ap.add_argument("--results", help="write a JSON summary here")
    ap.add_argument("--no-acc", action="store_true",
                    help="no fe-sv acc packages: compare with type text masked (value text is then null)")
    args = ap.parse_args(argv)

    work = os.path.abspath(args.work)
    os.makedirs(work, exist_ok=True)
    args.spec = os.path.abspath(args.spec)
    conf = os.path.join(args.spec, "conformance")
    todo, results = [], {}
    for name, d, meta in scenarios(conf, args.k):
        missing = sorted(set(meta.get("features", [])) - FEATURES)
        if meta.get("static-only"):
            results[name] = ("SKIP", ["static-only"])
        elif missing:
            results[name] = ("SKIP", ["needs " + ", ".join(missing)])
        elif name in PENDING:
            results[name] = ("SKIP", ["needs " + PENDING[name]])
        else:
            todo.append((name, d, meta))
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as ex:
        futs = {ex.submit(run_one, n, d, os.path.abspath(args.spec), work,
                          acc=not args.no_acc, meta=m): n for n, d, m in todo}
        for f in concurrent.futures.as_completed(futs):
            results[futs[f]] = f.result()
    nfail = 0
    for name in sorted(results):
        status, detail = results[name]
        print("%-4s %s" % (status, name))
        if status == "FAIL":
            nfail += 1
            for line in detail[:40]:
                print("     " + line)
    counts = {s: sum(1 for v in results.values() if v[0] == s) for s in ("PASS", "FAIL", "SKIP")}
    print("conformance: %(PASS)d passed, %(FAIL)d failed, %(SKIP)d skipped (static-only or a feature not implemented)" % counts)
    if args.results:
        with open(args.results, "w") as fp:
            json.dump({n: {"status": s, "detail": d} for n, (s, d) in results.items()}, fp, indent=2)
    return 1 if nfail else 0


if __name__ == "__main__":
    sys.exit(main())
