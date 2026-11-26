"""acc in rt-sv (fw-hdl-spec fw_acc.svh, netlist.md "Type text at run time is
informative"): elaboration keeps typed values and never calls acc; the
netlist writer gets canonical names and value text from fe-sv's generated
acc packages, or display text and null without them."""
import json
import os
import re
import shutil

import pytest

from fw.hdl.rt.sv import conformance as conf
from fw.hdl.rt.sv import sv_dir

# What reaches acc: the API's classes and rt-sv's bridges to them.
ACC_CALL = re.compile(r"\b(fw_acc\w*|__fw_rt_acc\w*)\s*(::|#)")
# The only files that may: acc's bodies and the netlist writer (reporting).
REPORTING = {"fw_rt_acc.svh", "fw_rt_netlist.svh"}


def _spec():
    p = os.environ.get("FW_HDL_SPEC")
    if not p and os.environ.get("IVPM_PACKAGES"):
        p = os.path.join(os.environ["IVPM_PACKAGES"], "fw-hdl-spec")
    return p if p and os.path.isdir(p) else None


def test_acc_only_in_reporting():
    """Guard: no acc call outside acc's bodies and the netlist writer, so
    the elaboration path never reaches acc."""
    bad = []
    for n in sorted(os.listdir(sv_dir())):
        if not n.endswith((".sv", ".svh")) or n in REPORTING:
            continue
        with open(os.path.join(sv_dir(), n)) as fp:
            for i, line in enumerate(fp, 1):
                code = line.split("//", 1)[0]
                if ACC_CALL.search(code):
                    bad.append(f"{n}:{i}: {line.strip()}")
    assert not bad, "acc used outside reporting:\n" + "\n".join(bad)


def test_mask_types_keeps_values():
    nl = {"top": "top", "objects": [
        {"path": "top", "kind": "component", "type": "top", "params": {"n": 1}, "param_src": {},
         "assoc": {"fw_clock_kind": {"": "top.clk"}}}],
        "protocols": {"p#(8)": {"family": "p", "params": {"W": 8}, "prefix": "p",
                                "apis": [{"dir": "req", "type": "a#(8)"}], "bundles": ["b#(8)"],
                                "converters": [{"type": "x#(8)", "from": "p#(8)", "to": "p#(8)",
                                                "role": "initiator"}]}}}
    other = json.loads(json.dumps(nl).replace("p#(8)", "p#(byte)"))
    other["top"] = "TOP"
    other["objects"][0]["type"] = "something_else"
    assert conf.compare(nl, other) == []                 # type text only: masked
    other["objects"][0]["params"] = {"n": 2}
    assert conf.compare(nl, other) != []                 # value text: compared
    assert conf.compare(nl, other, mask=False) != []


@pytest.mark.skipif(_spec() is None or shutil.which("verilator") is None,
                    reason="needs fw-hdl-spec and verilator")
@pytest.mark.parametrize("name", ["ctor_choice", "dom_pin_out", "extern_map"])
def test_acc_unmasked(tmp_path, name):
    spec = _spec()
    d = os.path.join(spec, "conformance", name)
    with open(os.path.join(d, "meta.json")) as fp:
        meta = json.load(fp)
    status, detail = conf.run_one(name, d, spec, str(tmp_path), meta=meta)
    assert status == "PASS", "\n".join(detail)
    assert os.path.isfile(os.path.join(tmp_path, name, conf.ACC_DESIGN + ".sv"))


@pytest.mark.skipif(_spec() is None or shutil.which("verilator") is None,
                    reason="needs fw-hdl-spec and verilator")
def test_no_acc_elaborates_the_same(tmp_path):
    """Without accessors elaboration is the same: the structure and the
    diagnostics match; only names and values lose their text."""
    spec = _spec()
    name = "ctor_choice"
    d = os.path.join(spec, "conformance", name)
    with open(os.path.join(d, "expect.json")) as fp:
        expect = json.load(fp)
    for o in expect["objects"]:                 # no accessor: params text is null
        if o.get("params"):
            o["params"], o["param_src"] = None, {}
    status, detail = conf.run_one(name, d, spec, str(tmp_path), acc=False, expect=expect)
    assert status == "PASS", "\n".join(detail)
