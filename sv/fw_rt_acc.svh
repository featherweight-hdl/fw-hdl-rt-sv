// fw_rt_acc.svh: rt-sv's bodies for the acc API (fw-hdl-spec
// bindings/sv/fw_acc.svh). Included inside fw_hdl_pkg, before the netlist
// writer.
//
// Elaboration never calls acc: it keeps typed values while it elaborates
// (__fw_rt_held #(T), a type's name holder __fw_rt_name_of #(T), a
// component's params after each source). These bodies read them, and
// each registered accessor gets a bridge that matches the core's holders of
// its type by $cast, so the netlist writer (fw_rt_netlist.svh) can turn a
// holder into text without knowing its type. Nothing is looked up by name.

// The accessor registered for T.
class __fw_rt_acc_slot #(type T = int);
    static fw_acc_value_of #(T) a;
endclass

// From the core's holders of one type to that type's accessor.
virtual class __fw_rt_acc_bridge;
    pure virtual function bit name(__fw_rt_name n, output string s);
    pure virtual function bit text(__fw_rt_held_base h, output string s);
    pure virtual function bit fields(__fw_rt_held_base h, ref fw_acc_field out[$], output bit ok);
    pure virtual function bit literal(__fw_rt_held_base h, output string s);
endclass

class __fw_rt_acc_bridge_of #(type T = int) extends __fw_rt_acc_bridge;
    fw_acc_value_of #(T) a;
    virtual function bit name(__fw_rt_name n, output string s);
        __fw_rt_name_of #(T) x;
        if (n == null || !$cast(x, n)) return 0;
        s = a.name();
        return 1;
    endfunction
    virtual function bit text(__fw_rt_held_base h, output string s);
        __fw_rt_held #(T) x;
        if (h == null || !$cast(x, h)) return 0;
        s = a.text(x.v);
        return 1;
    endfunction
    virtual function bit fields(__fw_rt_held_base h, ref fw_acc_field out[$], output bit ok);
        __fw_rt_held #(T) x;
        if (h == null || !$cast(x, h)) return 0;
        ok = a.fields(x.v, out);
        return 1;
    endfunction
    virtual function bit literal(__fw_rt_held_base h, output string s);
        __fw_rt_held #(T) x;
        if (h == null || !$cast(x, h)) return 0;
        s = a.literal(x.v);
        return 1;
    endfunction
endclass

// Text of the core's holders, for the netlist writer: through the bridge
// of the holder's type, else display text (a name) or none (a value).
class __fw_rt_acc;
    static __fw_rt_acc_bridge bridges[$];

    static function string name(__fw_rt_name n);
        string s;
        foreach (bridges[i]) if (bridges[i].name(n, s)) return s;
        return n == null ? "" : n.display();
    endfunction

    static function string text(__fw_rt_held_base h);
        string s;
        foreach (bridges[i]) if (bridges[i].text(h, s)) return s;
        return "null";
    endfunction

    // 1 when h's type has fields (they are appended to out).
    static function bit fields(__fw_rt_held_base h, ref fw_acc_field out[$]);
        bit ok;
        foreach (bridges[i]) if (bridges[i].fields(h, out, ok)) return ok;
        return 0;
    endfunction

    static function string literal(__fw_rt_held_base h);
        string s;
        foreach (bridges[i]) if (bridges[i].literal(h, s)) return s;
        return "";
    endfunction
endclass

// ---- fw_acc_value_of ----
function fw_acc_value_of::this_t fw_acc_value_of::get();
    return __fw_rt_acc_slot #(T)::a;
endfunction
function void fw_acc_value_of::set(this_t a);
    __fw_rt_acc_bridge_of #(T) b;
    if (a == null || __fw_rt_acc_slot #(T)::a != null) return;
    __fw_rt_acc_slot #(T)::a = a;
    fw_acc::add_type(a);
    b = new;
    b.a = a;
    __fw_rt_acc::bridges.push_back(b);
endfunction

// ---- fw_acc ----
function string fw_acc::path(fw_object o);
    __fw_rt_obj r = __fw_rt::impl(o);
    return r == null ? "null" : jstr(r.path);
endfunction

// ---- fw_acc_component_of: the params snapshots the core kept ----
// The component's params value after each source (defaults, creator, each
// override, init), as values of C::params_t, through its accessor.
function bit fw_acc_component_of::params(ref fw_acc_field out[$]);
    __fw_rt_obj r = __fw_rt::impl(m_obj);
    fw_acc_value_of #(C::params_t) a = fw_acc_value_of #(C::params_t)::get();
    __fw_rt_held #(C::params_t) x;
    if (r == null || !r.has_params || r.psnap.size() == 0 || a == null) return 0;
    if (!$cast(x, r.psnap[r.psnap.size() - 1])) return 0;
    return a.fields(x.v, out);
endfunction
// A field's source is the last source that changed it.
function bit fw_acc_component_of::param_src(ref fw_acc_field out[$]);
    __fw_rt_obj r = __fw_rt::impl(m_obj);
    fw_acc_value_of #(C::params_t) a = fw_acc_value_of #(C::params_t)::get();
    fw_acc_field prev[$], f[$];
    string src[string];
    if (r == null || !r.has_params || a == null) return 0;
    foreach (r.psnap[i]) begin
        __fw_rt_held #(C::params_t) x;
        if (!$cast(x, r.psnap[i])) return 0;
        prev = f;
        f.delete();
        if (!a.fields(x.v, f)) return 0;
        if (i > 0)
            foreach (f[k])
                if (k < prev.size() && prev[k].text != f[k].text) src[f[k].name] = r.psrc_of[i];
    end
    foreach (f[k])
        if (src.exists(f[k].name)) begin
            fw_acc_field e = new;
            e.name = f[k].name;
            e.text = src[f[k].name];
            out.push_back(e);
        end
    return 1;
endfunction
