# Run from any directory: vivado -mode batch -source scripts/create_project.tcl
set project_root [file normalize [file join [file dirname [info script]] ..]]
create_project zybo_digital_logic [file join $project_root build vivado] -part xc7z020clg400-1 -force
add_files [glob [file join $project_root rtl *.v]]
add_files -fileset constrs_1 [file join $project_root constraints zybo-z7.xdc]
set_property top zybo_demo [current_fileset]
update_compile_order -fileset sources_1
puts "Project created for Zybo Z7-20. Open the .xpr in build/vivado."
puts "Run synthesis and implementation; inspect timing, CDC, and DRC before programming."
