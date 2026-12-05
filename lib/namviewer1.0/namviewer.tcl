# namviewer.tcl - a viewer of ns-2's animation traces (.nam files): the network, the packets moving on its
# links in the colors of their flows, the queues and the drops, played like a video.
#
#   package require namviewer
#   namviewer::open ?file.nam?               a window of its own
#   namviewer::viewer .v ?-file f? ?-theme light|dark?   a viewer in a window of yours; then
#   namviewer::load .v file / play / pause / seek .v time / rate .v simSecondsPerSecond / fit .v / export .v file.png
#
# It draws on rtk::canvas2d where that is (tkribbon's antialiased canvas, with transparency and glow), else
# on Tk's canvas.

package require Tk 8.6-
package require tkribbon
package require tkgraph
package require namtrace

namespace eval ::namviewer {
	variable themes {
		light {bg #f7f8fa grid #e9ecf1 link #c3cad5 linkdown #e5484d node #ffffff nodeline #3d4a5c
			text #2b3440 dim #8a94a3 queue #f2a93b bar #c9d2de drop #e5484d head #2f6fed panel #ffffff}
		dark {bg #1b1d21 grid #24272d link #474e5a linkdown #ff6369 node #2a2d33 nodeline #c4ccd8
			text #e3e7ee dim #7d8796 queue #f5b14c bar #3b414c drop #ff6369 head #5b8cff panel #23262b}
	}
	# the colors ns-2 scripts name, in softer tones
	variable named {
		black #3d4a5c blue #3b82f6 red #ef4444 green #22c55e yellow #eab308 orange #f97316 purple #a855f7
		magenta #d946ef cyan #06b6d4 brown #a16207 gray #8a94a3 grey #8a94a3 pink #ec4899 navy #1e3a8a
		gold #ca8a04 violet #8b5cf6 white #ffffff darkgreen #15803d
	}
	# the flows without a color of the trace
	variable palette {#3b82f6 #ef4444 #22c55e #f97316 #a855f7 #06b6d4 #eab308 #ec4899 #14b8a6 #8b5cf6}
	variable windows 0
}

# ------------------------------------------------------------------ the window

proc ::namviewer::open {{path ""}} {
	variable windows
	set top .namviewer[incr windows]
	toplevel $top
	wm title $top "NAM Viewer"
	wm geometry $top 1000x680
	viewer $top.v
	pack $top.v -fill both -expand 1
	if { $path ne "" } {
		load $top.v $path
	}
	return $top.v
}

proc ::namviewer::viewer {w args} {
	variable themes
	array set opt {-file "" -theme "" -renderer auto -openstats ""}
	array set opt $args
	upvar #0 [V $w] S
	array set S {
		trace "" time 0.0 rate 0.0 playing 0 timer "" last 0 zoom 1.0 panx 0.0 pany 0.0
		pos {} file "" pool {} used 0 drops {} dragging 0 tipItem "" sel "" loading 0 cancel 0
		showRange 0 showGraphs 0 graph throughput mobile 0 wireless 0 summary "" gser {} gmeta {}
	}
	set S(theme) [expr {$opt(-theme) ne "" ? $opt(-theme) : [ThemeGuess]}]
	set S(c) [dict get $themes $S(theme)]
	# tkribbon's antialiased canvas where it can draw (Direct2D, or Cairo on Linux); -renderer tk for Tk's
	set S(openstats) $opt(-openstats)
	set S(fancy) 0
	if { $opt(-renderer) ne "tk" && ![catch { package require tkcanvas2d }]
		&& ![catch { ::rtk::canvas2d::available why } ok] && $ok } {
		set S(fancy) 1
	}

	ttk::frame $w -class NamViewer
	set bar [ttk::frame $w.bar -padding {6 4}]
	ttk::button $bar.open -text "Open..." -command [list ::namviewer::Choose $w] -style Toolbutton
	ttk::separator $bar.s1 -orient vertical
	ttk::button $bar.start -text "⏮" -width 3 -command [list ::namviewer::seek $w start] -style Toolbutton
	ttk::button $bar.back -text "◀◀" -width 4 -command [list ::namviewer::Step $w -1] -style Toolbutton
	ttk::button $bar.play -text "▶ Play" -width 8 -command [list ::namviewer::toggle $w] -style Toolbutton
	ttk::button $bar.fwd -text "▶▶" -width 4 -command [list ::namviewer::Step $w 1] -style Toolbutton
	ttk::label $bar.speedl -text "Speed"
	ttk::combobox $bar.speed -width 9 -state readonly \
		-values {"0.01 s/s" "0.02 s/s" "0.05 s/s" "0.1 s/s" "0.2 s/s" "0.5 s/s" "1 s/s" "2 s/s" "5 s/s" "10 s/s"}
	bind $bar.speed <<ComboboxSelected>> [list ::namviewer::SpeedChosen $w]
	ttk::label $bar.time -text "" -width 26 -anchor e -font TkFixedFont
	ttk::separator $bar.s2 -orient vertical
	ttk::button $bar.fit -text "Fit" -command [list ::namviewer::fit $w] -style Toolbutton
	ttk::button $bar.theme -text "◐" -width 3 -command [list ::namviewer::ToggleTheme $w] -style Toolbutton
	ttk::button $bar.png -text "PNG..." -command [list ::namviewer::ExportChoose $w] -style Toolbutton
	ttk::button $bar.stats -text "Stats" -command [list ::namviewer::OpenStats $w] -style Toolbutton -state disabled
	pack $bar.open $bar.s1 $bar.start $bar.back $bar.play $bar.fwd -side left -padx 1
	pack $bar.s1 -fill y -padx 4
	pack $bar.speedl -side left -padx {10 3}
	pack $bar.speed -side left
	ttk::checkbutton $bar.graphs -text "Graphs" -variable [V $w](showGraphs) -style Toolbutton \
		-command [list ::namviewer::ShowGraphs $w]
	ttk::checkbutton $bar.range -text "Range" -variable [V $w](showRange) -style Toolbutton \
		-command [list ::namviewer::Redraw $w]
	pack $bar.png $bar.stats $bar.theme $bar.fit $bar.range $bar.graphs $bar.s2 -side right -padx 1
	pack $bar.s2 -fill y -padx 4
	pack $bar.time -side right -padx 6

	# the network over the graphs, the line between them to be dragged
	ttk::panedwindow $w.pw -orient vertical
	if { $S(fancy) } {
		::rtk::canvas2d $w.c -highlightthickness 0 -background [C $w bg] -height 200
	} else {
		canvas $w.c -highlightthickness 0 -background [C $w bg] -height 200
	}
	canvas $w.tl -height 54 -highlightthickness 0 -background [C $w panel]
	ttk::label $w.info -text "" -anchor w -padding {8 2}
	# the graphs of the flows, under the network when shown
	ttk::frame $w.gf
	set gb [ttk::frame $w.gf.bar -padding {8 4}]
	rtk::segmented $gb.kind -variable [V $w](graph) -command [list ::namviewer::DrawGraph $w]
	foreach {kind text} {throughput Throughput delay Delay queue Queues drops Drops} { $gb.kind add $kind -text $text }
	ttk::label $gb.hint -text "A click on the graph goes to that time; the wheel zooms"
	pack $gb.kind -side left
	pack $gb.hint -side right -padx 6
	# tkribbon's graph: antialiased, with the values under the pointer
	rtk::graph $w.g -height 170 -hovertip 0 -animate 0 -tipformat %.4g
	$w.g legend configure -position rightmargin
	$w.g grid on
	rtk::zoomstack $w.g -wheel 1
	rtk::graphtracker $w.g on -mode x
	pack $gb -side top -fill x
	pack $w.g -in $w.gf -side top -fill both -expand 1
	bind $w.g <ButtonPress-1> +[list set [V $w](gpress) %x]
	bind $w.g <ButtonRelease-1> +[list ::namviewer::GraphAt $w %x %y]
	pack $bar -side top -fill x
	pack $w.info -side bottom -fill x
	pack $w.tl -side bottom -fill x
	pack $w.pw -side top -fill both -expand 1
	$w.pw add $w.c -weight 3

	bind $w.c <Configure> [list ::namviewer::Resized $w]
	bind $w.tl <Configure> [list ::namviewer::DrawTimeline $w]
	bind $w.tl <Button-1> [list ::namviewer::TimelineAt $w %x 1]
	bind $w.tl <B1-Motion> [list ::namviewer::TimelineAt $w %x 0]
	bind $w.c <MouseWheel> [list ::namviewer::Wheel $w %x %y %D]
	bind $w.c <Button-4> [list ::namviewer::Wheel $w %x %y 120]
	bind $w.c <Button-5> [list ::namviewer::Wheel $w %x %y -120]
	bind $w.c <ButtonPress-1> [list ::namviewer::PanStart $w %x %y]
	bind $w.c <B1-Motion> [list ::namviewer::PanMove $w %x %y]
	bind $w.c <Double-Button-1> [list ::namviewer::fit $w]
	bind $w.c <Motion> [list ::namviewer::Hover $w %x %y]
	bind $w.c <Leave> [list ::namviewer::TipHide $w]
	bind $w <Destroy> [list ::namviewer::Destroyed $w %W]
	foreach k {<space> <Left> <Right> <Home> <End>} cmd {toggle {Step %W -1} {Step %W 1} {seek %W start} {seek %W end}} {
		bind $w.c $k [list ::namviewer::Key $w $k]
	}
	focus $w.c
	Theme $w

	if { $opt(-file) ne "" } { load $w $opt(-file) }
	return $w
}

proc ::namviewer::V {w} { return ::namviewer::v[string map {. _} $w] }

proc ::namviewer::C {w name} {
	upvar #0 [V $w] S
	return [dict get $S(c) $name]
}

# dark if the window's background is
proc ::namviewer::ThemeGuess {} {
	set bg [ttk::style lookup . -background]
	if { $bg eq "" } { return light }
	if { [catch { winfo rgb . $bg } rgb] } { return light }
	lassign $rgb r g b
	return [expr {($r + $g + $b) / 3 < 32768 ? "dark" : "light"}]
}

proc ::namviewer::Destroyed {w which} {
	if { $which ne $w } return
	upvar #0 [V $w] S
	if { [info exists S(timer)] } { after cancel $S(timer) }
	if { [info exists S(trace)] && $S(trace) ne "" } { catch { ::NamTrace::Delete $S(trace) } }
	catch { destroy $w.tip }
	unset -nocomplain S
}

proc ::namviewer::Key {w key} {
	switch -- $key {
		<space> { toggle $w }
		<Left> { Step $w -1 }
		<Right> { Step $w 1 }
		<Home> { seek $w start }
		<End> { seek $w end }
	}
}

# ------------------------------------------------------------------ commands

proc ::namviewer::load {w path} {
	upvar #0 [V $w] S
	if { $S(loading) } return
	pause $w
	if { $S(trace) ne "" } { ::NamTrace::Delete $S(trace); set S(trace) "" }
	set S(file) ""
	set S(summary) ""
	Empty $w
	# a bar of the part read, and a button to stop
	set c $w.c
	set W [winfo width $c]
	set H [winfo height $c]
	$c delete all
	set cx [expr {$W / 2}]
	set cy [expr {$H / 2}]
	$c create text $cx [expr {$cy - 24}] -text "Reading [file tail $path]" -fill [C $w text] \
		-font {TkDefaultFont 11}
	$c create rectangle [expr {$cx - 160}] [expr {$cy - 4}] [expr {$cx + 160}] [expr {$cy + 4}] \
		-fill [C $w grid] -outline "" -tags progressbg
	$c create rectangle [expr {$cx - 160}] [expr {$cy - 4}] [expr {$cx - 160}] [expr {$cy + 4}] \
		-fill [C $w head] -outline "" -tags progress
	ttk::button $c.cancel -text "Cancel" -command [list set [V $w](cancel) 1]
	place $c.cancel -x $cx -y [expr {$cy + 30}] -anchor center
	foreach b {open start back play fwd} { $w.bar.$b state disabled }
	set S(loading) 1
	set S(cancel) 0
	set ok [catch { ::NamTrace::Load $path [list ::namviewer::Progress $w] } trace opts]
	if { ![winfo exists $w] } {
		if { !$ok } { ::NamTrace::Delete $trace }
		return
	}
	set S(loading) 0
	destroy $c.cancel
	foreach b {open start back play fwd} { $w.bar.$b state !disabled }
	if { $ok } {
		Empty $w
		if { $S(cancel) } {
			$w.info configure -text "Not read: stopped"
			return ""
		}
		$w.info configure -text "Not read: $trace"
		return -options $opts $trace
	}
	set S(trace) $trace
	set S(file) $path
	# the packet trace of the same run, for its statistics
	$w.bar.stats configure -state [expr {[file exists [file rootname $path].tr] ? "normal" : "disabled"}]
	set S(pos) [::NamTrace::Layout $S(trace)]
	set S(wireless) [::NamTrace::Wireless $S(trace)]
	set S(mobile) [::NamTrace::Mobile $S(trace)]
	lassign [::NamTrace::Range $S(trace)] t0 t1
	set S(time) $t0
	# about 20 seconds for the whole trace
	set S(rate) [NiceRate [expr {max(1e-4, ($t1 - $t0) / 20.0)}]]
	$w.bar.speed set [RateText $S(rate)]
	set i [::NamTrace::Info $S(trace)]
	set S(summary) "[file tail $path]   [dict get $i nodes] nodes"
	if { $S(wireless) } {
		append S(summary) " (wireless[expr {$S(mobile) ? ", moving" : ""}])"
	} else {
		append S(summary) ", [dict get $i links] links"
	}
	append S(summary) ", [dict get $i packets] packets"
	if { [dict get $i broadcasts] } { append S(summary) ", [dict get $i broadcasts] broadcasts" }
	append S(summary) ", [dict get $i drops] drops"
	if { $S(wireless) && [::NamTrace::Radius $S(trace)] > 0 } {
		$w.bar.range state !disabled
	} else {
		$w.bar.range state disabled
	}
	set S(colors) [dict create]
	dict for {attr color} [::NamTrace::Colors $S(trace)] {
		dict set S(colors) $attr [Color $color]
	}
	catch { wm title [winfo toplevel $w] "[file tail $path] - NAM Viewer" }
	set S(zoom) 1.0
	set S(panx) 0.0
	set S(pany) 0.0
	BuildScene $w
	DrawTimeline $w
	DrawGraph $w
	Frame $w
	return $S(trace)
}

# The part of the file read: the bar grows; Cancel stops the reading
proc ::namviewer::Progress {w part} {
	if { ![winfo exists $w] } { error "closed" }
	upvar #0 [V $w] S
	$w.info configure -text [format "Reading... %d%%" [expr {int($part * 100)}]]
	set c $w.c
	lassign [$c coords progressbg] x0 y0 x1 y1
	if { $x0 ne "" } { $c coords progress $x0 $y0 [expr {$x0 + ($x1 - $x0) * $part}] $y1 }
	update
	if { ![winfo exists $w] } { error "closed" }
	if { $S(cancel) } { error "stopped" }
}

proc ::namviewer::Redraw {w} {
	upvar #0 [V $w] S
	if { $S(trace) eq "" || $S(loading) } return
	BuildScene $w
	Frame $w
}

proc ::namviewer::play {w} {
	upvar #0 [V $w] S
	if { $S(trace) eq "" || $S(playing) } return
	lassign [::NamTrace::Range $S(trace)] t0 t1
	if { $S(time) >= $t1 } { set S(time) $t0 }
	set S(playing) 1
	set S(last) [clock milliseconds]
	$w.bar.play configure -text "⏸ Pause"
	Tick $w
}

proc ::namviewer::pause {w} {
	upvar #0 [V $w] S
	set S(playing) 0
	after cancel $S(timer)
	if { [winfo exists $w.bar.play] } { $w.bar.play configure -text "▶ Play" }
}

proc ::namviewer::toggle {w} {
	upvar #0 [V $w] S
	if { $S(playing) } { pause $w } else { play $w }
}

proc ::namviewer::seek {w time} {
	upvar #0 [V $w] S
	if { $S(trace) eq "" } return
	lassign [::NamTrace::Range $S(trace)] t0 t1
	if { $time eq "start" } { set time $t0 }
	if { $time eq "end" } { set time $t1 }
	set S(time) [expr {min($t1, max($t0, double($time)))}]
	Frame $w
}

proc ::namviewer::rate {w {rate ""}} {
	upvar #0 [V $w] S
	if { $rate ne "" } {
		set S(rate) [expr {double($rate)}]
		$w.bar.speed set [RateText $S(rate)]
	}
	return $S(rate)
}

proc ::namviewer::time {w} {
	upvar #0 [V $w] S
	return $S(time)
}

proc ::namviewer::fit {w} {
	upvar #0 [V $w] S
	set S(zoom) 1.0
	set S(panx) 0.0
	set S(pany) 0.0
	BuildScene $w
	Frame $w
}

# A PNG of the network as it is drawn: by rtk::canvas2d, or by Img's window format
proc ::namviewer::export {w path} {
	upvar #0 [V $w] S
	if { $S(fancy) && ![catch { $w.c export $path -scale 2 }] } { return $path }
	update idletasks
	if { [catch { package require img::window }] } {
		error "saving a picture needs the Img package (img::window)"
	}
	set img [image create photo -format window -data $w.c]
	try {
		$img write $path -format png
	} finally {
		image delete $img
	}
	return $path
}

proc ::namviewer::Choose {w} {
	set path [tk_getOpenFile -parent $w -title "Open a NAM trace" \
		-filetypes {{"NAM traces" {.nam}} {"All files" *}}]
	if { $path ne "" } { load $w $path }
}

# The statistics of the packet trace written beside the animation trace (the .tr of the same run)
proc ::namviewer::OpenStats {w} {
	upvar #0 [V $w] S
	set tr [file rootname $S(file)].tr
	if { ![file exists $tr] } return
	if { $S(openstats) ne "" } {
		uplevel #0 [list {*}$S(openstats) $tr]
	} else {
		package require nsstats
		::nsstats::open $tr
	}
}

proc ::namviewer::ExportChoose {w} {
	upvar #0 [V $w] S
	set name [expr {$S(file) ne "" ? "[file rootname [file tail $S(file)]].png" : "network.png"}]
	set path [tk_getSaveFile -parent $w -title "Save a picture" -initialfile $name \
		-defaultextension .png -filetypes {{"PNG images" {.png}}}]
	if { $path eq "" } return
	if { [catch { export $w $path } msg] } {
		tk_messageBox -parent $w -icon error -title "NAM Viewer" -message $msg
	}
}

proc ::namviewer::Step {w dir} {
	upvar #0 [V $w] S
	if { $S(trace) eq "" } return
	pause $w
	# a tenth of a second of playing
	seek $w [expr {$S(time) + $dir * $S(rate) * 0.1}]
}

proc ::namviewer::SpeedChosen {w} {
	upvar #0 [V $w] S
	set S(rate) [lindex [$w.bar.speed get] 0]
}

proc ::namviewer::NiceRate {r} {
	foreach v {0.0001 0.0002 0.0005 0.001 0.002 0.005 0.01 0.02 0.05 0.1 0.2 0.5 1 2 5 10 20 50 100} {
		if { $v >= $r } { return $v }
	}
	return 100
}

proc ::namviewer::RateText {r} {
	return "[expr {$r >= 1 ? int($r) : $r}] s/s"
}

proc ::namviewer::ToggleTheme {w} {
	upvar #0 [V $w] S
	variable themes
	set S(theme) [expr {$S(theme) eq "light" ? "dark" : "light"}]
	set S(c) [dict merge [dict get $themes $S(theme)] [expr {[info exists S(tint)] ? $S(tint) : {}}]]
	# the tkribbon widgets of the viewer (the graph) in the same light or dark, the rest of the program as it is
	catch { rtk::themescope $w [expr {$S(theme) eq "light" ? "light" : "darkgray"}] }
	Theme $w
	BuildScene $w
	DrawTimeline $w
	DrawGraph $w
	Frame $w
}

# The network in light or dark, with some colors of a theme of the program over those of the viewer: a dict of
# bg, grid, panel, text, dim, node, nodeline, link, head (any of them; {} for the viewer's own)
proc ::namviewer::tint {w mode {colors {}}} {
	upvar #0 [V $w] S
	variable themes
	set S(tint) $colors
	set S(theme) $mode
	set S(c) [dict merge [dict get $themes $mode] $colors]
	Theme $w
	if { $S(trace) eq "" || $S(loading) } { catch { Empty $w }; return }
	BuildScene $w
	DrawTimeline $w
	DrawGraph $w
	Frame $w
}

proc ::namviewer::Theme {w} {
	$w.c configure -background [C $w bg]
	$w.tl configure -background [C $w panel]
}

proc ::namviewer::Color {name} {
	variable named
	set n [string tolower $name]
	if { [dict exists $named $n] } { return [dict get $named $n] }
	if { [catch { winfo rgb . $name }] } { return #8a94a3 }
	return $name
}

proc ::namviewer::FlowColor {w attr} {
	upvar #0 [V $w] S
	variable palette
	if { [dict exists $S(colors) $attr] } { return [dict get $S(colors) $attr] }
	if { [string is integer -strict $attr] } { return [lindex $palette [expr {$attr % [llength $palette]}]] }
	return [lindex $palette 0]
}

# a color part of the way to another: for fading without transparency
proc ::namviewer::Mix {c1 c2 f} {
	lassign [winfo rgb . $c1] r1 g1 b1
	lassign [winfo rgb . $c2] r2 g2 b2
	return [format #%02x%02x%02x [expr {int(($r1 + ($r2 - $r1) * $f) / 257)}] \
		[expr {int(($g1 + ($g2 - $g1) * $f) / 257)}] [expr {int(($b1 + ($b2 - $b1) * $f) / 257)}]]
}

# ------------------------------------------------------------------ playing

proc ::namviewer::Tick {w} {
	upvar #0 [V $w] S
	if { ![info exists S(playing)] || !$S(playing) } return
	set now [clock milliseconds]
	set dt [expr {min(0.1, ($now - $S(last)) / 1000.0)}]
	set S(last) $now
	lassign [::NamTrace::Range $S(trace)] t0 t1
	set S(time) [expr {$S(time) + $dt * $S(rate)}]
	if { $S(time) >= $t1 } {
		set S(time) $t1
		Frame $w
		pause $w
		return
	}
	Frame $w
	set spent [expr {[clock milliseconds] - $now}]
	set S(timer) [after [expr {max(1, 16 - $spent)}] [list ::namviewer::Tick $w]]
}

# ------------------------------------------------------------------ the scene: nodes and links

# pixels of a place of the layout
proc ::namviewer::Px {w x y} {
	upvar #0 [V $w] S
	return [list [expr {$S(ox) + $x * $S(scale)}] [expr {$S(oy) + $y * $S(scale)}]]
}

proc ::namviewer::Resized {w} {
	upvar #0 [V $w] S
	if { $S(loading) } return
	if { $S(trace) eq "" } { Empty $w; return }
	BuildScene $w
	Frame $w
}

proc ::namviewer::Empty {w} {
	set c $w.c
	$c delete all
	set W [winfo width $c]
	set H [winfo height $c]
	$c create text [expr {$W / 2}] [expr {$H / 2 - 12}] -text "Open a .nam file" \
		-fill [C $w dim] -font {TkDefaultFont 14}
	$c create text [expr {$W / 2}] [expr {$H / 2 + 14}] -fill [C $w dim] \
		-text "the animation trace ns-2 writes with \$ns namtrace-all"
}

proc ::namviewer::BuildScene {w} {
	upvar #0 [V $w] S
	set c $w.c
	$c delete all
	set S(pool) {}
	set S(used) 0
	set S(dropItems) {}
	array unset ::namviewer::item$w
	if { $S(trace) eq "" } { Empty $w; return }
	set W [winfo width $c]
	set H [winfo height $c]
	if { $W < 50 || $H < 50 } return

	# the scale: the layout fills the window, links not longer than 260 pixels; a wireless world fills it
	set xs {}; set ys {}
	dict for {id p} $S(pos) { lappend xs [lindex $p 0]; lappend ys [lindex $p 1] }
	set box [::NamTrace::WorldBox $S(trace)]
	if { $box ne "" } {
		lassign $box bx0 by0 bx1 by1
		lappend xs $bx0 $bx1
		lappend ys $by0 $by1
	}
	if { ![llength $xs] } { lappend xs 0; lappend ys 0 }
	set x0 [tcl::mathfunc::min {*}$xs]; set x1 [tcl::mathfunc::max {*}$xs]
	set y0 [tcl::mathfunc::min {*}$ys]; set y1 [tcl::mathfunc::max {*}$ys]
	# the margin for the labels, less of it in a short window
	set m [expr {$S(wireless) ? 30 : max(24, min(70, min($W, $H) * 0.16))}]
	set sx [expr {$x1 > $x0 ? ($W - 2 * $m) / ($x1 - $x0) : 1e9}]
	set sy [expr {$y1 > $y0 ? ($H - 2 * $m) / ($y1 - $y0) : 1e9}]
	set base [expr {$S(wireless) ? min($sx, $sy) : min($sx, $sy, 260.0)}]
	if { $base >= 1e9 } { set base 200.0 }
	set S(scale) [expr {$base * $S(zoom)}]
	set S(ox) [expr {$W / 2.0 - ($x0 + $x1) / 2.0 * $S(scale) + $S(panx)}]
	set S(oy) [expr {$H / 2.0 - ($y0 + $y1) / 2.0 * $S(scale) + $S(pany)}]
	# the size of the nodes and packets with the zoom, within reason; smaller in a wireless network
	set big [expr {$S(wireless) ? 11.0 : 16.0}]
	set S(r) [expr {max(7.0, min(22.0, $big * sqrt($S(zoom))))}]
	# nodes not wider than a fifth of a short link, so they keep apart
	if { !$S(wireless) } { set S(r) [expr {max(min(7.0, $S(scale) * 0.22), min($S(r), $S(scale) * 0.2))}] }
	# the links thinner where they are short (a big network)
	set S(lane) [expr {max(min(3.0, max(1.2, $S(scale) * 0.045)), min(7.0, 5.0 * sqrt($S(zoom)), $S(scale) * 0.045))}]

	# a faint grid
	set g [expr {max(20, int($S(scale) / 4))}]
	for {set x [expr {int($S(ox)) % $g}]} {$x < $W} {incr x $g} {
		$c create line $x 0 $x $H -fill [C $w grid] -tags grid
	}
	for {set y [expr {int($S(oy)) % $g}]} {$y < $H} {incr y $g} {
		$c create line 0 $y $W $y -fill [C $w grid] -tags grid
	}
	# the world of a wireless network, its size at a corner
	if { $box ne "" } {
		lassign [Px $w $bx0 $by0] px0 py0
		lassign [Px $w $bx1 $by1] px1 py1
		$c create rectangle $px0 $py0 $px1 $py1 -outline [C $w link] -dash {4 4} -tags world
		lassign [::NamTrace::World $S(trace)] ww wh
		$c create text [expr {$px1 - 4}] [expr {$py1 - 4}] -anchor se -text "${ww} × ${wh}" \
			-fill [C $w dim] -font {TkDefaultFont 8} -tags world
	}
	set S(rangePx) 0
	if { $S(wireless) && $S(showRange) } {
		set S(rangePx) [expr {[::NamTrace::Length $S(trace) [::NamTrace::Radius $S(trace)]] * $S(scale)}]
	}

	# links: a band, the packets each way on one side of it
	dict for {key l} [::NamTrace::Links $S(trace)] {
		lassign [Ends $w [dict get $l s] [dict get $l d]] ax ay bx by
		set width [expr {$S(lane) * 2 + 4}]
		set id [$c create line $ax $ay $bx $by -width $width -fill [C $w link] -capstyle round \
			-tags [list link link:$key]]
		set S(linkItem,$key) $id
		# its bandwidth and delay in the middle, where the links are long enough for them
		if { $S(scale) < 90 } continue
		set label "[Rate [dict get $l bw]]  [Ms [dict get $l delay]]"
		lassign [Normal $ax $ay $bx $by] nx ny
		# below the link, or right of it if it goes up and down; the text away from it
		if { $ny < 0 || ($ny == 0 && $nx < 0) } { set nx [expr {-$nx}]; set ny [expr {-$ny}] }
		set mx [expr {($ax + $bx) / 2.0 + $nx * ($width / 2.0 + 6)}]
		set my [expr {($ay + $by) / 2.0 + $ny * ($width / 2.0 + 6)}]
		set anchor [expr {$ny > 0.38 ? "n" : ""}][expr {$nx > 0.38 ? "w" : ($nx < -0.38 ? "e" : "")}]
		if { $anchor eq "" } { set anchor n }
		set text [$c create text $mx $my -text $label -anchor $anchor -fill [C $w dim] -font {TkDefaultFont 8} \
			-tags [list linklabel]]
		# none over another label or a node: the tip of the link still tells it
		lassign [$c bbox $text] tx0 ty0 tx1 ty1
		set clash 0
		foreach i [$c find overlapping $tx0 $ty0 $tx1 $ty1] {
			if { $i != $text && "linklabel" in [$c gettags $i] } { set clash 1; break }
		}
		if { !$clash } {
			foreach {id p} $S(pos) {
				lassign [Px $w {*}$p] px py
				set r [expr {$S(r) + 6}]
				if { $px + $r > $tx0 && $px - $r < $tx1 && $py + $r > $ty0 && $py - $r < $ty1 } { set clash 1; break }
			}
		}
		if { $clash } { $c delete $text }
	}
	$c raise linklabel
	# queues: the length of the links' queues as a stack beside the start of the link
	set S(queues) {}
	foreach key [::NamTrace::QueueLinks $S(trace)] {
		lassign $key s d
		if { [::NamTrace::QueueMax $S(trace) $s $d] < 2 } continue
		lappend S(queues) $key
	}
	# nodes
	set S(nodeItems) {}
	dict for {id n} [::NamTrace::Nodes $S(trace)] {
		lassign [Px $w {*}[dict get $S(pos) $id]] x y
		set S(np,$id) [list $x $y]
		set r $S(r)
		set shape [dict get $n shape]
		set tags [list node node:$id n:$id]
		# the range of its radio, faint
		if { $S(rangePx) > 0 } {
			set R $S(rangePx)
			if { $S(fancy) } {
				# a tinted disc: where they overlap, nodes hear each other
				$c create oval [expr {$x - $R}] [expr {$y - $R}] [expr {$x + $R}] [expr {$y + $R}] \
					-fill "[C $w head]07" -outline "[C $w head]30" -tags [list range n:$id]
			} else {
				$c create oval [expr {$x - $R}] [expr {$y - $R}] [expr {$x + $R}] [expr {$y + $R}] \
					-outline [Mix [C $w bg] [C $w head] 0.28] -dash {2 4} -tags [list range n:$id]
			}
		}
		# a soft shadow under it: canvas2d's own, or a darker disc
		set extra {}
		if { $S(fancy) } {
			set extra [list -shadow [list 0 3 9 [expr {$S(theme) eq "dark" ? "#000000b0" : "#1e293b55"}]]]
		} else {
			$c create oval [expr {$x - $r + 1}] [expr {$y - $r + 3}] [expr {$x + $r + 1}] [expr {$y + $r + 3}] \
				-fill [Mix [C $w bg] #000000 0.12] -outline "" -tags [list shadow n:$id]
		}
		switch -- $shape {
			box - square {
				set item [$c create rectangle [expr {$x - $r}] [expr {$y - $r}] [expr {$x + $r}] [expr {$y + $r}] \
					-width 2 -tags $tags {*}$extra]
				if { $S(fancy) } { $c itemconfigure $item -radius [expr {$r * 0.25}] }
			}
			hexagon {
				set pts {}
				for {set i 0} {$i < 6} {incr i} {
					set a [expr {$i * acos(-1) / 3}]
					lappend pts [expr {$x + $r * cos($a)}] [expr {$y + $r * sin($a)}]
				}
				set item [$c create polygon {*}$pts -width 2 -tags $tags {*}$extra]
			}
			default {
				set item [$c create oval [expr {$x - $r}] [expr {$y - $r}] [expr {$x + $r}] [expr {$y + $r}] \
					-width 2 -tags $tags {*}$extra]
			}
		}
		set text [expr {[dict get $n label] ne "" ? [dict get $n label] : $id}]
		set font [list TkDefaultFont [expr {$r >= 14 ? 10 : ($r >= 8 ? 8 : 6)}] bold]
		if { $r < 6.5 } { set text "" }
		set label [$c create text $x $y -text $text -font $font -tags [list nodelabel node:$id n:$id]]
		dict set S(nodeItems) $id [list $item $label]
	}
	foreach tag {range world grid} { catch { $c lower $tag } }
	$c raise node
	$c raise nodelabel
	# what is drawn over the rest: the notes and the drops
	set S(noteItem) [$c create text 14 14 -anchor nw -fill [C $w dim] -font {TkDefaultFont 9} -tags note]
	set S(sumItem) [$c create text [expr {$W - 14}] 14 -anchor ne -fill [C $w dim] -font {TkDefaultFont 9} \
		-text $S(summary) -tags note]
	$c bind link <Enter> [list ::namviewer::LinkTip $w]
}

# the ends of a link where it meets the nodes
proc ::namviewer::Ends {w s d} {
	upvar #0 [V $w] S
	if { ![dict exists $S(pos) $d] } { set d $s }
	if { ![dict exists $S(pos) $s] } { return {0 0 0 0} }
	lassign [Px $w {*}[dict get $S(pos) $s]] ax ay
	lassign [Px $w {*}[dict get $S(pos) $d]] bx by
	set len [expr {hypot($bx - $ax, $by - $ay)}]
	if { $len < 1 } { return [list $ax $ay $bx $by] }
	set r [expr {$S(r) + 2}]
	set ux [expr {($bx - $ax) / $len}]
	set uy [expr {($by - $ay) / $len}]
	return [list [expr {$ax + $ux * $r}] [expr {$ay + $uy * $r}] [expr {$bx - $ux * $r}] [expr {$by - $uy * $r}]]
}

# the unit normal to the right of the way from a to b
proc ::namviewer::Normal {ax ay bx by} {
	set len [expr {max(1e-9, hypot($bx - $ax, $by - $ay))}]
	return [list [expr {-($by - $ay) / $len}] [expr {($bx - $ax) / $len}]]
}

proc ::namviewer::Rate {bw} {
	set b [::NamTrace::Bits $bw]
	if { $b >= 1e9 } { return "[Num [expr {$b / 1e9}]]Gb" }
	if { $b >= 1e6 } { return "[Num [expr {$b / 1e6}]]Mb" }
	if { $b >= 1e3 } { return "[Num [expr {$b / 1e3}]]kb" }
	if { $b > 0 } { return "[Num $b]b" }
	return ""
}

proc ::namviewer::Ms {delay} {
	set s [::NamTrace::Seconds $delay]
	if { $s <= 0 } { return "" }
	if { $s < 1 } { return "[Num [expr {$s * 1000}]]ms" }
	return "[Num $s]s"
}

proc ::namviewer::Num {v} {
	set t [format %.3g $v]
	if { [string match *e* $t] } { set t [format %.0f $v] }
	return $t
}

# ------------------------------------------------------------------ a frame

proc ::namviewer::Frame {w} {
	upvar #0 [V $w] S
	if { $S(trace) eq "" || ![info exists S(scale)] } return
	set c $w.c
	set t $S(time)
	lassign [::NamTrace::StateAt $S(trace) $t] nodes links

	# the nodes of a wireless network where they have moved to: everything of a node goes with it
	if { $S(mobile) } {
		dict for {id n} $nodes {
			set p [::NamTrace::Position $S(trace) $id $t]
			if { $p eq "" || ![info exists S(np,$id)] } continue
			set u [::NamTrace::Place $S(trace) {*}$p]
			dict set S(pos) $id $u
			lassign [Px $w {*}$u] x y
			lassign $S(np,$id) ox oy
			if { abs($x - $ox) > 0.05 || abs($y - $oy) > 0.05 } {
				$c move n:$id [expr {$x - $ox}] [expr {$y - $oy}]
				set S(np,$id) [list $x $y]
			}
		}
	}

	# nodes and links as they are now
	dict for {id n} $nodes {
		if { ![dict exists $S(nodeItems) $id] } continue
		lassign [dict get $S(nodeItems) $id] item label
		set color [dict get $n color]
		set down [expr {[dict get $n state] eq "DOWN"}]
		set line [expr {[string tolower $color] in {black ""} ? [C $w nodeline] : [Color $color]}]
		set fill [expr {[string tolower $color] in {black ""} ? [C $w node] : [Mix [C $w node] [Color $color] 0.18]}]
		if { $down } { set line [C $w dim]; set fill [C $w bg] }
		$c itemconfigure $item -outline $line -fill $fill -dash [expr {$down ? {4 3} : {}}]
		# lit from above and to the left
		if { $S(fancy) } {
			set light [Mix $fill #ffffff [expr {$S(theme) eq "dark" ? 0.12 : 0.6}]]
			set dark [Mix $fill [C $w nodeline] [expr {$down ? 0.0 : 0.12}]]
			$c itemconfigure $item -gradient [list radial 0.35 0.3 0.9 [list 0 $light 1 $dark]]
		}
		$c itemconfigure $label -fill [expr {$down ? [C $w dim] : [C $w text]}]
	}
	dict for {key l} $links {
		if { ![info exists S(linkItem,$key)] } continue
		set down [expr {[dict get $l state] eq "DOWN"}]
		set full [expr {$S(lane) * 2 + 4}]
		$c itemconfigure $S(linkItem,$key) -fill [expr {$down ? [C $w linkdown] : [C $w link]}] \
			-dash [expr {$down ? {8 5} : {}}] -width [expr {$down ? 2 : $full}] \
			-capstyle [expr {$down ? "butt" : "round"}]
	}

	# packets on the links
	set S(used) 0
	set least [expr {$S(wireless) ? $S(rate) * 0.25 : 0.0}]
	set flights [::NamTrace::Flights $S(trace) $t $least]
	array unset ::namviewer::item$w
	upvar #0 ::namviewer::item$w info
	set glow [dict create]
	foreach fl $flights {
		lassign $fl s d head tail attr size type uid
		lassign [Ends $w $s $d] ax ay bx by
		lassign [Normal $ax $ay $bx $by] nx ny
		# each way on its side of the link
		set off [expr {$S(lane) * 0.5 + 1.5}]
		set hx [expr {$ax + ($bx - $ax) * $head + $nx * $off}]
		set hy [expr {$ay + ($by - $ay) * $head + $ny * $off}]
		set tx [expr {$ax + ($bx - $ax) * $tail + $nx * $off}]
		set ty [expr {$ay + ($by - $ay) * $tail + $ny * $off}]
		# a gap between packets one after the other; at least a dot when it is short
		set len [expr {max(1e-9, hypot($bx - $ax, $by - $ay))}]
		set ux [expr {($bx - $ax) / $len}]
		set uy [expr {($by - $ay) / $len}]
		set plen [expr {hypot($hx - $tx, $hy - $ty)}]
		if { $plen > $S(lane) + 4 } {
			set g [expr {$S(lane) * 0.5 + 1.0}]
			set hx [expr {$hx - $ux * $g}]; set hy [expr {$hy - $uy * $g}]
			set tx [expr {$tx + $ux * $g}]; set ty [expr {$ty + $uy * $g}]
		} elseif { $plen < 2.0 } {
			set tx [expr {$hx - $ux * 2.0}]
			set ty [expr {$hy - $uy * 2.0}]
		}
		set color [FlowColor $w $attr]
		if { $type eq "ack" } { set width [expr {max(2.0, $S(lane) * 0.55)}] } else { set width $S(lane) }
		set item [Packet $w $tx $ty $hx $hy $color $width]
		set info($item) [list $s $d $attr $size $type $uid]
		dict set glow [::NamTrace::LinkKey $s $d] 1
	}
	# the rest of the pool hidden
	foreach item [lrange $S(pool) $S(used) end] {
		$c itemconfigure $item -state hidden
	}
	if { $S(fancy) } {
		dict for {key l} $links {
			if { ![info exists S(linkItem,$key)] } continue
			catch { $c itemconfigure $S(linkItem,$key) -glow [expr {[dict exists $glow $key] ? [list 10 "[C $w head]70"] : {}}] }
		}
	}

	Queues $w $t
	Drops $w $t
	Waves $w $t

	# the notes until now
	set notes [::NamTrace::NotesUntil $S(trace) $t 4]
	set text ""
	foreach note $notes {
		append text [format "%.3f  %s\n" [lindex $note 0] [lindex $note 1]]
	}
	$c itemconfigure $S(noteItem) -text [string trimright $text]
	$c raise note
	$c raise node
	$c raise nodelabel

	lassign [::NamTrace::Range $S(trace)] t0 t1
	$w.bar.time configure -text [format "%.4f / %.2f s" $t $t1]
	$w.info configure -text [format "%d packets on the links" [llength $flights]]
	Playhead $w
}

# a packet: an item of the pool moved where it is now
proc ::namviewer::Packet {w x1 y1 x2 y2 color width} {
	upvar #0 [V $w] S
	set c $w.c
	if { $S(used) < [llength $S(pool)] } {
		set item [lindex $S(pool) $S(used)]
		$c coords $item $x1 $y1 $x2 $y2
		$c itemconfigure $item -fill $color -width $width -state normal
		if { $S(fancy) } { $c itemconfigure $item -glow [list 5 "${color}60"] }
	} else {
		set item [$c create line $x1 $y1 $x2 $y2 -fill $color -width $width -capstyle round -tags packet]
		if { $S(fancy) } { $c itemconfigure $item -glow [list 5 "${color}60"] }
		lappend S(pool) $item
		$c bind $item <Enter> [list ::namviewer::PacketTip $w $item]
		$c bind $item <Leave> [list ::namviewer::TipHide $w]
	}
	incr S(used)
	return $item
}

# the queues: a stack of blocks out from the start of the link, one for each packet
proc ::namviewer::Queues {w t} {
	upvar #0 [V $w] S
	set c $w.c
	$c delete queue
	set queues [::NamTrace::Queues $S(trace)]
	foreach key $S(queues) {
		lassign $key s d
		set n [::NamTrace::QueueLength $S(trace) $s $d $t]
		if { $n <= 0 } continue
		lassign [Ends $w $s $d] ax ay bx by
		set len [expr {max(1e-9, hypot($bx - $ax, $by - $ay))}]
		set ux [expr {($bx - $ax) / $len}]
		set uy [expr {($by - $ay) / $len}]
		# nam's angle of the queue, a part of a turn from the link; up from the link if none
		set turn [expr {[dict exists $queues $key] ? [dict get $queues $key] : 0.5}]
		set a [expr {-$turn * acos(-1)}]
		set qx [expr {$ux * cos($a) - $uy * sin($a)}]
		set qy [expr {$ux * sin($a) + $uy * cos($a)}]
		set size [expr {$S(lane) + 2}]
		set gap 2.0
		set shown [expr {min($n, 24)}]
		set x0 [expr {$ax + $ux * 6}]
		set y0 [expr {$ay + $uy * 6}]
		# blocks closer together when the stack would leave the window, with room for the count
		set step [expr {$size + $gap}]
		set room 1e9
		set CW [winfo width $c]; set CH [winfo height $c]
		if { $qx > 1e-6 } { set room [expr {min($room, ($CW - $x0) / $qx)}] }
		if { $qx < -1e-6 } { set room [expr {min($room, -$x0 / $qx)}] }
		if { $qy > 1e-6 } { set room [expr {min($room, ($CH - $y0) / $qy)}] }
		if { $qy < -1e-6 } { set room [expr {min($room, -$y0 / $qy)}] }
		set room [expr {$room - $S(r) * 0.3 - 22}]
		if { $shown * $step > $room } { set step [expr {max(2.0, $room / $shown)}] }
		set size [expr {min($size, max(2.0, $step - 1))}]
		set gap [expr {$step - $size}]
		for {set i 0} {$i < $shown} {incr i} {
			set cx [expr {$x0 + $qx * ($S(r) * 0.3 + $i * $step)}]
			set cy [expr {$y0 + $qy * ($S(r) * 0.3 + $i * $step)}]
			set q [$c create rectangle [expr {$cx - $size / 2}] [expr {$cy - $size / 2}] \
				[expr {$cx + $size / 2}] [expr {$cy + $size / 2}] -fill [C $w queue] -outline "" -tags queue]
			if { $S(fancy) } { $c itemconfigure $q -radius [expr {$size * 0.3}] }
		}
		set lx [expr {$x0 + $qx * ($S(r) * 0.3 + $shown * ($size + $gap) + 6)}]
		set ly [expr {$y0 + $qy * ($S(r) * 0.3 + $shown * ($size + $gap) + 6)}]
		$c create text $lx $ly -text $n -fill [C $w queue] -font {TkDefaultFont 8 bold} -tags queue
	}
}

# the radio broadcasts: a ring that grows from the node to the radius of the broadcast and fades, for at
# least half a second of playing
proc ::namviewer::Waves {w t} {
	upvar #0 [V $w] S
	set c $w.c
	$c delete wave
	if { !$S(wireless) } return
	set least [expr {$S(rate) * 0.3}]
	set count 0
	foreach wv [::NamTrace::Waves $S(trace) $t $least] {
		lassign $wv start s r d
		if { ![info exists S(np,$s)] || [incr count] > 40 } continue
		set f [expr {min(1.0, ($t - $start) / max($d, $least))}]
		set R [expr {[::NamTrace::Length $S(trace) $r] * $S(scale) * (0.15 + 0.85 * sqrt($f))}]
		lassign $S(np,$s) x y
		if { $S(fancy) } {
			# a ring that fades as it spreads, the air inside it lit a little
			$c create oval [expr {$x - $R}] [expr {$y - $R}] [expr {$x + $R}] [expr {$y + $R}] \
				-outline [C $w head] -fill "[C $w head]0c" -width 1.5 -alpha [expr {0.7 * (1.0 - $f)}] -tags wave
			continue
		}
		set color [Mix [C $w head] [C $w bg] [expr {0.45 + 0.55 * $f}]]
		$c create oval [expr {$x - $R}] [expr {$y - $R}] [expr {$x + $R}] [expr {$y + $R}] \
			-outline $color -width [expr {max(1.0, 2.0 * (1.0 - $f))}] -tags wave
	}
	catch { $c lower wave node }
}

# the drops: a packet that falls from the queue and fades, for about a second of playing
proc ::namviewer::Drops {w t} {
	upvar #0 [V $w] S
	set c $w.c
	$c delete drop
	set life [expr {max(1e-6, $S(rate) * 0.9)}]
	set queues [::NamTrace::Queues $S(trace)]
	set count 0
	foreach dr [lrange [::NamTrace::Drops $S(trace) [expr {$t - $life}] $t] end-19 end] {
		lassign $dr dt s d attr size type uid
		if { [incr count] > 60 } break
		set f [expr {($t - $dt) / $life}]
		lassign [Ends $w $s $d] ax ay bx by
		# from the start of the link, each its own way down
		set drift [expr {(([string is integer -strict $uid] ? $uid : [string length $uid]) * 37 % 13 - 6) * 2.5}]
		set x [expr {$ax + ($bx - $ax) * 0.06 + $drift * $f}]
		set y [expr {$ay + ($by - $ay) * 0.06 + 8 + 70 * $f * $f}]
		set size [expr {($S(lane) + 1) * (1.0 - 0.35 * $f)}]
		set color [Mix [FlowColor $w $attr] [C $w bg] [expr {min(1.0, $f)}]]
		set ring [Mix [C $w drop] [C $w bg] [expr {min(1.0, $f)}]]
		if { $S(fancy) } {
			catch {
				$c create rectangle [expr {$x - $size}] [expr {$y - $size}] [expr {$x + $size}] [expr {$y + $size}] \
					-fill [FlowColor $w $attr] -outline [C $w drop] -width 1.5 -alpha [expr {1.0 - $f}] -radius 2 \
					-tags drop
				continue
			}
		}
		$c create rectangle [expr {$x - $size}] [expr {$y - $size}] [expr {$x + $size}] [expr {$y + $size}] \
			-fill $color -outline $ring -width 1.5 -tags drop
	}
}

# ------------------------------------------------------------------ the time line

proc ::namviewer::DrawTimeline {w} {
	upvar #0 [V $w] S
	set c $w.tl
	$c delete all
	set W [winfo width $c]
	set H [winfo height $c]
	if { $S(trace) eq "" || $W < 40 } return
	set m 12
	set n [expr {max(10, ($W - 2 * $m) / 3)}]
	lassign [::NamTrace::Density $S(trace) $n] sends drops
	set top [expr {max(1, [tcl::mathfunc::max {*}$sends])}]
	set bw [expr {($W - 2 * $m) / double($n)}]
	set base [expr {$H - 18}]
	set high [expr {$base - 6}]
	for {set i 0} {$i < $n} {incr i} {
		set x [expr {$m + $i * $bw}]
		set h [expr {[lindex $sends $i] / double($top) * $high}]
		if { $h > 0 } {
			$c create rectangle $x [expr {$base - $h}] [expr {$x + $bw - 1}] $base -fill [C $w bar] -outline ""
		}
		set dn [lindex $drops $i]
		if { $dn > 0 } {
			set dh [expr {max(2.0, $dn / double($top) * $high)}]
			$c create rectangle $x [expr {$base - $dh}] [expr {$x + $bw - 1}] $base -fill [C $w drop] -outline ""
		}
	}
	# the times under it
	lassign [::NamTrace::Range $S(trace)] t0 t1
	set span [expr {max(1e-9, $t1 - $t0)}]
	set step [TickStep [expr {$span / 8.0}]]
	for {set tt [expr {ceil($t0 / $step) * $step}]} {$tt <= $t1 + 1e-9} {set tt [expr {$tt + $step}]} {
		set x [expr {$m + ($tt - $t0) / $span * ($W - 2 * $m)}]
		$c create line $x $base $x [expr {$base + 3}] -fill [C $w dim]
		$c create text $x [expr {$base + 4}] -anchor n -text [Num $tt] -fill [C $w dim] -font {TkDefaultFont 8}
	}
	set S(tl) [list $m [expr {$W - $m}] $t0 $t1]
	Playhead $w
}

proc ::namviewer::TickStep {r} {
	set p [expr {10 ** floor(log10(max(1e-9, $r)))}]
	foreach f {1 2 5 10} {
		if { $f * $p >= $r } { return [expr {$f * $p}] }
	}
	return [expr {10 * $p}]
}

proc ::namviewer::Playhead {w} {
	upvar #0 [V $w] S
	set c $w.tl
	$c delete head
	if { ![info exists S(tl)] } return
	lassign $S(tl) x0 x1 t0 t1
	set x [expr {$x0 + ($S(time) - $t0) / max(1e-9, $t1 - $t0) * ($x1 - $x0)}]
	set H [winfo height $c]
	$c create line $x 2 $x [expr {$H - 16}] -fill [C $w head] -width 2 -tags head
	$c create polygon [expr {$x - 5}] 2 [expr {$x + 5}] 2 $x 8 -fill [C $w head] -tags head
	GraphCursor $w
}

proc ::namviewer::TimelineAt {w x first} {
	upvar #0 [V $w] S
	if { ![info exists S(tl)] } return
	if { $first } { pause $w }
	lassign $S(tl) x0 x1 t0 t1
	seek $w [expr {$t0 + ($x - $x0) / double(max(1, $x1 - $x0)) * ($t1 - $t0)}]
}

# ------------------------------------------------------------------ graphs

proc ::namviewer::ShowGraphs {w} {
	upvar #0 [V $w] S
	if { $S(showGraphs) } {
		if { "$w.gf" ni [$w.pw panes] } {
			$w.pw add $w.gf -weight 1
			# the graphs a third of the height, the network the rest
			update idletasks
			set H [winfo height $w.pw]
			if { $H > 200 } { catch { $w.pw sashpos 0 [expr {int($H * 0.62)}] } }
		}
	} elseif { "$w.gf" in [$w.pw panes] } {
		$w.pw forget $w.gf
	}
	after idle [list catch [list ::namviewer::DrawGraph $w]]
}

# A graph over the trace's time on tkribbon's rtk::graph, one line for each flow (or queue): the
# throughput received at the node the flow is for, its delay from the node it was made in, its drops, or
# the length of the queues. A line at the time played; the tracker shows the values under the pointer.
proc ::namviewer::DrawGraph {w args} {
	upvar #0 [V $w] S
	variable palette
	set g $w.g
	if { ![winfo exists $g] } return
	$g element delete {*}[$g element names]
	$g marker delete {*}[$g marker names]
	set S(gser) {}
	if { !$S(showGraphs) || $S(trace) eq "" || $S(loading) } return
	set kind $S(graph)
	# bins wide enough to show the trend (TCP's sawtooth), not each packet; drops are fewer: wider still
	set n [dict get {throughput 90 delay 90 queue 240 drops 60} $kind]
	lassign [::NamTrace::Range $S(trace)] t0 t1
	set bin [expr {max(1e-9, ($t1 - $t0) / $n)}]
	set lines [list]
	if { $kind eq "queue" } {
		set i 0
		foreach key [::NamTrace::QueueLinks $S(trace)] {
			lassign $key s d
			if { [::NamTrace::QueueMax $S(trace) $s $d] < 2 } continue
			lappend lines [list "queue $s → $d" [lindex $palette [expr {$i % [llength $palette]}]] {} \
				[::NamTrace::QueueSeries $S(trace) $s $d $n]]
			if { [incr i] >= 8 } break
		}
	} else {
		set i 0
		dict for {flow f} [::NamTrace::Flows $S(trace)] {
			lassign $flow type conv
			set label "$type $conv"
			if { [dict get $f from] ne "" } { append label "  [dict get $f from] → [dict get $f to]" }
			set dash [expr {$type eq "ack" ? {4 3} : {}}]
			set values [::NamTrace::Series $S(trace) $kind $flow $n]
			if { $kind eq "throughput" } { set values [Smooth $values] }
			lappend lines [list $label [FlowColor $w [dict get $f attr]] $dash $values]
			if { [incr i] >= 8 } break
		}
	}
	if { ![llength $lines] } {
		$g marker create text -name empty -coords [list [expr {($t0 + $t1) / 2.0}] 0.5] -text \
			[expr {$kind eq "queue" ? "No queues of links in this trace" : "No packets received or dropped in this trace"}]
		$g axis configure y -min 0 -max 1 -title ""
		return
	}
	# throughput in kb/s and delay in ms, so the numbers read at a glance
	set scale [dict get {throughput 0.001 delay 1000.0 queue 1 drops 1} $kind]
	set i 0
	foreach l $lines {
		lassign $l label color dash values
		set xs [list]
		set j 0
		foreach v $values {
			lappend xs [expr {$t0 + ($j + 0.5) * $bin}]
			incr j
		}
		set opts [list -color $color -symbol none -linewidth 2]
		if { $dash ne "" } { lappend opts -dashes $dash }
		if { $kind eq "queue" } { lappend opts -smooth step }
		Pieces $g e$i $label $xs [lmap v $values { expr {$v eq "" ? "" : $v * $scale} }] $opts
		incr i
	}
	set units {throughput kb/s delay ms queue packets drops "drops per bin"}
	$g axis configure x -min $t0 -max $t1 -title ""
	$g axis configure y -min 0 -max "" -title [dict get $units $kind]
	set S(gser) $lines
	GraphCursor $w
}

# A rate over three bins (a quarter, a half, a quarter), so a few packets more or less in a bin do not
# hide its trend; the bins without a value stay without one
# A line on the graph in pieces, broken where a value is empty (the delay where nothing arrived): the
# first piece is named in the legend, the others not
proc ::namviewer::Pieces {g name label xs ys opts} {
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

proc ::namviewer::Smooth {values} {
	set n [llength $values]
	set out [list]
	for {set i 0} {$i < $n} {incr i} {
		set v [lindex $values $i]
		if { $v eq "" } { lappend out ""; continue }
		set sum [expr {$v * 2.0}]; set weight 2.0
		foreach j [list [expr {$i - 1}] [expr {$i + 1}]] {
			if { $j < 0 || $j >= $n } continue
			set u [lindex $values $j]
			if { $u eq "" } continue
			set sum [expr {$sum + $u}]; set weight [expr {$weight + 1}]
		}
		lappend out [expr {$sum / $weight}]
	}
	return $out
}

proc ::namviewer::Value {kind v} {
	switch -- $kind {
		throughput {
			if { $v >= 1e6 } { return "[Num [expr {$v / 1e6}]] Mb/s" }
			if { $v >= 1e3 } { return "[Num [expr {$v / 1e3}]] kb/s" }
			return "[Num $v] b/s"
		}
		delay {
			if { $v eq "" } { return "-" }
			if { $v < 1 } { return "[Num [expr {$v * 1000}]] ms" }
			return "[Num $v] s"
		}
		default { return [Num $v] }
	}
}

# The time played as a line on the graph, drawn on its overlay so playing does not redraw the lines
proc ::namviewer::GraphCursor {w} {
	upvar #0 [V $w] S
	if { ![winfo exists $w.g] || ![llength $S(gser)] } return
	set g $w.g
	set coords [list $S(time) -Inf $S(time) Inf]
	if { [$g marker exists cursor] } {
		$g marker configure cursor -coords $coords
	} else {
		$g marker create line -name cursor -coords $coords -outline [C $w head] -linewidth 2 -xor 1
	}
}

# A click on the graph (not a drag of the zoom box): to that time
proc ::namviewer::GraphAt {w x y} {
	upvar #0 [V $w] S
	if { ![llength $S(gser)] || ![$w.g inside $x $y] } return
	# a drag is the zoom box's
	if { [info exists S(gpress)] && abs($x - $S(gpress)) > 3 } return
	pause $w
	seek $w [$w.g axis invtransform x $x]
}

# ------------------------------------------------------------------ zoom, pan, tips

proc ::namviewer::Wheel {w x y delta} {
	upvar #0 [V $w] S
	if { $S(trace) eq "" } return
	set f [expr {$delta > 0 ? 1.15 : 1 / 1.15}]
	set zoom [expr {min(12.0, max(0.2, $S(zoom) * $f))}]
	set f [expr {$zoom / $S(zoom)}]
	# the point under the pointer stays
	set W [winfo width $w.c]
	set H [winfo height $w.c]
	set cx [expr {$W / 2.0 + $S(panx)}]
	set cy [expr {$H / 2.0 + $S(pany)}]
	set S(panx) [expr {$S(panx) + ($x - $cx) * (1 - $f)}]
	set S(pany) [expr {$S(pany) + ($y - $cy) * (1 - $f)}]
	set S(zoom) $zoom
	BuildScene $w
	Frame $w
}

proc ::namviewer::PanStart {w x y} {
	upvar #0 [V $w] S
	focus $w.c
	set S(drag) [list $x $y $S(panx) $S(pany)]
}

proc ::namviewer::PanMove {w x y} {
	upvar #0 [V $w] S
	if { ![info exists S(drag)] || $S(trace) eq "" } return
	lassign $S(drag) x0 y0 px py
	set S(panx) [expr {$px + $x - $x0}]
	set S(pany) [expr {$py + $y - $y0}]
	BuildScene $w
	Frame $w
}

proc ::namviewer::Hover {w x y} {
	upvar #0 [V $w] S
	if { [winfo exists $w.tip] && [winfo ismapped $w.tip] } {
		wm geometry $w.tip +[expr {[winfo pointerx $w] + 14}]+[expr {[winfo pointery $w] + 18}]
	}
}

proc ::namviewer::PacketTip {w item} {
	upvar #0 ::namviewer::item$w info
	if { ![info exists info($item)] } return
	lassign $info($item) s d attr size type uid
	Tip $w "$type packet $uid\n$size bytes, flow $attr\nnode $s → node $d"
}

proc ::namviewer::LinkTip {w} {
	upvar #0 [V $w] S
	set item [$w.c find withtag current]
	foreach tag [$w.c gettags $item] {
		if { [string match link:* $tag] } {
			set key [string range $tag 5 end]
			set l [dict get [::NamTrace::Links $S(trace)] $key]
			Tip $w "link [dict get $l s] ↔ [dict get $l d]\n[Rate [dict get $l bw]], delay [Ms [dict get $l delay]]"
			$w.c bind link <Leave> [list ::namviewer::TipHide $w]
			return
		}
	}
}

proc ::namviewer::Tip {w text} {
	set t $w.tip
	if { ![winfo exists $t] } {
		toplevel $t -background [C $w nodeline]
		wm overrideredirect $t 1
		catch { wm attributes $t -topmost 1 }
		label $t.l -justify left -padx 8 -pady 5 -background [C $w panel] -foreground [C $w text] \
			-font TkDefaultFont
		pack $t.l -padx 1 -pady 1
	}
	$t.l configure -text $text -background [C $w panel] -foreground [C $w text]
	wm geometry $t +[expr {[winfo pointerx $w] + 14}]+[expr {[winfo pointery $w] + 18}]
	wm deiconify $t
	raise $t
}

proc ::namviewer::TipHide {w} {
	if { [winfo exists $w.tip] } { wm withdraw $w.tip }
}

package provide namviewer 1.0
