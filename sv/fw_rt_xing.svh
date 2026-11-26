// fw_rt_xing.svh: task-sync crossings, fw_to_sync and fw_from_sync
// (semantics/processes.md, "Task-sync crossings"). Each crossing keeps its
// items in a typed queue on its record (__fw_rt_obj.xq).
//
// - A process-side change (put, get, a get starting to wait) changes the
//   queue at once and settles the comb blocks, as a task write of a signal
//   does (C3).
// - A sync-side change (take, give) from a step block is staged and applied
//   in the edge's update, after the register writes. So step blocks see
//   the queue as it was before the edge, and comb blocks see the change in
//   the settle that follows.
// - A blocked process-side call waits for edge_ev. Every sync-side change
//   is made in an edge, so it resumes after that edge's release (C4, C7).
//
// Not yet: R7 (emptying while the owner's reset is asserted).

virtual class __fw_rt_xq;
    __fw_rt_obj o;          // the crossing's record
    int         depth;
    bit         queued;     // on __fw_rt_xing::staged for this edge
    pure virtual function void apply();     // the staged sync-side changes

    function void stage();
        if (queued) return;
        queued = 1;
        __fw_rt_xing::staged.push_back(this);
    endfunction
endclass

class __fw_rt_xq_t #(type T = int) extends __fw_rt_xq;
    T   q[$];
    int nput;       // fw_to_sync: items put so far
    int ntake;      //   and taken: a depth-1 put waits for its own
    int st;         //   takes staged this edge
    T   gv[$];      // fw_from_sync: gives staged this edge
    int nwait;      //   gets waiting

    virtual function void apply();
        repeat (st) void'(q.pop_front());
        ntake += st;
        st = 0;
        foreach (gv[i]) q.push_back(gv[i]);
        gv.delete();
    endfunction

    static function __fw_rt_xq_t #(T) of(fw_object h);
        __fw_rt_obj o = __fw_rt::impl(h);
        __fw_rt_xq_t #(T) x;
        if (o == null || o.xq == null) return null;
        void'($cast(x, o.xq));
        return x;
    endfunction

    // A new crossing's record and state.
    static function void make(fw_object h, string name, fw_object parent, int depth);
        __fw_rt_xq_t #(T) x = new;
        __fw_rt_obj o = __fw_rt::new_obj(name, parent, __FW_K_XING,
            __fw_rt_name_of #(T)::make($typename(T)), __FW_D_NONE, $bits(T));
        __fw_rt::attach(h, o);
        x.o = o;
        x.depth = depth < 1 ? 1 : depth;
        o.xq = x;
    endfunction
endclass

class __fw_rt_xing;
    static __fw_rt_xq staged[$];
    static bit        seen[string];     // each misuse (id, path, message) once

    static function void diag(string id, __fw_rt_obj o, string msg);
        string k = {id, " ", o.path, " ", msg};
        if (seen.exists(k)) return;
        seen[k] = 1;
        __fw_rt::diag(id, o.path, msg);
    endfunction

    // The edge's update: applies the staged sync-side changes.
    static function void apply();
        foreach (staged[i]) begin
            staged[i].apply();
            staged[i].queued = 0;
        end
        staged.delete();
    endfunction

    // 1 if the running code may use o's sync side: the sync code of o's
    // owner, and for a change (take, give) its step blocks. A test bench
    // (no process) may look. Otherwise FW-E-XING-SIDE or FW-E-XING-COMB,
    // on o.
    static function bit sync_ok(__fw_rt_obj o, bit chg, string op);
        __fw_rt_proc p = __fw_rt_procs::cur;
        if (p == null) begin
            if (!chg && __fw_rt_procs::running() == null) return 1;
            diag("FW-E-XING-SIDE", o, {op, ": the sync side, used from task code"});
            return 0;
        end
        if (p.comp != o.parent) begin
            diag("FW-E-XING-SIDE", o,
                          {op, ": used by sync code of ", p.comp.path, ", not the owner"});
            return 0;
        end
        if (chg && p.kind == __FW_PK_COMB) begin
            diag("FW-E-XING-COMB", o, {op, " in a comb block"});
            return 0;
        end
        if (chg && p.kind != __FW_PK_STEP) begin
            diag("FW-E-XING-SIDE", o, {op, " outside a step block"});
            return 0;
        end
        return 1;
    endfunction

    // 1 if the running code may use o's process side: not sync code.
    static function bit proc_ok(__fw_rt_obj o, string op);
        if (__fw_rt_procs::cur == null) return 1;
        diag("FW-E-XING-SIDE", o, {op, ": the process side, used from sync code"});
        return 0;
    endfunction

    // A process-side change: the comb blocks see it at once.
    static function void changed();
        if (!__fw_rt_kern::stop) __fw_rt_kern::settle();
    endfunction
endclass

// ---- fw_to_sync ----
function fw_to_sync::this_t fw_to_sync::create(string name, fw_object parent, int depth = 1);
    this_t h = new();
    __fw_rt_xq_t #(T)::make(h, name, parent, depth);
    return h;
endfunction
task fw_to_sync::put(input T t);
    __fw_rt_xq_t #(T) x = __fw_rt_xq_t #(T)::of(this);
    int my;
    if (x == null || !__fw_rt_xing::proc_ok(x.o, "put")) return;
    while (x.q.size() >= x.depth) @(__fw_rt_kern::edge_ev);
    my = x.nput++;
    x.q.push_back(t);
    __fw_rt_xing::changed();
    if (x.depth == 1)
        while (x.ntake <= my) @(__fw_rt_kern::edge_ev);
endtask
function bit fw_to_sync::try_put(input T t);
    __fw_rt_xq_t #(T) x = __fw_rt_xq_t #(T)::of(this);
    if (x == null || !__fw_rt_xing::proc_ok(x.o, "try_put")) return 0;
    if (x.q.size() >= x.depth) return 0;
    x.nput++;
    x.q.push_back(t);
    __fw_rt_xing::changed();
    return 1;
endfunction
function bit fw_to_sync::valid();
    __fw_rt_xq_t #(T) x = __fw_rt_xq_t #(T)::of(this);
    if (x == null || !__fw_rt_xing::sync_ok(x.o, 0, "valid")) return 0;
    return x.q.size() > 0;
endfunction
function fw_to_sync::T fw_to_sync::peek();
    __fw_rt_xq_t #(T) x = __fw_rt_xq_t #(T)::of(this);
    T r;
    if (x == null || !__fw_rt_xing::sync_ok(x.o, 0, "peek")) return r;
    if (x.q.size() > 0) r = x.q[0];
    return r;
endfunction
function bit fw_to_sync::take(output T t);
    __fw_rt_xq_t #(T) x = __fw_rt_xq_t #(T)::of(this);
    if (x == null || !__fw_rt_xing::sync_ok(x.o, 1, "take")) return 0;
    if (x.q.size() <= x.st) return 0;
    t = x.q[x.st];
    x.st++;
    x.stage();
    return 1;
endfunction

// ---- fw_from_sync ----
function fw_from_sync::this_t fw_from_sync::create(string name, fw_object parent, int depth = 1);
    this_t h = new();
    __fw_rt_xq_t #(T)::make(h, name, parent, depth);
    return h;
endfunction
task fw_from_sync::get(output T t);
    __fw_rt_xq_t #(T) x = __fw_rt_xq_t #(T)::of(this);
    if (x == null || !__fw_rt_xing::proc_ok(x.o, "get")) return;
    if (x.q.size() == 0) begin
        x.nwait++;
        __fw_rt_xing::changed();
        while (x.q.size() == 0) @(__fw_rt_kern::edge_ev);
        x.nwait--;
    end
    t = x.q.pop_front();
    __fw_rt_xing::changed();
endtask
function bit fw_from_sync::try_get(output T t);
    __fw_rt_xq_t #(T) x = __fw_rt_xq_t #(T)::of(this);
    if (x == null || !__fw_rt_xing::proc_ok(x.o, "try_get")) return 0;
    if (x.q.size() == 0) return 0;
    t = x.q.pop_front();
    __fw_rt_xing::changed();
    return 1;
endfunction
function bit fw_from_sync::ready();
    __fw_rt_xq_t #(T) x = __fw_rt_xq_t #(T)::of(this);
    if (x == null || !__fw_rt_xing::sync_ok(x.o, 0, "ready")) return 0;
    return x.q.size() + x.gv.size() < x.depth;
endfunction
function bit fw_from_sync::waiting();
    __fw_rt_xq_t #(T) x = __fw_rt_xq_t #(T)::of(this);
    if (x == null || !__fw_rt_xing::sync_ok(x.o, 0, "waiting")) return 0;
    return x.nwait > x.q.size();
endfunction
function bit fw_from_sync::give(input T t);
    __fw_rt_xq_t #(T) x = __fw_rt_xq_t #(T)::of(this);
    if (x == null || !__fw_rt_xing::sync_ok(x.o, 1, "give")) return 0;
    if (x.q.size() + x.gv.size() >= x.depth) return 0;
    x.gv.push_back(t);
    x.stage();
    return 1;
endfunction
