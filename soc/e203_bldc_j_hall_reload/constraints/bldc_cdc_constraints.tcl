# Gowin SUG940 set_false_path / set_max_delay / set_min_delay syntax.
# Optional exact-pin variant for an audited, post-synthesis map only.
# The active primer25k.sdc uses scoped patterns from Timing4; inspect with board19/review.py.
# Replace that generated block when using this variant. Do not stack them.
# No set_clock_groups -asynchronous and no clock-to-clock false paths.
# A missing map is an ERROR, never a silently empty constraint.

if {![info exists BLDC_CDC_MAP_REVIEWED] || !$BLDC_CDC_MAP_REVIEWED} {
    error "BLDC CDC: supply/review exact post-synthesis endpoint map first"
}
foreach key {bldc_sync_pairs bldc_bundle_paths} {
    if {![info exists $key]} { error "BLDC CDC: missing $key" }
}
# Each pair is {source_Q_or_input_pin first_stage_D_pin}.
# Exactly 11 control crossings at bldc_icb (including u_irq_cdc):
# cfg/cmd/snap req+ack (6), STOP req+ack (2), peer-reset-ready (2), motor level IRQ (1).
if {[llength $bldc_sync_pairs] != 11} { error "BLDC CDC: expected 11 sync pairs" }
set seen_first {}
foreach pair $bldc_sync_pairs {
    if {[llength $pair] != 2} {error "BLDC CDC: invalid control pair"}
    lassign $pair from_name to_name
    if {[lsearch -exact $seen_first $to_name] != -1} {error "BLDC CDC: duplicate first stage"}
    lappend seen_first $to_name
    set from_pin [get_pins $from_name]
    set to_pin [get_pins $to_name]
    if {[llength $from_pin] != 1 || [llength $to_pin] != 1} {
        error "BLDC CDC: missing/ambiguous sync endpoint: $pair"
    }
    # Bound only the remote launch to FIRST-stage D. Never cut both clocks.
    # Keep meta_q -> sync_q and all asynchronous controls normally timed.
    if {[regexp {/(u_req_sync|u_stop_req|u_bus_up)/meta_q_s[0-9]+/D$} $to_name]} {
        set limit 10.000
    } elseif {[regexp {/(u_ack_sync|u_stop_ack|u_motor_up|u_irq_cdc)/meta_q_s[0-9]+/D$} $to_name]} {
        set limit 50.000
    } else {
        error "BLDC CDC: review first-stage pin: $to_name"
    }
    set_max_delay -from $from_pin -to $to_pin $limit
    set_min_delay -from $from_pin -to $to_pin 0.000
}
# Each bundle is {name launch_Q_pin_list capture_D_pin_list max_delay_ns}.
# cfg: frozen B regs -> u_cfg/g_rx.data_q only.
# cmd: frozen B opcode/arg -> u_cmd/g_rx.data_q only.
# cfg_result / cmd_result / snapshot: M held result -> B result registers.
# Conservative initial budgets for 20/100 MHz: B->M 10 ns, M->B 50.000 ns.
# These are not measured slack. Recalculate on clock changes and confirm the
# tool's clock-latency/uncertainty accounting in the detailed timing report.
if {[llength $bldc_bundle_paths] != 5} { error "BLDC CDC: expected 5 data bundles" }
set names {}
foreach path $bldc_bundle_paths {
    if {[llength $path] != 4} {error "BLDC CDC: invalid bundle record"}
    lappend names [lindex $path 0]
}
if {[lsort $names] ne [lsort {cfg cmd cfg_result cmd_result snapshot}]} {
    error "BLDC CDC: missing or duplicate bundle name"
}
foreach path $bldc_bundle_paths {
    lassign $path name launch capture budget
    if {![string is double -strict $budget] || $budget > ([expr {$name in {cfg cmd} ? 10.0 : 50.000}])} {
        error "BLDC CDC: invalid delay budget"
    }
    if {[llength $launch] == 0 || [llength $capture] == 0 || $budget <= 0} {
        error "BLDC CDC: invalid bundle $name"
    }
    set from_pins [get_pins $launch]
    set to_pins [get_pins $capture]
    if {[llength $from_pins] != [llength $launch] || [llength $to_pins] != [llength $capture]} {
        error "BLDC CDC: incomplete bundle mapping $name"
    }
    set_max_delay -from $from_pins -to $to_pins $budget
    set_min_delay -from $from_pins -to $to_pins 0.0
}
# Deliberately no reset/Break exceptions here. Their actual asynchronous
# primitive pins, recovery/removal checks and board-level delay limits are
# separate integration work; do not false-path all resets or all outputs.
