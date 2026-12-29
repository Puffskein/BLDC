# Run with gw_sh build_primer25k.tcl. Use paths relative to this script,
# keeping the existing ITCM $readmemh path relative to board19.
set project_dir [file dirname [file normalize [info script]]]
cd $project_dir
if {[info exists ::env(PYTHON_FOR_BUILD)]} {
    set python $::env(PYTHON_FOR_BUILD)
} elseif {$tcl_platform(platform) eq "windows"} {
    set python python
} else {
    set python python3
}
if {[catch {exec $python -B ../tools/check_board.py 2>@1} result]} {
    puts stderr $result
    error "Fresh, checked firmware is required before synthesis."
}
puts $result
set gprj [open e203_bldc_drive_2_1_tune.gprj r]
set xml [read $gprj]
close $gprj
if {![regexp {<Device name="([^"]+)" pn="([^"]+)"} $xml -> dev pn]} {
    error "Missing Gowin device"
}
set_device -name $dev $pn
set file_count 0
foreach line [split $xml "\n"] {
    if {[regexp {<File path="([^"]+)" type="[^"]+" enable="1"} $line -> src]} {
        add_file $src
        incr file_count
    }
}
if {$file_count != 162} {error "Expected 160 design files and 2 constraints"}
puts "Loaded $file_count files for $dev $pn"
set_option -top_module e203_primer25k_top
set_option -include_path {../rtl/core;../rtl/bldc}
set_option -verilog_std sysv2017
set_option -output_base_name e203_bldc_drive_2_1_tune
# E2 is the board oscillator input and also a CPU configuration pin.
# This option frees configuration pins; it does not disable the E203 RTL CPU.
set_option -use_cpu_as_gpio 1
set_option -timing_driven 1
set_option -place_option 1
set_option -route_option 1
run all
