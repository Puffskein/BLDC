# Gowin SUG940 set_false_path / set_max_delay / set_min_delay syntax.
# INTEGRATION TEMPLATE, not a routed-design timing sign-off.
# Source AFTER the real PLL/generated-clock constraints and endpoint map.
# No set_clock_groups -asynchronous and no clock-to-clock false paths.
# A missing map is an ERROR, never a silently empty constraint.

if {![info exists BLDC_CDC_MAP_REVIEWED] || !$BLDC_CDC_MAP_REVIEWED} {
    error "BLDC CDC: supply/review exact post-synthesis endpoint map first"
}
foreach key {bldc_sync_pairs bldc_bundle_paths} {
    if {![info exists $key]} { error "BLDC CDC: missing $key" }
}
# Each pair is {source_Q_or_input_pin first_stage_D_pin}.
# Exactly 10 control crossings in standalone bldc_cdc:
# cfg/cmd/snap req+ack (6), STOP req+ack (2), peer-reset-ready (2).
if {[llength $bldc_sync_pairs] != 10} { error "BLDC CDC: expected 10 sync pairs" }
foreach pair $bldc_sync_pairs {
    lassign $pair from_name to_name
    set from_pin [get_pins $from_name]
    set to_pin [get_pins $to_name]
    if {[llength $from_pin] != 1 || [llength $to_pin] != 1} {
        error "BLDC CDC: missing/ambiguous sync endpoint: $pair"
    }
    # Only the asynchronous launch to FIRST-stage D is excepted.
    # meta_q -> sync_q must retain ordinary local setup/hold analysis.
    set_false_path -from $from_pin -to $to_pin
}
# Each bundle is {name launch_Q_pin_list capture_D_pin_list max_delay_ns}.
# cfg: frozen B regs -> M active fields (all destinations, including fanout).
# cmd: frozen B opcode/arg -> M consuming registers.
# cfg_result / cmd_result / snapshot: M held result -> B result registers.
# Conservative initial budgets for 18/100 MHz: B->M 10 ns, M->B 55.556 ns.
# These are not measured slack. Recalculate on clock changes and confirm the
# tool's clock-latency/uncertainty accounting in the detailed timing report.
if {[llength $bldc_bundle_paths] != 5} { error "BLDC CDC: expected 5 data bundles" }
foreach path $bldc_bundle_paths {
    lassign $path name launch capture budget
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
