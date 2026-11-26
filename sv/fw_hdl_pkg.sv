// fw_hdl_pkg.sv: rt-sv's fw_hdl_pkg, the reference SV runtime of fw-hdl
// layer 1 (elaboration only).
//
// The spec's declarations (fw-hdl-spec bindings/sv/fw_hdl_api.svh), included
// unchanged, plus rt-sv's classes and its bodies for every extern method.
// Compile with this directory before the spec's bindings/sv on the include
// path, so `include "fw_hdl_macros.svh" finds rt-sv's macros.

//
// acc (the spec's fw_acc.svh, part of the API) is optional: elaboration
// keeps typed values only and never calls it; only the netlist writer
// (fw_rt_netlist.svh) does, through rt-sv's acc bodies (fw_rt_acc.svh).

`timescale 1ns/1ps
`include "fw_hdl_macros.svh"

package fw_hdl_pkg;
    `include "fw_hdl_api.svh"       // the spec's, unchanged
    `include "fw_rt_util.svh"
    `include "fw_rt.svh"
    `include "fw_rt_dom.svh"
    `include "fw_rt_proto.svh"
    `include "fw_rt_val.svh"
    `include "fw_rt_proc.svh"
    `include "fw_rt_kern.svh"
    `include "fw_rt_xing.svh"
    `include "fw_rt_bodies.svh"
    `include "fw_rt_domain.svh"
    `include "fw_rt_protocol.svh"
    `include "fw_rt_acc.svh"        // acc bodies: reporting only
    `include "fw_rt_netlist.svh"    // the netlist writer: reporting only
endpackage
