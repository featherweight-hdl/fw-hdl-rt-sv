// fw_hdl_macros.svh: rt-sv's expansions of the fw_hdl_pkg macros.
//
// The names, arguments and declared members are the spec's
// (fw-hdl-spec bindings/sv/fw_hdl_macros.svh). An expansion declares only
// the members the API lists plus names beginning __fw_.
//
// - `fw_component_utils: create() pushes the creator's params value and a
//   creation record, constructs the object, then attaches the record.
// - `fw_component_params[_init]: params is initialized at the start of the
//   declaring class's constructor by __fw_params_resolve(), which applies
//   defaults, the creator's value, overrides and the init function.
`ifndef FW_HDL_MACROS_SVH
`define FW_HDL_MACROS_SVH

// __fw_comp_utils: create() for T; CONV is the class's converter record
// (__fw_conv) for a transactor or abstractor, else null.
`define __fw_comp_utils(T, CONV) \
    typedef T __fw_self_t; \
    static function T create(string name, fw_component parent, \
                             params_t p = mk_params()); \
        T __fw_obj; \
        fw_hdl_pkg::__fw_rt_box #(params_t)::push(p); \
        fw_hdl_pkg::__fw_rt::begin_comp(name, parent, \
            fw_hdl_pkg::__fw_rt_name_of #(T)::make($typename(T)), CONV); \
        __fw_obj = new(); \
        fw_hdl_pkg::__fw_rt::end_comp(__fw_obj); \
        fw_hdl_pkg::__fw_rt_box #(params_t)::pop(); \
        return __fw_obj; \
    endfunction

`define fw_component_utils(T) \
    `__fw_comp_utils(T, null)

`define fw_extern_utils(T, MODULE) \
    `fw_component_utils(T) \
    virtual function string extern_module(); \
        return MODULE; \
    endfunction

`define fw_component_params \
    params_t params = __fw_params_resolve(); \
    static function params_t __fw_params_resolve(); \
        params_t __fw_p = fw_hdl_pkg::__fw_rt_params #(params_t)::resolve(mk_params()); \
        fw_hdl_pkg::__fw_rt_params #(params_t)::finish(__fw_p); \
        return __fw_p; \
    endfunction

`define fw_component_params_init(FN) \
    params_t params = __fw_params_resolve(); \
    static function params_t __fw_params_resolve(); \
        params_t __fw_p = fw_hdl_pkg::__fw_rt_params #(params_t)::resolve(mk_params()); \
        FN(__fw_p); \
        fw_hdl_pkg::__fw_rt_params #(params_t)::finish(__fw_p); \
        return __fw_p; \
    endfunction

// As the spec's: the kind's handle.
`define fw_domain_kind_utils(T) \
    static function fw_domain_kind_type get_type(); \
        return fw_domain_kind_type_of #(T)::get(); \
    endfunction

`define fw_component_param_utils(C) \
    `fw_component_utils(this_t)

// As the spec's: get_type() returns the specialization's handle; its first
// call registers the protocol (fw_rt_proto.svh). Plus __fw_family(): the
// family's record, keyed on the bare class name C (the default
// specialization), so all specializations share it.
`define fw_protocol_utils(C, REQ=fw_hdl_pkg::fw_no_api, RSP=fw_hdl_pkg::fw_no_api) \
    typedef REQ __fw_req_api; \
    typedef RSP __fw_rsp_api; \
    static function fw_protocol_type get_type(); \
        return fw_protocol_type_of #(C)::get(`"C`"); \
    endfunction \
    static function fw_hdl_pkg::__fw_rt_family __fw_family(); \
        return fw_hdl_pkg::__fw_rt_family_of #(C)::get(); \
    endfunction

`define fw_protocol_param_utils(C, REQ=fw_hdl_pkg::fw_no_api, RSP=fw_hdl_pkg::fw_no_api) \
    typedef REQ __fw_req_api; \
    typedef RSP __fw_rsp_api; \
    static function fw_protocol_type get_type(); \
        return fw_protocol_type_of #(this_t)::get(`"C`"); \
    endfunction \
    static function fw_hdl_pkg::__fw_rt_family __fw_family(); \
        return fw_hdl_pkg::__fw_rt_family_of #(C)::get(); \
    endfunction

`define fw_protocol_prefix(S) \
    localparam string __fw_prefix = S;

// As the spec's, plus __fw_conv: the class's converter record, made once
// by its static initializer under its protocol's handle, from the base
// class's static protocol() and role(). create() gives it to each
// instance, so nothing is looked up by type.
`define fw_xtor_utils(C) \
    `__fw_comp_utils(C, __fw_conv) \
    static fw_hdl_pkg::__fw_rt_conv __fw_conv = fw_hdl_pkg::__fw_rt_proto::add_conv( \
        fw_hdl_pkg::__fw_rt_name_of #(C)::make($typename(C)), protocol(), protocol(), role(), 1, fw_ctor_of #(fw_component, C)::get());

`define fw_xtor_param_utils(C) \
    `fw_xtor_utils(this_t)

`define fw_abstractor_utils(C, FROM, TO) \
    `__fw_comp_utils(C, __fw_conv) \
    static function fw_protocol_type __fw_abs_from(); \
        return FROM::get_type(); \
    endfunction \
    static function fw_protocol_type __fw_abs_to(); \
        return TO::get_type(); \
    endfunction \
    static fw_hdl_pkg::__fw_rt_conv __fw_conv = fw_hdl_pkg::__fw_rt_proto::add_conv( \
        fw_hdl_pkg::__fw_rt_name_of #(C)::make($typename(C)), FROM::get_type(), TO::get_type(), FW_ROLE_INITIATOR, 0, \
        fw_ctor_of #(fw_component, C)::get());

`define fw_abstractor_param_utils(C, FROM, TO) \
    `fw_abstractor_utils(this_t, FROM, TO)

// As the spec's, plus __fw_bundle_reg, whose initializer registers each
// instance with the protocol (fw_protocol::of answers from it).
`define fw_bundle_utils(C, PROTO) \
    typedef PROTO __fw_proto; \
    typedef __fw_proto::__fw_req_api __fw_req_api; \
    typedef __fw_proto::__fw_rsp_api __fw_rsp_api; \
    static function fw_protocol_type __fw_bundle_protocol(); \
        return PROTO::get_type(); \
    endfunction \
    bit __fw_bundle_reg = fw_hdl_pkg::__fw_rt_proto::bundle_inst(this, PROTO::get_type());

// As the spec's; the constructor registers the block with rt-sv
// (fw_rt_proc.svh), which finds its component after elaboration.
`define fw_comb(name) \
    class __fw_comb_``name implements fw_comb_if; \
        __fw_self_t __fw_p; \
        function new(__fw_self_t p); \
            __fw_p = p; \
            fw_hdl_pkg::__fw_rt_procs::add(p, this, null, `"name`"); \
        endfunction \
        virtual function void comb(); __fw_p.name(); endfunction \
    endclass \
    __fw_comb_``name __fw_comb_``name``_i = new(this);

`define fw_step(name) \
    class __fw_step_``name implements fw_step_if; \
        __fw_self_t __fw_p; \
        function new(__fw_self_t p); \
            __fw_p = p; \
            fw_hdl_pkg::__fw_rt_procs::add(p, null, this, `"name`"); \
        endfunction \
        virtual function void step(); __fw_p.name(); endfunction \
    endclass \
    __fw_step_``name __fw_step_``name``_i = new(this);

`endif // FW_HDL_MACROS_SVH
