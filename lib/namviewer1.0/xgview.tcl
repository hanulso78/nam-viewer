# xgview.tcl - a view of xgraph's data files, the place of the xgraph program of ns-2 scripts: the sets of
# one or more files as lines on a graph (rtk::graph) with a legend, the values under the pointer, zoom with
# the wheel; the picture as PNG, SVG or PDF, the data as CSV.
#
#   package require xgview
#   xgview::open ?xgraph-argument ...?          a window of its own, as "xgraph out0.tr out1.tr -t Title"
#   xgview::view .x                              a view in a window of yours; then
#   xgview::load .x {out0.tr out1.tr -t Title}   the files and options of an xgraph command line
#   xgview::export .x file.png|.svg|.pdf|.csv / xgview::points .x 0|1 / xgview::logy .x 0|1

package require Tk 8.6-
package require tkribbon
package require tkgraph
package require xgraph

namespace eval ::xgview {
	variable palette {#3b82f6 #ef4444 #22c55e #f97316 #a855f7 #06b6d4 #eab308 #ec4899 #14b8a6 #8b5cf6
		#64748b #84cc16}
	variable windows 0
}

proc ::xgview::V {w} { return ::xgview::v[string map {. _} $w] }

proc ::xgview::open {args} {
	variable windows
	set top .xgview[incr windows]
	toplevel $top
	wm title $top "xgraph"
	wm geometry $top 900x560
	view $top.x
	pack $top.x -fill both -expand 1
	if { [llength $args] } { after idle [list ::xgview::load $top.x $args] }
	return $top.x
}

proc ::xgview::view {w args} {
	upvar #0 [V $w] S
	array set S {trace "" file "" files {} loading 0 points 0 logx 0 logy 0}
	ttk::frame $w -class XGView
	# a bar for the commands of a window of its own (an application with a ribbon hides it)
	set bar [ttk::frame $w.bar -padding {6 4}]
	ttk::checkbutton $bar.points -text "Points" -variable [V $w](points) -command [list ::xgview::Redraw $w]
	ttk::checkbutton $bar.logy -text "Log Y" -variable [V $w](logy) -command [list ::xgview::Redraw $w]
	ttk::button $bar.export -text "Export..." -style Toolbutton -command [list ::xgview::ExportChoose $w]
	pack $bar.points $bar.logy -side left -padx 4
	pack $bar.export -side right
	pack $bar -side top -fill x
	ttk::label $w.info -text "" -anchor w -padding {8 2}
	pack $w.info -side bottom -fill x
	rtk::graph $w.g -height 300 -hovertip 1 -tipformat %.6g
	$w.g legend configure -position rightmargin
	$w.g grid on
	pack $w.g -side top -fill both -expand 1
	rtk::zoomstack $w.g -wheel 1
	rtk::graphtracker $w.g on -mode x
	bind $w <Destroy> [list ::xgview::Destroyed $w %W]
	return $w
}

proc ::xgview::Destroyed {w which} {
	if { $which ne $w } return
	upvar #0 [V $w] S
	if { [info exists S(trace)] && $S(trace) ne "" } { ::XGraph::Delete $S(trace) }
	unset -nocomplain S
}

# Reads the files of an xgraph command line (its options too); an error if none of them could be read
proc ::xgview::load {w argv} {
	upvar #0 [V $w] S
	set g [::XGraph::New]
	set files [::XGraph::Args $g $argv]
	set read [list]
	set failed [list]
	foreach path $files {
		if { [catch { ::XGraph::Read $g $path }] } { lappend failed [file tail $path] } else { lappend read $path }
	}
	if { ![llength $read] } {
		::XGraph::Delete $g
		error [expr {[llength $files] ? "not read: [join $failed {, }]" : "no data file given"}]
	}
	if { $S(trace) ne "" } { ::XGraph::Delete $S(trace) }
	set S(trace) $g
	set S(files) $read
	set S(file) [lindex $read 0]
	set S(points) [expr {[::XGraph::Option $g markers] || [::XGraph::Option $g nolines]}]
	set S(logx) [::XGraph::Option $g logx]
	set S(logy) [::XGraph::Option $g logy]
	Redraw $w
	set n [llength [::XGraph::Sets $g]]
	set text "[join [lmap f $read { file tail $f }] {, }]   $n set[expr {$n == 1 ? "" : "s"}]"
	if { [llength $failed] } { append text ",  not read: [join $failed {, }]" }
	$w.info configure -text "$text   (the wheel zooms, a double click shows all)"
	return $w
}

proc ::xgview::Summary {w} {
	upvar #0 [V $w] S
	set sets [::XGraph::Sets $S(trace)]
	set points 0
	foreach s $sets { incr points [llength [lindex $s 1]] }
	return "[join [lmap f $S(files) { file tail $f }] {, }]   [llength $sets] sets, $points points"
}

proc ::xgview::points {w on} {
	upvar #0 [V $w] S
	set S(points) $on
	Redraw $w
}

proc ::xgview::logy {w on} {
	upvar #0 [V $w] S
	set S(logy) $on
	Redraw $w
}

proc ::xgview::Redraw {w} {
	upvar #0 [V $w] S
	variable palette
	set g $w.g
	$g element delete {*}[$g element names]
	if { $S(trace) eq "" } return
	set t $S(trace)
	set nolines [::XGraph::Option $t nolines]
	set i 0
	foreach s [::XGraph::Sets $t] {
		lassign $s name xs ys
		set color [lindex $palette [expr {$i % [llength $palette]}]]
		set opts [list -color $color -linewidth [expr {$nolines ? 0 : 2}] \
			-symbol [expr {$S(points) || $nolines ? "circle" : "none"}] -pixels 4]
		# a log scale has no place for zero or less
		if { $S(logy) } { set ys [lmap y $ys { expr {$y ne "" && $y > 0 ? $y : ""} }] }
		Pieces $g e$i $name $xs $ys $opts
		incr i
	}
	$g configure -title [::XGraph::Option $t title]
	$g axis configure x -title [::XGraph::Option $t xunit] -logscale $S(logx) -min "" -max ""
	$g axis configure y -title [::XGraph::Option $t yunit] -logscale $S(logy) -min "" -max ""
}

# A line on the graph in pieces, broken where a value is empty: the first piece is named in the legend
proc ::xgview::Pieces {g name label xs ys opts} {
	set k 0
	set px [list]; set py [list]
	foreach x $xs y $ys {
		if { $y eq "" } {
			if { [llength $px] } {
				$g element create $name-$k -x $px -y $py -label [expr {$k ? "" : $label}] {*}$opts
				incr k
			}
			set px [list]; set py [list]
			continue
		}
		lappend px $x; lappend py $y
	}
	if { [llength $px] || !$k } {
		$g element create $name-$k -x $px -y $py -label [expr {$k ? "" : $label}] {*}$opts
	}
}

# The graph as a picture (.png, .svg, .pdf) or the data as CSV (.csv)
proc ::xgview::export {w path} {
	upvar #0 [V $w] S
	if { $S(trace) eq "" } { error "nothing read" }
	switch -- [string tolower [file extension $path]] {
		.csv { ::XGraph::Csv $S(trace) $path }
		.svg - .pdf { $w.g export $path }
		default { $w.g export $path -scale 2 }
	}
	return $path
}

# what: png (a picture: PNG, SVG or PDF) or csv
proc ::xgview::ExportChoose {w {what png}} {
	upvar #0 [V $w] S
	if { $S(trace) eq "" } return
	set name [file rootname [file tail $S(file)]]
	if { $what eq "csv" } {
		set types {{"CSV files" {.csv}}}
		set ext .csv
	} else {
		set types {{"PNG images" {.png}} {"SVG drawings" {.svg}} {"PDF documents" {.pdf}}}
		set ext .png
	}
	set path [tk_getSaveFile -parent $w -initialdir [file dirname $S(file)] -initialfile $name$ext \
		-defaultextension $ext -filetypes $types]
	if { $path eq "" } return
	if { [catch { export $w $path } msg] } {
		$w.info configure -text "Not written: $msg"
	} else {
		$w.info configure -text "Written: [file nativename $path]"
	}
}
