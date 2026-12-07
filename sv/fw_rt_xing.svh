// fw_rt_xing.svh: task-sync crossings, fw_to_sync and fw_from_sync
// (semantics/processes.md, "Task-sync crossings"), and notify crossings,
// fw_sync_notify ("Notify crossings"). Each crossing keeps its items in a
// typed queue on its record (__fw_rt_obj.xq).
//
// - A process-side change (put, get, a get starting to wait) changes the
//   queue at once and settles the comb blocks (X3).
// - A sync-side change (take, give) from a step block is staged and applied
//   in the edge's update, after the register writes. So step blocks see
//   the queue as it was before the edge, and comb blocks see the change in
//   the settle that follows.
// - A blocked process-side call waits for edge_ev. Every sync-side change
//   is made in an edge, so it resumes after that edge's release (X5; T2,
//   T3).
// - X8: at each edge where the owner's reset is asserted, the kernel
//   (__fw_rt_kern::rst_apply) empties the crossing with reset(); a call
//   blocked on it from the owner's reset domain was killed with its thread
//   just before. X9: a process-side call while the owner's reset is
//   asserted, or one blocked when reset() empties the crossing, is
//   FW-E-XING-RESET and returns at once (__fw_rt_kern::xing_reset).
// - A notify crossing's give is staged like a fw_from_sync's and applied
//   in the update; X8's reset() drops it (N6). The kernel delivers the
//   applied items in the edge's release, after the domains count the edge
//   and before edge_ev resumes task code (N2): crossing by crossing in
//   creation order, each to its subscribers in subscription order (N3).

virtual class __fw_rt_xq;
    __fw_rt_obj o;          // the crossing's record
    int         depth;
    bit         queued;     // on __fw_rt_xing::staged for this edge
    int         rgen;       // times reset() emptied it: a blocked call checks it
    pure virtual function void apply();     // the staged sync-side changes
    pure virtual function void reset();     // X8: empties it
    virtual function void deliver();        // a notify crossing's item (N2)
    endfunction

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
    process wq[$];  //   the threads of the gets waiting (some may be killed)
    bit busy;       // fw_from_sync_held: a window is open (get to done)

    virtual function void reset();
        q.delete();
        gv.delete();
        st = 0;
        ntake = nput;
        wq.delete();
        busy = 0;
        rgen++;
    endfunction

    // The gets waiting: their threads not killed (R2).
    function int nwait();
        int n = 0;
        foreach (wq[i])
            if (wq[i].status() != process::KILLED && wq[i].status() != process::FINISHED) n++;
        return n;
    endfunction

    // A blocked call's FW-E-XING-RESET (X9) if reset() emptied the crossing
    // since generation g; 1 if so.
    function bit was_reset(int g, string op);
        if (rgen == g) return 0;
        __fw_rt_xing::diag("FW-E-XING-RESET", o, {op, " blocked when its owner's reset asserted"});
        return 1;
    endfunction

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

// A notify crossing's state.
class __fw_rt_xn_t #(type T = int) extends __fw_rt_xq;
    T   gv[$];                  // given this edge (one, N8)
    bit has;                    // an item to deliver in this edge's release
    T   d;                      //   and the item
    fw_notify_if #(T) subs[$];

    virtual function void apply();
        if (gv.size() != 0) begin
            has = 1;
            d = gv[0];
        end
        gv.delete();
    endfunction

    virtual function void reset();      // N6
        gv.delete();
        has = 0;
        rgen++;
    endfunction

    // Calls each subscriber's notify with the item; a subscription change
    // made by one takes effect from the next item (N7).
    virtual function void deliver();
        fw_notify_if #(T) s[$];
        if (!has) return;
        has = 0;
        s = subs;
        foreach (s[i]) s[i].notify(d);
    endfunction

    static function __fw_rt_xn_t #(T) of(fw_object h);
        __fw_rt_obj o = __fw_rt::impl(h);
        __fw_rt_xn_t #(T) x;
        if (o == null || o.xq == null) return null;
        void'($cast(x, o.xq));
        return x;
    endfunction

    static function void make(fw_object h, string name, fw_object parent);
        __fw_rt_xn_t #(T) x = new;
        __fw_rt_obj o = __fw_rt::new_obj(name, parent, __FW_K_XING,
            __fw_rt_name_of #(T)::make($typename(T)), __FW_D_NONE, $bits(T));
        __fw_rt::attach(h, o);
        x.o = o;
        x.depth = 1;
        o.xq = x;
        __fw_rt_xing::notifs.push_back(x);
    endfunction
endclass

class __fw_rt_xing;
    static __fw_rt_xq staged[$];
    static __fw_rt_xq notifs[$];        // the notify crossings, in creation order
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

    // An edge's release: delivers the notify crossings' items (N2, N3).
    static function void deliver();
        foreach (notifs[i]) notifs[i].deliver();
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
    int my, g;
    if (x == null || !__fw_rt_xing::proc_ok(x.o, "put")
        || __fw_rt_kern::xing_reset(x.o, "put")) return;
    g = x.rgen;
    while (x.q.size() >= x.depth && x.rgen == g) @(__fw_rt_kern::edge_ev);
    if (x.was_reset(g, "put")) return;
    my = x.nput++;
    x.q.push_back(t);
    __fw_rt_xing::changed();
    if (x.depth == 1) begin
        while (x.ntake <= my && x.rgen == g) @(__fw_rt_kern::edge_ev);
        void'(x.was_reset(g, "put"));
    end
endtask
function bit fw_to_sync::try_put(input T t);
    __fw_rt_xq_t #(T) x = __fw_rt_xq_t #(T)::of(this);
    if (x == null || !__fw_rt_xing::proc_ok(x.o, "try_put")
        || __fw_rt_kern::xing_reset(x.o, "try_put")) return 0;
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
    T d;
    int g;
    t = d;
    if (x == null || !__fw_rt_xing::proc_ok(x.o, "get")
        || __fw_rt_kern::xing_reset(x.o, "get")) return;
    if (x.q.size() == 0) begin
        process me = process::self();
        g = x.rgen;
        x.wq.push_back(me);
        __fw_rt_xing::changed();
        while (x.q.size() == 0 && x.rgen == g) @(__fw_rt_kern::edge_ev);
        if (x.was_reset(g, "get")) return;
        foreach (x.wq[i]) if (x.wq[i] == me) begin
            x.wq.delete(i);
            break;
        end
    end
    t = x.q.pop_front();
    __fw_rt_xing::changed();
endtask
function bit fw_from_sync::try_get(output T t);
    __fw_rt_xq_t #(T) x = __fw_rt_xq_t #(T)::of(this);
    if (x == null || !__fw_rt_xing::proc_ok(x.o, "try_get")
        || __fw_rt_kern::xing_reset(x.o, "try_get")) return 0;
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
    return x.nwait() > x.q.size();
endfunction
function bit fw_from_sync::give(input T t);
    __fw_rt_xq_t #(T) x = __fw_rt_xq_t #(T)::of(this);
    if (x == null || !__fw_rt_xing::sync_ok(x.o, 1, "give")) return 0;
    if (x.q.size() + x.gv.size() >= x.depth) return 0;
    x.gv.push_back(t);
    x.stage();
    return 1;
endfunction

// ---- fw_from_sync_held ----
// Simulated as a fw_from_sync whose get also opens the window (busy); the
// item got is a copy, which equals the held value while the giver keeps
// its contract.
function fw_from_sync_held::this_t fw_from_sync_held::create(string name, fw_object parent, int depth = 1);
    this_t h = new();
    __fw_rt_xq_t #(T)::make(h, name, parent, depth);
    return h;
endfunction
task fw_from_sync_held::get(output T t);
    __fw_rt_xq_t #(T) x = __fw_rt_xq_t #(T)::of(this);
    T d;
    int g;
    t = d;
    if (x == null || !__fw_rt_xing::proc_ok(x.o, "get")
        || __fw_rt_kern::xing_reset(x.o, "get")) return;
    if (x.busy) begin
        x.busy = 0;
        __fw_rt_xing::changed();
    end
    if (x.q.size() == 0) begin
        process me = process::self();
        g = x.rgen;
        x.wq.push_back(me);
        __fw_rt_xing::changed();
        while (x.q.size() == 0 && x.rgen == g) @(__fw_rt_kern::edge_ev);
        if (x.was_reset(g, "get")) return;
        foreach (x.wq[i]) if (x.wq[i] == me) begin
            x.wq.delete(i);
            break;
        end
    end
    t = x.q.pop_front();
    x.busy = 1;
    __fw_rt_xing::changed();
endtask
function void fw_from_sync_held::done();
    __fw_rt_xq_t #(T) x = __fw_rt_xq_t #(T)::of(this);
    if (x == null || !__fw_rt_xing::proc_ok(x.o, "done")) return;
    if (!x.busy) return;
    x.busy = 0;
    __fw_rt_xing::changed();
endfunction
function bit fw_from_sync_held::ready();
    __fw_rt_xq_t #(T) x = __fw_rt_xq_t #(T)::of(this);
    if (x == null || !__fw_rt_xing::sync_ok(x.o, 0, "ready")) return 0;
    return x.q.size() + x.gv.size() < x.depth;
endfunction
function bit fw_from_sync_held::waiting();
    __fw_rt_xq_t #(T) x = __fw_rt_xq_t #(T)::of(this);
    if (x == null || !__fw_rt_xing::sync_ok(x.o, 0, "waiting")) return 0;
    return x.nwait() > x.q.size();
endfunction
function bit fw_from_sync_held::busy();
    __fw_rt_xq_t #(T) x = __fw_rt_xq_t #(T)::of(this);
    if (x == null || !__fw_rt_xing::sync_ok(x.o, 0, "busy")) return 0;
    return x.busy;
endfunction
function bit fw_from_sync_held::give(input T t);
    __fw_rt_xq_t #(T) x = __fw_rt_xq_t #(T)::of(this);
    if (x == null || !__fw_rt_xing::sync_ok(x.o, 1, "give")) return 0;
    if (x.q.size() + x.gv.size() >= x.depth) return 0;
    x.gv.push_back(t);
    x.stage();
    return 1;
endfunction

// ---- fw_sync_notify ----
function fw_sync_notify::this_t fw_sync_notify::create(string name, fw_object parent);
    this_t h = new();
    __fw_rt_xn_t #(T)::make(h, name, parent);
    return h;
endfunction
function void fw_sync_notify::give(input T t);
    __fw_rt_xn_t #(T) x = __fw_rt_xn_t #(T)::of(this);
    if (x == null || !__fw_rt_xing::sync_ok(x.o, 1, "give")) return;
    if (x.gv.size() != 0) begin
        __fw_rt_xing::diag("FW-E-NOTIFY-MULTI", x.o, "a second give at one edge; dropped");
        return;
    end
    x.gv.push_back(t);
    x.stage();
endfunction
function void fw_sync_notify::subscribe(input fw_notify_if #(T) s);
    __fw_rt_xn_t #(T) x = __fw_rt_xn_t #(T)::of(this);
    if (x == null || s == null || !__fw_rt_xing::proc_ok(x.o, "subscribe")) return;
    x.subs.push_back(s);
endfunction
function void fw_sync_notify::unsubscribe(input fw_notify_if #(T) s);
    __fw_rt_xn_t #(T) x = __fw_rt_xn_t #(T)::of(this);
    if (x == null || !__fw_rt_xing::proc_ok(x.o, "unsubscribe")) return;
    foreach (x.subs[i]) if (x.subs[i] == s) begin
        x.subs.delete(i);
        return;
    end
endfunction
