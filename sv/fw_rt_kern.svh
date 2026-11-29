// fw_rt_kern.svh: the edge loop (layer 2, semantics/processes.md "Edges",
// "The edge"). Each root clock domain has one edge driver: this loop for a
// root with a `period` and no driver, fw_pin_bridge for a root whose edges
// come from an RTL net. At each root edge the driver processes its group:
// the root and the domains computed from it (no net of their own) whose
// edge falls there. For the group: evaluate every step block of its domains
// (or reset_state() while a block's reset is asserted), reading the values
// from before the edge; update their register writes; settle the comb
// blocks; release (count the edge, deliver the notify crossings' items),
// then resume the run() tasks waiting on it: each run() waits on edge_ev,
// raised after each group.
//
// run() follows its component's reset (processes.md, Reset: R1-R3): a
// manager thread per run() (manage) starts it when the reset is deasserted
// and again at each edge that reads it deasserted after one that read it
// asserted; the edge that reads it asserted kills it, with every thread it
// forked, in the edge's update (rst_apply), and empties the crossings of
// owners in reset (X8). With no reset domain, run() starts at once.
//
// Task code runs after a release or between edges (processes.md, "Task
// code", T1); it neither reads nor writes signals (FW-E-TASK-SIGNAL,
// fw_rt_proc.svh). A fw_time::delay that ends at the time of a generated
// edge resumes after that edge's group (T2).
//
// Settle runs every comb block in every settle (not only the ones that read
// the domain's signals): the result is the same, at some cost.
//
// A run is asked for with +fw_edges=<n> (edges of +fw_trace_clock=<path>,
// default "top.clk"); +fw_trace=<file> writes, per edge, the values of the
// signals in +fw_trace_sigs=<path>,<path>,... from before the edge.

class __fw_rt_kern;
    static bit           stop;          // a run-stopping error was reported
    static __fw_rt_obj   tclk;          // the trace clock
    static __fw_rt_obj   tsigs[$];
    static string        tnames[$];
    static string        rows[$];
    static int           nedges;        // edges of tclk so far
    static event         edge_ev;       // raised after the edges at one time
    static event         settled;       // raised after each settle (fw_pin_bridge)

    static function bit is_clock(__fw_rt_obj o);
        return o != null && o.kind == __FW_K_DOMAIN && !o.detached
            && o.dkind == fw_clock_kind::get_type();
    endfunction

    // How a clock domain gets its edges (processes.md, Edges). root null:
    // none. A net root (fw_pin_bridge) counts its net's edges; a domain
    // computed from it has an edge at every div-th (cnt). A `period` root
    // generates them: edge j (j >= 1) of a domain computed from it is at
    // off + j * per, in ticks of the time precision. bad: a computed time
    // that is not a whole number of ticks (FW-E-CLOCK-PERIOD; no edges).
    typedef struct {
        __fw_rt_obj root;
        bit         cnt;
        longint     per, off;
        int         div;
        bit         bad;
    } eplan_t;

    // Ticks of the time precision per time unit (the package's 1ns/1ps).
    static function longint tpu();
        return $rtoi(1.0 / 1ps + 0.5);
    endfunction

    static function longint tnow();
        return $rtoi($realtime * tpu() + 0.5);
    endfunction

    // A domain with a driver (a class net) has no edges in rt-sv yet.
    static function eplan_t plan(__fw_rt_obj c);
        __fw_rt_held #(fw_clock_kind::params_t) h;
        eplan_t p, s;
        if (c == null) return p;
        if (pin_clks.exists(c)) begin
            p.root = c;
            p.cnt = 1;
            p.div = 1;
            return p;
        end
        if (!$cast(h, c.dheld) || c.drv_keys.size() != 0) return p;
        if (h.v.deriv == fw_clock_kind::ROOT) begin
            if (h.v.period > 0) begin
                p.root = c;
                p.per = h.v.period * tpu();
            end
            return p;
        end
        if (h.v.deriv == fw_clock_kind::MUXED || h.v.from.size() == 0) return p;
        s = plan(__fw_rt::impl(h.v.from[0]));
        if (s.root == null) return p;       // a bad source is reported on itself
        p = s;
        case (h.v.deriv)
            fw_clock_kind::DERIVED: begin
                longint dv = h.v.div < 1 ? 1 : h.v.div;
                longint ml = h.v.mul < 1 ? 1 : h.v.mul;
                if (s.cnt) begin
                    if (ml > 1) p.root = null;      // mul needs a period
                    else p.div = s.div * dv;
                end else if (s.per * dv % ml != 0) begin
                    p.root = null;
                    p.bad = 1;
                end else p.per = s.per * dv / ml;
            end
            fw_clock_kind::PHASE: begin
                longint dg = ((h.v.phase_deg % 360) + 360) % 360;
                if (s.cnt) p.root = null;           // phase needs a period
                else if (s.per * dg % 360 != 0) begin
                    p.root = null;
                    p.bad = 1;
                end else p.off = s.off + s.per * dg / 360;
            end
            default: ;  // GATED: its source's edges (the enable is not modelled)
        endcase
        return p;
    endfunction

    // End of elaboration: FW-E-CLOCK-PERIOD on each clock domain whose edge
    // times are not whole numbers of the time precision.
    static function void check_edges();
        foreach (__fw_rt::objs[i])
            if (is_clock(__fw_rt::objs[i]) && plan(__fw_rt::objs[i]).bad)
                __fw_rt::diag("FW-E-CLOCK-PERIOD", __fw_rt::objs[i].path,
                              "edge times are not whole numbers of the time precision");
    endfunction

    // The groups: each root's domains, the root first, and their plans.
    static __fw_rt_obj gmem[__fw_rt_obj][$];
    static eplan_t     gpl[__fw_rt_obj];
    static function void form_groups();
        gmem.delete();
        gpl.delete();
        foreach (__fw_rt::objs[i]) begin
            __fw_rt_obj o = __fw_rt::objs[i];
            eplan_t p;
            if (!is_clock(o)) continue;
            p = plan(o);
            if (p.root == null) continue;
            gpl[o] = p;
            if (o == p.root) gmem[o].push_front(o);
            else gmem[p.root].push_back(o);
        end
    endfunction

    // 1 while reset domain r is asserted: its driver's value against the
    // driver's polarity; a derived reset follows its source. tc: as task
    // code reads it, from any thread (processes.md, Reset): at an edge, the
    // value the edge's blocks read; otherwise only a run() task reads that.
    static function bit asserted(__fw_rt_obj r, bit tc = 0);
        __fw_rt_net n;
        if (r == null) return 0;
        if (r.dsig == null) return r.dfrom.size() != 0 && asserted(r.dfrom[0], tc);
        n = r.dsig.net;
        if (n == null || n.val == null) return r.dlow;  // the type default, 0
        if (at_edge(r.dsig.h, n.val, tc)) return (n.val.ival_pre() == "0") == r.dlow;
        return (n.val.ival() == "0") == r.dlow;
    endfunction

    // When each clock domain last released an edge, and in which group.
    static realtime rel_t[__fw_rt_obj];
    static int      rel_g[__fw_rt_obj];

    // 1 if a run() (tc: any task code) reading h's cell c (asserted, for
    // wait_reset) is at an edge of h's clock domain that changed c (T1): it
    // reads c's value from before the edge, as the edge's blocks did. Block
    // code reads the current value.
    static function bit at_edge(fw_object h, __fw_rt_cell c, bit tc = 0);
        __fw_rt_proc rp;
        __fw_rt_obj o, d;
        if (c.pg == 0 || __fw_rt_procs::cur != null) return 0;
        if (!tc) begin
            rp = __fw_rt_procs::running();
            if (rp == null || rp.kind != __FW_PK_RUN) return 0;
        end
        o = __fw_rt::impl(h);
        d = o == null ? null : __fw_rt_procs::sig_clock(o);
        return d != null && rel_t.exists(d) && rel_t[d] == $realtime && c.pg >= rel_g[d];
    endfunction

    static function __fw_rt_obj reset_of(__fw_rt_obj o);
        return __fw_rt_dom::get(o, fw_reset_kind::get_type().name(), "", 0);
    endfunction

    // Settles the comb blocks: whole passes until no wire changes; after 64,
    // FW-E-COMB-LOOP on each signal changed in the last pass.
    static function void settle();
        for (int pass = 0; pass < 64; pass++) begin
            foreach (__fw_rt_procs::procs[i])
                if (__fw_rt_procs::procs[i].kind == __FW_PK_COMB)
                    void'(__fw_rt_procs::call(__fw_rt_procs::procs[i], null));
            if (!__fw_rt_procs::update_wires()) begin
                ->settled;
                return;
            end
        end
        foreach (__fw_rt_procs::changed[i])
            __fw_rt::diag("FW-E-COMB-LOOP", __fw_rt_procs::changed[i].path,
                          "comb blocks still change after 64 passes");
        stop = 1;
        ->settled;
    endfunction

    // fw_pin_bridge (core-layer2.md §8): the signal or clock domain at path;
    // null after FW-E-PIN-PATH on path if there is none.
    static function __fw_rt_obj pin_sig(string path);
        foreach (__fw_rt::objs[i])
            if (__fw_rt::objs[i].path == path && (is_clock(__fw_rt::objs[i])
                || __fw_rt::objs[i].is_signal() && __fw_rt::objs[i].net != null))
                return __fw_rt::objs[i];
        __fw_rt::diag("FW-E-PIN-PATH", path, "fw_pin_bridge: no signal at this path");
        return null;
    endfunction

    // 1 if the RTL drives s: s is an effective input port of the top
    // component. Otherwise the class tree drives the pin.
    static function bit pin_in(__fw_rt_obj s);
        return s.kind == __FW_K_PORT && s.scope() == __fw_rt::top
            && s.eff_dir() == __FW_D_IN;
    endfunction

    // An RTL pin wrote input cell c: visible at once, then settle, so a
    // comb that reads it updates in the same time step.
    static function void pin_write(__fw_rt_cell c);
        if (c.commit() && !stop) settle();
    endfunction

    // Clock domains whose edges an RTL clock drives (fw_pin_bridge): net
    // roots. The edge loop does not generate them.
    static bit pin_clks[__fw_rt_obj];

    // A bridge drives clock domain dom from its net.
    static function void pin_clock(__fw_rt_obj dom);
        pin_clks[dom] = 1;
        form_groups();
    endfunction

    // Edge n (counted from time 0) of an RTL clock pin, the root of dom's
    // group: the group's edge, in the posedge's active region. Pin outputs
    // follow with <=, so RTL flops at this edge sample pre-edge values.
    static function void pin_edge(__fw_rt_obj dom, int n);
        if (stop) return;
        group(dom, n);
    endfunction

    // A bridge starts: the first one settles the comb blocks once, so the
    // pins show their values before any input changes.
    static bit pin_started;
    static function void pin_start();
        if (pin_started || stop) return;
        pin_started = 1;
        settle();
    endfunction

    static function void sample();
        string r = "[";
        foreach (tsigs[i]) begin
            string v = "0";
            if (tsigs[i] != null && tsigs[i].net != null && tsigs[i].net.val != null)
                v = tsigs[i].net.val.ival();
            r = {r, i ? ", " : "", v};
        end
        rows.push_back({r, "]"});
    endfunction

    // The edge of root r's group (processes.md, The edge): at time at (ticks)
    // for a period root, at its net's edge at for a net root.
    static function void group(__fw_rt_obj r, longint at);
        __fw_rt_obj g[$];
        int k[$];
        foreach (gmem[r][i]) begin
            __fw_rt_obj m = gmem[r][i];
            eplan_t p = gpl[m];
            if (p.cnt ? at % p.div == 0 : at > p.off && (at - p.off) % p.per == 0) begin
                g.push_back(m);
                k.push_back(p.cnt ? at / p.div : (at - p.off) / p.per);
            end
        end
        if (stop || g.size() == 0) return;
        // writes from outside the blocks (a test bench) count from here
        void'(__fw_rt_val::update());
        settle();
        if (stop) return;
        __fw_rt_val::gen++;
        foreach (g[j])
            if (g[j] == tclk) begin
                nedges++;
                if (tnames.size() != 0) sample();
            end
        // R1-R3, X8: each reset as this edge's blocks read it
        rst_sample();
        // evaluate: every block reads the values from before the edge
        foreach (g[j])
            foreach (__fw_rt_procs::procs[i]) begin
                __fw_rt_proc p = __fw_rt_procs::procs[i];
                __fw_rt_obj rs = reset_of(p.comp);
                if (p.kind == __FW_PK_RESET && asserted(rs)) void'(__fw_rt_procs::call(p, g[j]));
                else if (p.kind == __FW_PK_STEP && p.clk == g[j]
                         && !(has_reset_state(p.comp) && asserted(rs)))
                    void'(__fw_rt_procs::call(p, g[j]));
            end
        // update, settle
        foreach (g[j]) void'(__fw_rt_procs::commit(g[j]));
        __fw_rt_xing::apply();
        rst_apply();
        void'(__fw_rt_val::update());
        settle();
        // release
        foreach (g[j]) begin
            g[j].dedges = k[j];
            rel_t[g[j]] = $realtime;
            rel_g[g[j]] = __fw_rt_val::gen;
        end
        __fw_rt_xing::deliver();    // N2: after the count, before task code
        ->edge_ev;
    endfunction

    // 0 after FW-E-DOM-KIND on obj if an operation for kind want is used on k.
    static function bit kind_ok(fw_object obj, fw_domain_kind_type k,
                                fw_domain_kind_type want, string op);
        __fw_rt_obj o = __fw_rt::impl(obj);
        if (k == want) return 1;
        __fw_rt::diag("FW-E-DOM-KIND", o == null ? "" : o.path,
                      {op, " on a domain that is not a ", want.name(), " domain"});
        return 0;
    endfunction

    // The domain of kind k a domain operation's obj resolves to; null after
    // FW-E-DOM-NONE on obj. obj is `this` of the calling code, which the
    // thread can't tell (a target's API task runs on its caller's thread):
    // FW-E-DOM-OBJ is a static rule, not checked here.
    static function __fw_rt_obj dom_op(fw_object obj, fw_domain_kind_type k, string op);
        __fw_rt_obj o = __fw_rt::impl(obj);
        __fw_rt_obj d;
        if (o == null) return null;
        d = __fw_rt_dom::get(o, k.name(), "", 0);
        if (d == null) __fw_rt::diag("FW-E-DOM-NONE", o.path, {op, ": no ", k.name(), " domain"});
        return d;
    endfunction

    // Waits for n edges of clock domain d; FW-E-CLOCK-NONE on obj (and the
    // caller waits for ever) if d has no edges.
    static task tick(__fw_rt_obj d, string path, int n);
        int want = d.dedges + n;
        if (plan(d).root == null) begin
            __fw_rt::diag("FW-E-CLOCK-NONE", path, {"tick on ", d.path, ", which has no edges"});
            stop = 1;
            @(edge_ev);     // never: the run stops
        end
        while (d.dedges < want) @(edge_ev);
    endtask

    // Waits until reset domain r is deasserted (at once if it is) or, for
    // asserted, asserted at a later edge. Checked after any group's release
    // (a guess: the reset's own clock would do), with the value the edge's
    // blocks read (asserted, at_edge).
    static task wait_reset(__fw_rt_obj r, bit want);
        if (!want && !asserted(r, 1)) return;
        do @(edge_ev); while (asserted(r, 1) != want);
    endtask

    static function bit has_reset_state(__fw_rt_obj c);
        foreach (__fw_rt_procs::procs[i])
            if (__fw_rt_procs::procs[i].comp == c && __fw_rt_procs::procs[i].kind == __FW_PK_RESET)
                return 1;
        return 0;
    endfunction

    // ---- run() follows its reset (processes.md, Reset: R1-R3; X8) ----

    static __fw_rt_obj xings[$];    // the crossings
    static __fw_rt_obj xrst[$];     //   and their owners' reset domains
    static bit         xdone;
    static bit         xra[$];      // xrst asserted at this edge

    // At an edge, before its blocks run: each run()'s and each crossing
    // owner's reset as the edge's blocks read it.
    static function void rst_sample();
        if (!xdone) begin
            xdone = 1;
            foreach (__fw_rt::objs[i])
                if (__fw_rt::objs[i].kind == __FW_K_XING && __fw_rt::objs[i].xq != null) begin
                    xings.push_back(__fw_rt::objs[i]);
                    xrst.push_back(reset_of(__fw_rt::objs[i].parent));
                end
        end
        foreach (__fw_rt_procs::procs[i])
            if (__fw_rt_procs::procs[i].kind == __FW_PK_RUN && __fw_rt_procs::procs[i].rst != null)
                __fw_rt_procs::procs[i].rsa = asserted(__fw_rt_procs::procs[i].rst);
        xra.delete();
        foreach (xrst[i]) xra.push_back(asserted(xrst[i]));
    endfunction

    // In the edge's update, before the settle: kills each run() (and the
    // threads it forked: kill() takes a process's subprocesses) whose reset
    // is asserted at this edge (R2), then empties the crossings of owners in
    // reset (X8). Nothing the edge releases has resumed yet.
    static function void rst_apply();
        foreach (__fw_rt_procs::procs[i]) begin
            __fw_rt_proc p = __fw_rt_procs::procs[i];
            if (p.kind != __FW_PK_RUN || !p.rsa || p.ph == null) continue;
            if (p.ph.status() != process::FINISHED && p.ph.status() != process::KILLED)
                p.ph.kill();
            p.ph = null;
        end
        foreach (xings[i]) if (xra[i]) xings[i].xq.reset();
    endfunction

    // One run(): with no reset domain, from now; otherwise started at each
    // edge with the reset deasserted after one with it asserted (or now if
    // it is deasserted now), and killed by rst_apply() (R1-R3).
    static task manage(__fw_rt_proc p);
        p.rst = reset_of(p.comp);
        if (p.rst == null) begin
            p.ph = process::self();
            p.rb.run();
            return;
        end
        p.rsa = asserted(p.rst);
        forever begin
            while (p.rsa) @(edge_ev);
            fork
                begin
                    p.ph = process::self();
                    p.rb.run();
                end
            join_none
            do @(edge_ev); while (!p.rsa);
        end
    endtask

    // Starts the run() tasks, once: from run() or from the first clock bridge.
    static bit runs_started;
    static task start_runs();
        if (runs_started || stop) return;
        runs_started = 1;
        foreach (__fw_rt_procs::procs[i])
            if (__fw_rt_procs::procs[i].kind == __FW_PK_RUN) begin
                automatic __fw_rt_proc p = __fw_rt_procs::procs[i];
                fork
                    manage(p);
                join_none
            end
    endtask

    // X9: 1 (and FW-E-XING-RESET on crossing o) if o's owner's reset is
    // asserted, as task code reads it. A thread of the owner's reset domain
    // is killed at the edge it asserts, so the caller is of another.
    static function bit xing_reset(__fw_rt_obj o, string op);
        if (!asserted(reset_of(o.parent), 1)) return 0;
        __fw_rt_xing::diag("FW-E-XING-RESET", o, {op, " while its owner's reset is asserted"});
        return 1;
    endfunction

    // The next generated group of each period root: its time in ticks.
    static longint pnxt[__fw_rt_obj];

    // The time of root r's next generated edge after t (ticks).
    static function longint next_edge(__fw_rt_obj r, longint t);
        longint n = -1;
        foreach (gmem[r][i]) begin
            eplan_t p = gpl[gmem[r][i]];
            longint e = p.off + p.per * (t < p.off ? 1 : (t - p.off) / p.per + 1);
            if (n < 0 || e < n) n = e;
        end
        return n;
    endfunction

    // T2: a delay that ends at a generated edge's time waits for its group.
    static task gen_edges();
        bit due;
        do begin
            longint t = tnow();
            due = 0;
            foreach (pnxt[r]) if (pnxt[r] == t) due = 1;
            if (due) @(edge_ev);
        end while (due);
    endtask

    // Runs the edge loop until +fw_edges edges of the trace clock, or a
    // run-stopping error. Writes +fw_trace when given.
    static task run();
        int want;
        string tc = "top.clk", ts, tf;
        __fw_rt_obj byp[string];
        __fw_rt_obj rts[$];
        if (!$value$plusargs("fw_edges=%d", want)) return;
        void'($value$plusargs("fw_trace_clock=%s", tc));
        if ($value$plusargs("fw_trace_sigs=%s", ts)) begin
            int s = 0;
            for (int i = 0; i <= ts.len(); i++)
                if (i == ts.len() || ts[i] == ",") begin
                    if (i > s) tnames.push_back(ts.substr(s, i - 1));
                    s = i + 1;
                end
        end
        foreach (__fw_rt::objs[i]) begin
            __fw_rt_obj o = __fw_rt::objs[i];
            if (o.is_signal()) byp[o.path] = o;
            if (o.path == tc && is_clock(o)) tclk = o;
        end
        foreach (tnames[j]) tsigs.push_back(byp.exists(tnames[j]) ? byp[tnames[j]] : null);
        form_groups();
        foreach (gmem[r])
            if (!gpl[r].cnt) begin
                rts.push_back(r);
                pnxt[r] = next_edge(r, tnow());
            end
        start_runs();
        while (!stop && nedges < want && tclk != null && rts.size() != 0) begin
            longint t = pnxt[rts[0]];
            longint n = tnow();
            foreach (rts[i]) if (pnxt[rts[i]] < t) t = pnxt[rts[i]];
            if (t > n) #(real'(t - n) / tpu());
            foreach (rts[i])
                if (!stop && pnxt[rts[i]] == t) begin
                    pnxt[rts[i]] = next_edge(rts[i], t);
                    group(rts[i], t);
                end
        end
        pnxt.delete();
        if ($value$plusargs("fw_trace=%s", tf)) begin
            int fd = $fopen(tf, "w");
            $fwrite(fd, "{\"clock\": %s, \"edges\": %0d, \"signals\": [",
                    __fw_rt_str::jstr(tc), nedges);
            foreach (tnames[i]) $fwrite(fd, "%s%s", i ? ", " : "", __fw_rt_str::jstr(tnames[i]));
            $fwrite(fd, "], \"rows\": [");
            foreach (rows[i]) $fwrite(fd, "%s%s", i ? ", " : "", rows[i]);
            $fwrite(fd, "]}\n");
            $fclose(fd);
        end
    endtask
endclass
