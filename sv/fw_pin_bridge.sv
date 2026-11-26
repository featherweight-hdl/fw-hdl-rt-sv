// fw_pin_bridge #(type T, PATH): moves a value between the class signal at
// PATH ("top.in.valid") and a module pin (core-layer2.md §8). No protocol
// knowledge; a testbench generator places one per pin.
//
// - RTL -> class (the signal is an effective input port of the top
//   component): each change of i is written to the signal and the comb
//   blocks settle at once, so a class comb() that reads it updates in the
//   same time step.
// - class -> RTL (any other signal): o follows the signal after each settle,
//   with <=, so RTL flops at a class edge sample its value from before the
//   edge. o also shows an input's value.
//
// - RTL clock -> class clock (PATH names a clock domain): the bridge is the
//   domain's edge driver (processes.md, Edges and The edge). It counts the
//   rises of i to 1 from time 0, whether or not elaboration has ended (a
//   clock that goes 0, X, 1 has one edge); each one after elaboration is an
//   edge of the domain's group, processed in the posedge's active region.
//   RTL flops change class inputs in the NBA region, after the group, and
//   class outputs change with <=, as RTL flop outputs do. The edge loop
//   does not generate a bridged domain. o is unused. The first clock bridge
//   starts the run() tasks; they resume after a group's release.
//
// Elaboration must have run (fw_hdl_pkg::__fw_rt::elaborate) before the
// pins move; the bridge waits for it.
module fw_pin_bridge #(type T = bit, parameter string PATH = "") (
    input  T i,
    output T o
);
    import fw_hdl_pkg::*;

    __fw_rt_obj  ck;        // the clock domain, once elaboration has ended
    int          nedge;     // i's edges from time 0

    always @(posedge i)
        if (i === 1) begin
            nedge++;
            if (ck != null) __fw_rt_kern::pin_edge(ck, nedge);
        end

    initial begin
        __fw_rt_obj s;
        __fw_rt_cell_t #(T) c;
        // PATH "": not placed by a generator (an extra top): nothing to do
        if (PATH != "") begin
            wait (__fw_rt::phase == __FW_P_DONE);
            s = __fw_rt_kern::pin_sig(PATH);
        end
        if (s != null && __fw_rt_kern::is_clock(s)) begin
            __fw_rt_kern::pin_clock(s);
            __fw_rt_kern::pin_start();
            __fw_rt_kern::start_runs();
            ck = s;
        end else if (s != null) begin
            c = __fw_rt_cell_t #(T)::of(s.h);
            __fw_rt_kern::pin_start();
            if (__fw_rt_kern::pin_in(s)) begin
                forever begin
                    c.nxt = i;
                    __fw_rt_kern::pin_write(c);
                    o = c.cur;
                    @(i);
                end
            end else begin
                forever begin
                    o <= c.cur;
                    @(__fw_rt_kern::settled);
                end
            end
        end
    end
endmodule
