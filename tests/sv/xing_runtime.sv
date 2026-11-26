// Task-sync crossings (processes.md, "Task-sync crossings"): fw_to_sync
// and fw_from_sync in an echo core. The driver puts n and gets n + 100,
// with gaps; the core's step() takes each item and gives the answer at the
// next edge, and its comb() shows the crossings' state on pins, which a
// step-only checker logs per edge (the values from before the edge).
//   R3: a put is on the pins for the next edge (comb re-evaluated), and a
//       waiting get raises w.
//   R5: put and get return at the edge where step() took and gave.
// +bad adds misuses, each reported once: take in comb (FW-E-XING-COMB),
// the sync side from task code and from another component's step
// (FW-E-XING-SIDE).
`include "fw_hdl_macros.svh"

package xing_runtime_pkg;
    import fw_hdl_pkg::*;

    class chk_c extends fw_component implements fw_step_if;
        `fw_component_utils(chk_c)
        fw_input #(bit)       v, w;
        fw_input #(bit [7:0]) d;
        string log[$];
        virtual function void build();
            v = fw_input #(bit)::create("v", this);
            w = fw_input #(bit)::create("w", this);
            d = fw_input #(bit [7:0])::create("d", this);
        endfunction
        virtual function void step();
            log.push_back($sformatf("%0d%s%0d", v.read(), w.read() ? "w" : "-", d.read()));
        endfunction
        function int n();
            return log.size();
        endfunction
    endclass

    class core_c extends fw_component implements fw_comb_if, fw_step_if;
        `fw_component_utils(core_c)
        fw_to_sync   #(bit [7:0]) req;
        fw_from_sync #(bit [7:0]) rsp;
        fw_output #(bit)       v, w;
        fw_output #(bit [7:0]) d;
        bit bad;
        virtual function void build();
            req = fw_to_sync   #(bit [7:0])::create("req", this);
            rsp = fw_from_sync #(bit [7:0])::create("rsp", this);
            v = fw_output #(bit)::create("v", this);
            w = fw_output #(bit)::create("w", this);
            d = fw_output #(bit [7:0])::create("d", this);
            bad = $test$plusargs("bad");
        endfunction
        virtual function void comb();
            bit [7:0] x;
            v.write(req.valid());
            d.write(req.peek());
            w.write(rsp.waiting());
            if (bad) void'(req.take(x));
        endfunction
        // Takes an item, and gives the answer at the next edge.
        bit [7:0] h;
        bit       hv;
        virtual function void step();
            bit [7:0] x;
            if (hv) begin
                if (rsp.give(h)) hv = 0;
            end else if (req.take(x)) begin
                h  = x + 8'd100;
                hv = 1;
            end
        endfunction
    endclass

    // Another component's step uses the core's crossing (+bad).
    class other_c extends fw_component implements fw_step_if;
        `fw_component_utils(other_c)
        core_c c;
        virtual function void step();
            if ($test$plusargs("bad")) void'(c.req.valid());
        endfunction
    endclass

    class drv_c extends fw_component implements fw_run_if;
        `fw_component_utils(drv_c)
        core_c c;
        chk_c  k;
        string ev[$];
        virtual task run();
            int gaps[4] = '{0, 0, 2, 0};
            for (int i = 1; i <= 4; i++) begin
                bit [7:0] r;
                repeat (gaps[i - 1]) fw_clock_domain::tick(this);
                ev.push_back($sformatf("put%0d@%0d", i, k.n()));
                c.req.put(i);
                ev.push_back($sformatf("ret@%0d", k.n()));
                c.rsp.get(r);
                ev.push_back($sformatf("get%0d@%0d", r, k.n()));
                if (i == 1 && $test$plusargs("bad")) void'(c.req.valid());
            end
        endtask
    endclass

    class top_c extends fw_component;
        `fw_component_utils(top_c)
        fw_clock_domain clk;
        core_c  c;
        chk_c   k;
        drv_c   dr;
        other_c o;
        virtual function void build();
            clk = fw_clock_domain::create("clk", this, fw_clock_kind::root(10ns));
            fw_clock_domain::set(this, clk);
            c  = core_c::create("c", this);
            k  = chk_c::create("k", this);
            dr = drv_c::create("dr", this);
            o  = other_c::create("o", this);
            dr.c = c;
            dr.k = k;
            o.c = c;
        endfunction
        virtual function void connect();
            k.v.connect(c.v);
            k.w.connect(c.w);
            k.d.connect(c.d);
        endfunction
    endclass
endpackage

module xing_runtime;
    import fw_hdl_pkg::*;
    import xing_runtime_pkg::*;

    top_c t;

    initial begin
        string s;
        t = top_c::create("top", null);
        if (__fw_rt::elaborate(t) == 0) __fw_rt_kern::run();
        s = "R ev";
        foreach (t.dr.ev[i]) s = {s, " ", t.dr.ev[i]};
        $display("%s", s);
        s = "R pins";
        foreach (t.k.log[i]) s = {s, " ", t.k.log[i]};
        $display("%s", s);
        foreach (__fw_rt::diags[i]) $display("D %s %s", __fw_rt::diags[i].id, __fw_rt::diags[i].path);
        $finish;
    end
endmodule
