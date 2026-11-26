// fw_rt_util.svh: rt-sv string helpers. Included inside fw_hdl_pkg.
//
// - __fw_rt_str::tn() turns a simulator $typename() into the netlist's
//   canonical type spelling (fw-hdl-spec semantics/netlist.schema.json).
//   It is written against Verilator's $typename output and gives display
//   text only (netlist.md, "Type text at run time is informative").
// - __fw_rt_name_of #(T): a type's name, held per type; display text in
//   the core, acc's spelling in the netlist writer (fw_rt_netlist.svh). Values
//   are never read through %p.

class __fw_rt_str;

    static function bit is_id_start(byte c);
        return (c >= "a" && c <= "z") || (c >= "A" && c <= "Z") || c == "_";
    endfunction

    static function bit is_digit(byte c);
        return c >= "0" && c <= "9";
    endfunction

    static function bit is_id_char(byte c);
        return is_id_start(c) || is_digit(c) || c == "$";
    endfunction

    static function bit is_lit_char(byte c);
        return is_digit(c) || (c >= "a" && c <= "f") || (c >= "A" && c <= "F")
            || c == "_" || c == "x" || c == "X" || c == "z" || c == "Z" || c == "?";
    endfunction

    static function string chr(byte c);
        string s = " ";
        s[0] = c;
        return s;
    endfunction

    static function string replace_char(string s, byte from, byte to);
        string r = s;
        for (int i = 0; i < r.len(); i++)
            if (r[i] == from) r[i] = to;
        return r;
    endfunction

    // JSON string literal.
    static function string jstr(string s);
        string r = "\"";
        for (int i = 0; i < s.len(); i++) begin
            if (s[i] == "\"" || s[i] == "\\") r = {r, "\\", chr(s[i])};
            else r = {r, chr(s[i])};
        end
        return {r, "\""};
    endfunction

    // The digits of a based literal (base h, d, o or b) as unsigned decimal.
    // ok is 0 when the value has x/z bits or does not fit in 64 bits.
    static function string lit_to_dec(byte base, string digits, output bit ok);
        longint unsigned v = 0;
        int sh;
        ok = 1;
        case (base)
            "h", "H": sh = 4;
            "o", "O": sh = 3;
            "b", "B": sh = 1;
            default:  sh = 0;
        endcase
        for (int i = 0; i < digits.len(); i++) begin
            byte c = digits[i];
            int d;
            if (c == "_") continue;
            if (is_digit(c)) d = c - "0";
            else if (c >= "a" && c <= "f") d = c - "a" + 10;
            else if (c >= "A" && c <= "F") d = c - "A" + 10;
            else begin ok = 0; return ""; end
            if (sh == 0) begin
                if (v > 64'd1844674407370955161) begin ok = 0; return ""; end
                v = v * 10 + d;
            end else begin
                if ((v >> (64 - sh)) != 0) begin ok = 0; return ""; end
                v = (v << sh) | longint'(d);
            end
        end
        return $sformatf("%0d", v);
    endfunction

    // The canonical type spelling of a $typename() result:
    // - the text from the first top-level " extends " on is dropped;
    // - "class ", "struct ", "enum " and "union " keywords are dropped;
    // - package and class-scope qualifiers ("pkg::") are dropped;
    // - based literals (8'hff) become unsigned decimal (255).
    static function string tn(string raw);
        string s = raw;
        string out = "";
        int depth = 0;
        int i;
        for (i = 0; i < s.len(); i++) begin
            byte c = s[i];
            if (c == "(" || c == "{" || c == "[") depth++;
            else if (c == ")" || c == "}" || c == "]") depth--;
            else if (depth == 0 && c == " " && s.substr(i, i + 8) == " extends ") begin
                s = s.substr(0, i - 1);
                break;
            end
        end
        i = 0;
        while (i < s.len()) begin
            byte c = s[i];
            if (c == "\"") begin
                int j = i + 1;
                while (j < s.len() && s[j] != "\"") begin
                    if (s[j] == "\\") j++;
                    j++;
                end
                out = {out, s.substr(i, j)};
                i = j + 1;
            end else if (is_id_start(c)) begin
                int j = i;
                string id;
                while (j < s.len() && is_id_char(s[j])) j++;
                id = s.substr(i, j - 1);
                if (j + 1 < s.len() && s[j] == ":" && s[j+1] == ":") begin
                    i = j + 2;
                    continue;
                end
                if ((id == "class" || id == "struct" || id == "enum" || id == "union")
                        && j < s.len() && s[j] == " ") begin
                    i = j + 1;
                    continue;
                end
                out = {out, id};
                i = j;
            end else if (is_digit(c)) begin
                int j = i;
                while (j < s.len() && is_digit(s[j])) j++;
                if (j + 1 < s.len() && s[j] == "'") begin
                    int k = j + 1;
                    int m;
                    byte b;
                    bit ok;
                    string dec;
                    if (s[k] == "s" || s[k] == "S") k++;
                    b = s[k];
                    k++;
                    m = k;
                    while (m < s.len() && is_lit_char(s[m])) m++;
                    dec = lit_to_dec(b, s.substr(k, m - 1), ok);
                    out = {out, ok ? dec : s.substr(i, m - 1)};
                    i = m;
                end else begin
                    out = {out, s.substr(i, j - 1)};
                    i = j;
                end
            end else begin
                out = {out, chr(c)};
                i++;
            end
        end
        return out;
    endfunction

endclass

// ---- Names for reporting ----
//
// A type's name, held per type: the core uses only its display text (from
// $typename; messages, diagnostic paths). The netlist writer (fw_rt_netlist.svh)
// asks acc for the canonical spelling, matching the holder's type.

virtual class __fw_rt_name;
    string raw;                         // $typename text
    // The display text.
    function string display();
        return __fw_rt_str::tn(raw);
    endfunction
endclass

// The name of type T (one holder per T).
class __fw_rt_name_of #(type T = int) extends __fw_rt_name;
    static function __fw_rt_name make(string r);
        static __fw_rt_name_of #(T) inst;
        if (inst == null) begin
            inst = new;
            inst.raw = r;
        end
        return inst;
    endfunction
endclass
