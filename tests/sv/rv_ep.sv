// The ready/valid put and get endpoints (sync-task-domains.md X4):
// fw_rv_initiator's put and fw_rv_get_ep's get, back to back over one link.
// A source puts 1..N and a sink gets N, each after a pseudo-random gap of
// 0-3 edges, so calls come at once after a return (back to back) and after
// idle cycles. A step-only checker logs valid, ready and data at each edge
// (what the step blocks read), and the end checks each call against it:
//   X3  a call's drive is read from the edge after the call
//   X5  the call returns at its handshake edge, and not before (T3)
//   drop  after the handshake, valid (ready) is down unless a call at that
//       edge raises it again; no beat is repeated or lost
// +mut_put (+mut_get) swaps in an endpoint whose comb() keeps the signal up
// once raised: the checks must fail.
`include "fw_hdl_macros.svh"

package rv_ep_pkg;
    import fw_hdl_pkg::*;
    import fw_hdl_std_pkg::*;

    typedef bit [7:0] byte_t;
    localparam int N = 40;

    // A call: the edge it was made at (0: before the first) and the edge it
    // returned at.
    typedef struct { int c; int r; byte_t d; } call_t;

    class chk_c extends fw_component implements fw_step_if;
        `fw_component_utils(chk_c)
        fw_monitor #(fw_rv_if #(byte_t)) p;
        bit    v[$], rd[$];
        byte_t d[$];
        virtual function void build();
            p = fw_monitor #(fw_rv_if #(byte_t))::create("p", this);
        endfunction
        virtual function void step();
            v.push_back(p.valid.read());
            rd.push_back(p.ready.read());
            d.push_back(p.data.read());
        endfunction
        // The edges logged so far: task code at edge k reads k.
        function int n();
            return v.size();
        endfunction
    endclass

    // A gap of 0-3 edges from a 16-bit LFSR.
    class gap_c;
        bit [15:0] s;
        function new(bit [15:0] seed);
            s = seed;
        endfunction
        function int next();
            s = {s[14:0], s[15] ^ s[13] ^ s[12] ^ s[10]};
            return s[1:0];
        endfunction
    endclass

    class src_c extends fw_component implements fw_run_if;
        `fw_component_utils(src_c)
        fw_port #(fw_put_if #(byte_t)) p;
        chk_c  k;
        call_t calls[$];
        virtual function void build();
            p = fw_port #(fw_put_if #(byte_t))::create("p", this);
        endfunction
        virtual task run();
            fw_put_if #(byte_t) i = p.get_if();
            gap_c g = new(16'hace1);
            for (int b = 1; b <= N; b++) begin
                call_t c;
                repeat (g.next()) fw_clock_domain::tick(this);
                c.c = k.n();
                c.d = byte_t'(b);
                i.put(c.d);
                c.r = k.n();
                calls.push_back(c);
            end
        endtask
    endclass

    class snk_c extends fw_component implements fw_run_if;
        `fw_component_utils(snk_c)
        fw_port #(fw_get_if #(byte_t)) p;
        chk_c  k;
        call_t calls[$];
        virtual function void build();
            p = fw_port #(fw_get_if #(byte_t))::create("p", this);
        endfunction
        virtual task run();
            fw_get_if #(byte_t) i = p.get_if();
            gap_c g = new(16'h5eed);
            for (int b = 1; b <= N; b++) begin
                call_t c;
                repeat (g.next()) fw_clock_domain::tick(this);
                c.c = k.n();
                i.get(c.d);
                c.r = k.n();
                calls.push_back(c);
            end
        endtask
    endclass

    // The mutants: comb() keeps the signal up once it was raised, so it
    // stays up after a handshake.
    class mut_put_c extends fw_rv_initiator #(byte_t);
        `fw_component_utils(mut_put_c)
        bit up;
        virtual function void comb();
            up |= req.valid();
            pins.valid.write(up);
            pins.data.write(req.peek());
        endfunction
    endclass

    class mut_get_c extends fw_rv_get_ep #(byte_t);
        `fw_component_utils(mut_get_c)
        bit up;
        virtual function void comb();
            up |= rsp.waiting();
            pins.ready.write(up);
        endfunction
    endclass

    class top_c extends fw_component;
        `fw_component_utils(top_c)
        fw_clock_domain           clk;
        src_c                     s;
        fw_rv_initiator #(byte_t) xi;
        fw_rv_get_ep #(byte_t)    xg;
        snk_c                     g;
        chk_c                     k;
        virtual function void build();
            clk = fw_clock_domain::create("clk", this, fw_clock_kind::root(10ns));
            fw_clock_domain::set(this, clk);
            s = src_c::create("s", this);
            if ($test$plusargs("mut_put")) xi = mut_put_c::create("xi", this);
            else                           xi = fw_rv_initiator #(byte_t)::create("xi", this);
            if ($test$plusargs("mut_get")) xg = mut_get_c::create("xg", this);
            else                           xg = fw_rv_get_ep #(byte_t)::create("xg", this);
            g = snk_c::create("g", this);
            k = chk_c::create("k", this);
            s.k = k;
            g.k = k;
        endfunction
        virtual function void connect();
            s.p.connect(xi.t);
            xi.pins.connect(xg.pins);
            g.p.connect(xg.t);
            k.p.connect(xi.pins);
        endfunction
    endclass

    // Checks one side's calls against the log: lv is valid (put) or ready
    // (get). Returns the first failure, or "".
    function automatic string check(string side, call_t calls[$], chk_c k, bit is_put);
        foreach (calls[i]) begin
            call_t c = calls[i];
            if (c.d != byte_t'(i + 1))
                return $sformatf("%s %0d: data %0d", side, i + 1, c.d);
            if (c.r <= c.c || c.r > k.n())
                return $sformatf("%s %0d: called at %0d, returned at %0d", side, i + 1, c.c, c.r);
            for (int e = c.c + 1; e <= c.r; e++) begin
                bit lv = is_put ? k.v[e - 1] : k.rd[e - 1];
                bit hs = k.v[e - 1] && k.rd[e - 1];
                if (!lv) return $sformatf("%s %0d: not driven at edge %0d (X3)", side, i + 1, e);
                if (is_put && k.d[e - 1] != c.d)
                    return $sformatf("%s %0d: data %0d at edge %0d", side, i + 1, k.d[e - 1], e);
                if (hs != (e == c.r))
                    return $sformatf("%s %0d: handshake %0d at edge %0d, returned at %0d (X5)",
                                     side, i + 1, hs, e, c.r);
            end
            // The edge after the handshake: down, unless the next call was
            // made at the handshake edge.
            if ((i + 1 == calls.size() || calls[i + 1].c > c.r) && c.r < k.n()) begin
                bit lv = is_put ? k.v[c.r] : k.rd[c.r];
                if (lv) return $sformatf("%s %0d: still driven at edge %0d (drop)",
                                         side, i + 1, c.r + 1);
            end
        end
        if (calls.size() != N) return $sformatf("%s: %0d calls returned", side, calls.size());
        return "";
    endfunction
endpackage

module rv_ep;
    import fw_hdl_pkg::*;
    import rv_ep_pkg::*;

    top_c t;

    initial begin
        string e;
        int nerr, hs, b2b;
        t = top_c::create("top", null);
        nerr = __fw_rt::elaborate(t);
        if (nerr == 0) __fw_rt_kern::run();
        foreach (t.k.v[i]) hs += t.k.v[i] && t.k.rd[i];
        foreach (t.s.calls[i]) if (i > 0 && t.s.calls[i].c == t.s.calls[i - 1].r) b2b++;
        e = check("put", t.s.calls, t.k, 1);
        if (e == "") e = check("get", t.g.calls, t.k, 0);
        if (e == "" && hs != N) e = $sformatf("%0d handshakes", hs);
        if (e == "") $display("R ok %0d beats, %0d back to back", N, b2b);
        else         $display("R fail %s", e);
        foreach (__fw_rt::diags[i]) $display("D %s %s", __fw_rt::diags[i].id, __fw_rt::diags[i].path);
        $finish;
    end
endmodule
