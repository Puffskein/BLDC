# Run with gw_sh build_primer25k.tcl. Use paths relative to this script,
# keeping the existing ITCM $readmemh path relative to gowin_prj.
set project_dir [file dirname [file normalize [info script]]]
cd $project_dir
if {[info exists ::env(PYTHON_FOR_BUILD)]} {
    set python $::env(PYTHON_FOR_BUILD)
} elseif {$tcl_platform(platform) eq "windows"} {
    set python python
} else {
    set python python3
}
if {[catch {exec $python ../tools/prepare_primer25k.py --check 2>@1} result]} {
    puts stderr $result
    error "Fresh, checked firmware is required before synthesis."
}
puts $result
open_project e203_bldc_soc.gprj
set_option -top_module e203_primer25k_top
set_option -include_path {../rtl/core}
set_option -verilog_std sysv2017
set_option -output_base_name e203_bldc_soc
# E2 is the board oscillator input and also a CPU configuration pin.
# This option frees configuration pins; it does not disable the E203 RTL CPU.
set_option -use_cpu_as_gpio 1
set_option -timing_driven 1
# Compare the pinned settings with this tool version's defaults.
if {![info exists ::env(BLDC_PNR_DEFAULTS)] || $::env(BLDC_PNR_DEFAULTS) ne "1"} {
    set_option -place_option 1
    set_option -route_option 1
}
run all
