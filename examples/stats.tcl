# stats.tcl - the numbers of an ns-2 run without awk: reads showcase.tr (the packet trace of showcase.tcl)
# with the nstrace package and shows them with tkribbon widgets: key figures (rtk::kpi), the flows in a
# data grid (rtk::datagrid) and the throughput of the TCP flows on a graph (rtk::graph). Prints the report
# and writes the flows to showcase-flows.csv as well. Run it in MyTcl (F5), or with a tkribbon tclkit.
#
# For the whole view in a few lines:  package require nsstats; nsstats::open showcase.tr

package require tkribbon
package require tkgraph
lappend auto_path [file join [file dirname [info script]] .. lib]
package require nstrace

set dir [file dirname [file normalize [info script]]]
set t [NsTrace::Load [file join $dir showcase.tr]]

# the report as text, and a CSV file to take to a spreadsheet or a plotting tool
puts [NsTrace::Report $t]
NsTrace::Csv $t flows [file join $dir showcase-flows.csv]

wm title . "showcase.tr"
wm geometry . 980x640
set s [NsTrace::Summary $t]

# three key figures
ttk::frame .figures -padding 8
rtk::kpi .figures.sent -title Sent -value [dict get $s sent] -units packets
rtk::kpi .figures.lost -title Lost -value [format %.2f [dict get $s loss]] -units % -goodtrend down \
	-delta "[dict get $s dropped] drops" -trend up
rtk::kpi .figures.delay -title Delay -value [format %.1f [expr {[dict get $s delay] * 1000}]] -units ms \
	-caption "end to end, average"
pack .figures.sent .figures.lost .figures.delay -side left -fill x -expand 1 -padx 6
pack .figures -fill x

# the flows: one row each, the loss as a bar
rtk::datagrid .flows -rowheader 0 -stripes 1 -height 180 \
	-columns {flow sent received loss throughput delay}
foreach {id text width} {flow Flow 160 sent Sent 80 received Received 80 loss "Loss %" 140
		throughput "Throughput kb/s" 120 delay "Delay ms" 90} {
	.flows column configure $id -text $text -width $width -editable 0
}
.flows column configure loss -type progress -maximum 100 -format %.2f%%
.flows column configure throughput -format %.1f -anchor e
.flows column configure delay -format %.2f -anchor e
foreach flow [NsTrace::Flows $t] {
	set f [NsTrace::Flow $t $flow]
	.flows insert end [list "[dict get $f type] [dict get $f src] → [dict get $f dst]" [dict get $f sent] \
		[dict get $f received] [dict get $f loss] [expr {[dict get $f throughput] / 1000.0}] \
		[expr {[dict get $f delay] eq "" ? "" : [dict get $f delay] * 1000}]]
}
pack .flows -fill x -padx 8

# the TCP flows over time, 100 steps of the run
rtk::graph .g -title "TCP throughput" -hovertip 1
lassign [NsTrace::Range $t] t0 t1
set n 100
set xs [lmap i [lsearch -all [lrepeat $n x] x] { expr {$t0 + ($i + 0.5) * ($t1 - $t0) / $n} }]
foreach flow [NsTrace::Flows $t] {
	lassign $flow type src dst
	if { $type ne "tcp" } continue
	.g element create f[incr k] -x $xs -y [lmap v [NsTrace::Series $t throughput $flow $n] { expr {$v / 1000.0} }] \
		-label "$src → $dst" -symbol none -smooth monotone -area 1 -areaopacity 0.12
}
.g axis configure x -title "Time (s)"
.g axis configure y -title "kb/s" -min 0
rtk::zoomstack .g -wheel 1
pack .g -fill both -expand 1 -padx 8 -pady 8
