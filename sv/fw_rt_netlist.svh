// fw_rt_netlist.svh: rt-sv's netlist writer (fw-hdl-spec
// semantics/netlist.md). Included inside fw_hdl_pkg, last.
//
// It is the only rt-sv code that calls acc (with fw_rt_acc.svh's bodies).
// Elaboration keeps typed values; this writer turns them into text when it
// writes the netlist: names and values through acc (__fw_rt_acc, the
// bridges from the core's holders to the registered accessors), display
// text or null without them.

// The netlist of the elaborated design.
class __fw_rt_netlist;

    // Writes the netlist when +fw_netlist=<path> is given; after a run,
    // it holds the run's diagnostics too. Returns the number of errors.
    static function int write();
        string nl;
        string keys[$];
        __fw_rt_obj by_path[string];
        int fd, nerr = __fw_rt::nerrs();
        if ($value$plusargs("fw_netlist=%s", nl)) begin
            string dk[$];
            string dseen[string];
            fd = $fopen(nl, "w");
            if (fd == 0) begin
                $display("FW-E-RT-IO: cannot write %s", nl);
                return nerr + 1;
            end
            $fwrite(fd, "{\n  \"top\": %s,\n  \"objects\": [",
                    __fw_rt_str::jstr(__fw_rt_acc::name(__fw_rt::top.nm)));
            foreach (__fw_rt::objs[i]) begin
                by_path[__fw_rt::objs[i].path] = __fw_rt::objs[i];
                keys.push_back(__fw_rt::objs[i].path);
            end
            keys.sort();
            foreach (keys[i]) $fwrite(fd, "%s\n    %s", i ? "," : "", obj_json(by_path[keys[i]]));
            $fwrite(fd, "\n  ],\n  \"nets\": [");
            keys.delete();
            foreach (__fw_rt::nl_lines[k]) keys.push_back(k);
            keys.sort();
            foreach (keys[i]) $fwrite(fd, "%s\n    %s", i ? "," : "", __fw_rt::nl_lines[keys[i]]);
            $fwrite(fd, "\n  ],\n  \"diagnostics\": [");
            foreach (__fw_rt::diags[i]) begin
                string k = {__fw_rt::diags[i].path, " ", __fw_rt::diags[i].id};
                if (dseen.exists(k)) continue;
                dseen[k] = {"{\"id\": \"", __fw_rt::diags[i].id, "\", \"path\": ",
                            __fw_rt_str::jstr(__fw_rt::diags[i].path), "}"};
                dk.push_back(k);
            end
            dk.sort();
            foreach (dk[i]) $fwrite(fd, "%s\n    %s", i ? "," : "", dseen[dk[i]]);
            $fwrite(fd, "\n  ]");
            protocols(fd);
            __fw_rt_api::write(fd);
            __fw_rt_cfg::write(fd);
            $fwrite(fd, "\n}\n");
            $fclose(fd);
        end
        return nerr;
    endfunction

    // ---- objects ----

    // A protocol specialization's name (acc's, else display text).
    static function string proto_name(__fw_rt_proto_rec r);
        return r == null ? "" : __fw_rt_acc::name(r.nm);
    endfunction

    // A component's params and param_src (params.md), through its acc
    // handle: "{}" without params, null without an accessor.
    static function void params(__fw_rt_obj o, output string pj, output string sj);
        fw_acc_component a;
        fw_acc_field f[$], s[$];
        fw_component c;
        pj = "{}";
        sj = "{}";
        if (!o.has_params) return;
        pj = "null";
        if (!$cast(c, o.h)) return;
        a = fw_acc::component(c);
        if (a == null || !a.params(f)) return;
        void'(a.param_src(s));
        pj = "{";
        foreach (f[k]) pj = {pj, k ? ", " : "", __fw_rt_str::jstr(f[k].name), ": ", f[k].text};
        pj = {pj, "}"};
        sj = "{";
        foreach (s[k]) sj = {sj, k ? ", " : "", __fw_rt_str::jstr(s[k].name), ": ",
                             __fw_rt_str::jstr(s[k].text)};
        sj = {sj, "}"};
    endfunction

    static function string obj_json(__fw_rt_obj o);
        string r = $sformatf("{\"path\": %s, \"kind\": \"%s\"", __fw_rt_str::jstr(o.path), o.kind_s());
        __fw_rt_proto_rec pr = __fw_rt_proto::rec(o.aph);
        r = {r, ", \"type\": ", __fw_rt_str::jstr(__fw_rt_acc::name(o.nm))};
        if (o.kind == __FW_K_DOMAIN)
            r = {r, ", \"params\": ", o.dheld == null ? "{}" : __fw_rt_acc::text(o.dheld)};
        if (o.kind == __FW_K_PORT) r = {r, ", \"dir\": \"", o.dir_s(), "\""};
        if (pr != null) r = {r, ", \"protocol\": ", __fw_rt_str::jstr(proto_name(pr))};
        if (pr != null && o.is_bundle())
            r = {r, ", \"role\": \"", o.kind == __FW_K_MIRROR ? "target"
                 : o.kind == __FW_K_MONITOR ? "monitor" : "initiator", "\""};
        if (o.is_signal()) r = {r, $sformatf(", \"width\": %0d", o.width)};
        if (o.kind == __FW_K_COMPONENT) begin
            string pj, sj;
            params(o, pj, sj);
            r = {r, ", \"params\": ", pj, ", \"param_src\": ", sj};
            if (o.xmap != null) r = {r, ", \"extern\": ", ext_json(o)};
        end
        return {r, dom_json(o), "}"};
    endfunction

    // The "extern" record of extern o: the parts made when its map was
    // checked, with its parameters and domain pins' attributes as text.
    static function string ext_json(__fw_rt_obj o);
        string r = o.ext_head, keys[$];
        keys = o.xmap.pnames;
        keys.sort();
        foreach (keys[i]) begin
            __fw_rt_parg_if a = o.xmap.pargs[keys[i]];
            string ty = a.__fw_is_type() ? "type" : __fw_rt_acc::name(a.__fw_nm());
            string v = a.__fw_is_type() ? __fw_rt_acc::name(a.__fw_nm())
                                        : __fw_rt_acc::literal(a.__fw_held());
            r = {r, i ? ", " : "", __fw_rt_str::jstr(keys[i]), ": {\"type\": ",
                 __fw_rt_str::jstr(ty), ", \"value\": ", __fw_rt_str::jstr(v), "}"};
        end
        return {r, o.ext_mid, dpins_json(o.xmap.dpins), "}"};
    endfunction

    // ---- domains ----

    static function string map2_json(string m[string]);
        string r = "{", cur_k = "";
        int n = 0;
        foreach (m[ky]) begin
            string kn, nm;
            __fw_rt_dom::split_key(ky, kn, nm);
            if (kn != cur_k) begin
                if (n) r = {r, "}, "};
                r = {r, __fw_rt_str::jstr(kn), ": {"};
                cur_k = kn;
                n = 0;
            end
            r = {r, n++ ? ", " : "", __fw_rt_str::jstr(nm), ": ", m[ky]};
        end
        return {r, "}}"};
    endfunction

    // The domain members of o's netlist record, each with a leading ", ".
    static function string dom_json(__fw_rt_obj o);
        string r = "";
        if (o.kind == __FW_K_DOMAIN) begin
            string ks[$], byk[string];
            r = {r, ", \"drivers\": ["};
            foreach (o.drv_keys[i]) begin
                string k = o.drv_keys[i];
                while (byk.exists(k)) k = {k, " "};
                byk[k] = {o.drv_pre[i], ", \"attr\": ", __fw_rt_acc::text(o.drv_attr[i]), "}"};
            end
            foreach (byk[k]) ks.push_back(k);
            foreach (ks[i]) r = {r, i ? ", " : "", byk[ks[i]]};
            return {r, "]"};
        end
        if (o.assoc.size()) begin
            string m[string];
            foreach (o.assoc[ky]) m[ky] = __fw_rt_str::jstr(o.assoc[ky].path);
            r = {r, ", \"assoc\": ", map2_json(m)};
        end
        if (o.kind != __FW_K_COMPONENT) return r;
        begin
            string ws[string], ks[$];
            foreach (__fw_rt_dom::waivers[i]) begin
                __fw_rt_waiver w = __fw_rt_dom::waivers[i];
                if (w.scope == o)
                    ws[{w.a.path, " ", w.b.path, " ", w.k.name(), " ", $sformatf("%0d", i)}] =
                        {"{\"kind\": ", __fw_rt_str::jstr(w.k.name()),
                         ", \"a\": ", __fw_rt_str::jstr(w.a.path),
                         ", \"b\": ", __fw_rt_str::jstr(w.b.path),
                         ", \"reason\": ", __fw_rt_str::jstr(w.reason), "}"};
            end
            if (ws.size()) begin
                foreach (ws[k]) ks.push_back(k);
                r = {r, ", \"waivers\": ["};
                foreach (ks[i]) r = {r, i ? ", " : "", ws[ks[i]]};
                r = {r, "]"};
            end
        end
        if (o.pnames.size()) begin
            string m[string];
            foreach (o.pnames[ky]) m[ky] = __fw_rt_str::jstr(o.pnames[ky]);
            r = {r, ", \"port_names\": ", map2_json(m)};
        end
        if (o.provh.size()) begin
            string m[string];
            foreach (o.provh[ky]) m[ky] = __fw_rt_acc::text(o.provh[ky]);
            r = {r, ", \"provides\": ", map2_json(m)};
        end
        return r;
    endfunction

    // The "domain_pins" member of an extern record, or "" when there are
    // none.
    static function string dpins_json(__fw_rt_dpin ps[$]);
        string by_pin[string];
        string r = ", \"domain_pins\": {";
        int n = 0;
        if (ps.size() == 0) return "";
        foreach (ps[i])
            if (!by_pin.exists(ps[i].pin))
                by_pin[ps[i].pin] = {"{\"kind\": ", __fw_rt_str::jstr(ps[i].kname),
                                     ", \"domain\": ", __fw_rt_dom::jpath(ps[i].dom),
                                     ", \"dir\": \"", ps[i].out ? "out" : "in",
                                     "\", \"attr\": ", __fw_rt_acc::text(ps[i].attr), "}"};
        foreach (by_pin[k]) r = {r, n++ ? ", " : "", __fw_rt_str::jstr(k), ": ", by_pin[k]};
        return {r, "}"};
    endfunction

    // ---- the "protocols" table ----

    static function string role_s(fw_proto_role_e r);
        case (r)
            FW_ROLE_TARGET:  return "target";
            FW_ROLE_MONITOR: return "monitor";
            default:         return "initiator";
        endcase
    endfunction

    // A parameter value as JSON: a number, else a string.
    static function string num_or_str(string v);
        int k;
        if (v.len() != 0 && $sscanf(v, "%d", k) == 1 && $sformatf("%0d", k) == v) return v;
        return __fw_rt_str::jstr(v);
    endfunction

    // params keyed by position ("0", "1", ...), from the specialization's
    // name: SV has the values of its parameters but not their names.
    static function string params_json(string n);
        string ps = __fw_rt_proto::params_of(n), r = "{", v = "";
        int depth = 0, k = 0;
        if (ps == "") return "{}";
        for (int i = 0; i <= ps.len(); i++) begin
            if (i == ps.len() || (depth == 0 && ps[i] == ",")) begin
                r = {r, k ? ", " : "", $sformatf("\"%0d\": ", k), num_or_str(v)};
                k++;
                v = "";
                continue;
            end
            if (ps[i] == "(" || ps[i] == "[" || ps[i] == "{") depth++;
            if (ps[i] == ")" || ps[i] == "]" || ps[i] == "}") depth--;
            v = {v, ps[i]};
        end
        return {r, "}"};
    endfunction

    static function string rec_json(__fw_rt_proto_rec r);
        string s, n = proto_name(r), cs[$], cj[string];
        s = {"{\"family\": ", __fw_rt_str::jstr(r.fam == null ? n : r.fam.n),
             ", \"params\": ", params_json(n),
             ", \"prefix\": ", __fw_rt_str::jstr(r.fam == null ? "" : r.fam.pfx), ", \"apis\": ["};
        if (r.req != null)
            s = {s, "{\"dir\": \"req\", \"type\": ",
                 __fw_rt_str::jstr(__fw_rt_acc::name(__fw_rt_proto::api_names[r.req])), "}"};
        if (r.rsp != null)
            s = {s, r.req != null ? ", " : "", "{\"dir\": \"rsp\", \"type\": ",
                 __fw_rt_str::jstr(__fw_rt_acc::name(__fw_rt_proto::api_names[r.rsp])), "}"};
        s = {s, "], \"bundles\": ["};
        foreach (r.bundles[i]) s = {s, i ? ", " : "", __fw_rt_str::jstr(__fw_rt_acc::name(r.bundles[i]))};
        s = {s, "], \"converters\": ["};
        foreach (r.convs[i]) begin
            __fw_rt_conv c = r.convs[i];
            string ty = __fw_rt_acc::name(c.nm);
            string j = {"{\"type\": ", __fw_rt_str::jstr(ty),
                        ", \"from\": ", __fw_rt_str::jstr(proto_name(__fw_rt_proto::rec(c.from))),
                        ", \"to\": ", __fw_rt_str::jstr(proto_name(__fw_rt_proto::rec(c.to)))};
            if (c.is_xtor) j = {j, ", \"role\": \"", role_s(c.role), "\""};
            cj[ty] = {j, "}"};
            cs.push_back(ty);
        end
        cs.sort();
        foreach (cs[i]) s = {s, i ? ", " : "", cj[cs[i]]};
        return {s, "]}"};
    endfunction

    // The protocols the design uses: those of its bundle instances and
    // its converter instances. Only when there are any.
    static function void protocols(int fd);
        __fw_rt_proto_rec used[string];
        string keys[$];
        foreach (__fw_rt::objs[i]) begin
            __fw_rt_obj o = __fw_rt::objs[i];
            __fw_rt_proto_rec r = __fw_rt_proto::rec(o.aph);
            if (r != null) used[proto_name(r)] = r;
            if (o.conv != null) begin
                __fw_rt_proto_rec f = __fw_rt_proto::rec(o.conv.from), t = __fw_rt_proto::rec(o.conv.to);
                if (f != null) used[proto_name(f)] = f;
                if (t != null) used[proto_name(t)] = t;
            end
        end
        foreach (used[k]) keys.push_back(k);
        if (keys.size() == 0) return;
        keys.sort();
        $fwrite(fd, ",\n  \"protocols\": {");
        foreach (keys[i])
            $fwrite(fd, "%s\n    %s: %s", i ? "," : "", __fw_rt_str::jstr(keys[i]), rec_json(used[keys[i]]));
        $fwrite(fd, "\n  }");
    endfunction

endclass
