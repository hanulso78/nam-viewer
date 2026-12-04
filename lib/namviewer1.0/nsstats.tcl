# nsstats.tcl - a view of the statistics of ns-2's packet traces (.tr files), made of tkribbon widgets: the
# totals as key figure tiles (rtk::kpi on rtk::card), the flows, the links or nodes and the drops in data
# grids (rtk::datagrid: sorting, filtering, a check box for the graph, a sparkline of each flow), and a graph
# of the flows ticked (rtk::graph): throughput, delay, bytes received or drops over time, or the
# distribution of the delays; zoom with the wheel, the values under the pointer. Each table and the series
# go to CSV files.
#
#   package require nsstats
#   nsstats::open ?file.tr?                  a window of its own
#   nsstats::view .s ?-file f? ?-opennam command?    a view in a window of yours; then
#   nsstats::load .s file / export .s flows|links|nodes|drops|series|delays|report file / graph .s kind

package require Tk 8.6-
package require tkribbon
package require tkgraph
package require nstrace

namespace eval ::nsstats {
	variable palette {#3b82f6 #ef4444 #22c55e #f97316 #a855f7 #06b6d4 #eab308 #ec4899 #14b8a6 #8b5cf6
		#64748b #84cc16}
	variable windows 0
	variable kinds {throughput Throughput delay Delay bytes Bytes drops Drops cdf "Delay CDF"}
}

proc ::nsstats::V {w} { return ::nsstats::v[string map {. _} $w] }

proc ::nsstats::open {{path ""}} {
	variable windows
	set top .nsstats[incr windows]
	toplevel $top
	wm title $top "ns-2 Trace Statistics"
	wm geometry $top 1180x800
	view $top.s
	pack $top.s -fill both -expand 1
	if { $path ne "" } { after idle [list ::nsstats::load $top.s $path] }
	return $top.s
}

proc ::nsstats::view {w args} {
	variable kinds
	array set opt {-file "" -opennam ""}
	array set opt $args
	upvar #0 [V $w] S
	array set S {trace "" file "" loading 0 cancel 0 graph throughput bin Auto flows {} colors {} cursor ""}
	set S(opennam) $opt(-opennam)

	ttk::frame $w -class NsStats
	set bar [ttk::frame $w.bar -padding {6 4}]
	ttk::button $bar.open -text "Open..." -style Toolbutton -command [list ::nsstats::Choose $w]
	ttk::button $bar.nam -text "NAM" -style Toolbutton -state disabled -command [list ::nsstats::OpenNam $w]
	ttk::separator $bar.s1 -orient vertical
	ttk::label $bar.binl -text "Bin"
	ttk::combobox $bar.bin -width 8 -state readonly -textvariable [V $w](bin) \
		-values {Auto "0.01 s" "0.02 s" "0.05 s" "0.1 s" "0.2 s" "0.5 s" "1 s" "2 s" "5 s" "10 s"}
	bind $bar.bin <<ComboboxSelected>> [list ::nsstats::Refresh $w]
	ttk::menubutton $bar.export -text "Export" -style Toolbutton -menu $bar.export.m
	menu $bar.export.m -tearoff 0
	foreach {what label} {flows "Flows (CSV)..." links "Links (CSV)..." nodes "Nodes (CSV)..."
			drops "Drops (CSV)..." series "Series over time (CSV)..." delays "Delay of each packet (CSV)..."
			report "Report (text)..." png "Graph (PNG)..."} {
		$bar.export.m add command -label $label -command [list ::nsstats::ExportChoose $w $what]
	}
	$bar.export.m add separator
	$bar.export.m add command -label "Copy the report" -command [list ::nsstats::CopyReport $w]
	ttk::button $bar.theme -text "◐" -width 3 -style Toolbutton -command [list ::nsstats::ToggleTheme $w]
	pack $bar.open $bar.nam $bar.s1 -side left -padx 1
	pack $bar.s1 -fill y -padx 6
	pack $bar.binl $bar.bin -side left -padx 2
	pack $bar.theme $bar.export -side right -padx 1
	pack $bar -side top -fill x

	# the totals: a key figure tile on a card each
	set cards [ttk::frame $w.cards -padding {6 0}]
	set i 0
	# 76 pixels for a line of 15 (Segoe UI 9), more for larger fonts
	set height [expr {max(76, round(76 * [font metrics TkDefaultFont -linespace] / 15.0))}]
	foreach {id title units} {duration Duration s sent Sent packets received Received packets
			dropped Dropped packets throughput Throughput "" delay Delay ""} {
		rtk::card $cards.$id -shadow 4 -padding 2
		rtk::kpi $cards.$id.k -title $title -value - -units $units -height $height -padding 8
		pack $cards.$id.k -in [$cards.$id content] -fill both -expand 1
		grid $cards.$id -row 0 -column $i -sticky nsew -padx 3 -pady 4
		grid columnconfigure $cards $i -weight 1 -uniform card
		incr i
	}
	pack $cards -side top -fill x

	ttk::label $w.info -text "" -anchor w -padding {8 2}
	pack $w.info -side bottom -fill x

	ttk::panedwindow $w.pw -orient vertical
	pack $w.pw -side top -fill both -expand 1

	# the tables
	ttk::notebook $w.nb
	foreach {tab title} {flows Flows places Links drops Drops} {
		set f [ttk::frame $w.nb.$tab]
		rtk::datagrid $f.g -rowheader 0 -stripes 1 -yscrollcommand [list $f.y set] \
			-xscrollcommand [list ::nsstats::XScroll $f.x] -height 160
		ttk::scrollbar $f.y -orient vertical -command [list $f.g yview]
		ttk::scrollbar $f.x -orient horizontal -command [list $f.g xview]
		pack $f.y -side right -fill y
		pack $f.g -side left -fill both -expand 1
		$w.nb add $f -text $title
	}
	bind $w.nb.flows.g <<GridEdit>> [list ::nsstats::Edited $w %d]
	$w.pw add $w.nb -weight 1

	# the graph
	ttk::frame $w.gf
	set gb [ttk::frame $w.gf.bar -padding {6 4}]
	rtk::segmented $gb.kind -variable [V $w](graph) -command [list ::nsstats::DrawGraph $w]
	foreach {kind label} $kinds { $gb.kind add $kind -text $label }
	ttk::label $gb.hint -text "Tick flows in the Graph column; the wheel zooms, a double click shows all"
	pack $gb.kind -side left
	pack $gb.hint -side right -padx 6
	pack $gb -side top -fill x
	rtk::graph $w.g -height 200 -hovertip 0 -animate 250 -tipformat %.4g
	$w.g legend configure -position rightmargin
	$w.g grid on
	pack $w.g -in $w.gf -side top -fill both -expand 1
	rtk::zoomstack $w.g -wheel 1
	rtk::graphtracker $w.g on -mode x
	$w.pw add $w.gf -weight 1

	bind $w <Destroy> [list ::nsstats::Destroyed $w %W]
	# the tiles on the color of their cards, again when the theme changes
	bind $w <<TkribbonThemeChanged>> [list after idle [list ::nsstats::TileColors $w]]
	after idle [list ::nsstats::TileColors $w]
	Empty $w
	if { $opt(-file) ne "" } { after idle [list ::nsstats::load $w $opt(-file)] }
	return $w
}

# The key figure tiles take the color of the content of their cards (a shade of the theme's panel)
proc ::nsstats::TileColors {w} {
	if { ![winfo exists $w.cards] } return
	foreach card [winfo children $w.cards] {
		if { [winfo class $card] ne "Card" } continue
		catch { $card.k configure -background [[$card content] cget -background] }
	}
}

# The theme of the application changed: every view's tiles again
proc ::nsstats::ThemeChanged {} {
	foreach var [info vars ::nsstats::v*] {
		set w [string map {_ .} [string range $var [string length ::nsstats::v] end]]
		if { [winfo exists $w] } { after idle [list ::nsstats::TileColors $w] }
	}
}
if { ![string match *nsstats::ThemeChanged* [bind . <<TkribbonThemeChanged>>]] } {
	bind . <<TkribbonThemeChanged>> +::nsstats::ThemeChanged
}

proc ::nsstats::Destroyed {w which} {
	if { $which ne $w } return
	upvar #0 [V $w] S
	if { [info exists S(trace)] && $S(trace) ne "" } { ::NsTrace::Delete $S(trace) }
	unset -nocomplain S
}

proc ::nsstats::Empty {w} {
	$w.info configure -text "Open a packet trace of ns-2 (.tr), the file \$ns trace-all writes"
}

# ------------------------------------------------------------------ reading

proc ::nsstats::Choose {w} {
	upvar #0 [V $w] S
	set dir [expr {$S(file) ne "" ? [file dirname $S(file)] : [pwd]}]
	set path [tk_getOpenFile -parent $w -initialdir $dir -filetypes {
		{"ns-2 traces" {.tr}} {"All files" {*}}}]
	if { $path ne "" } { load $w $path }
}

proc ::nsstats::load {w path} {
	upvar #0 [V $w] S
	if { $S(loading) } return
	set S(loading) 1
	set S(cancel) 0
	# the reading: a progress bar and a Cancel button over the cards
	set p [ttk::frame $w.progress -padding 10]
	ttk::label $p.l -text "Reading [file tail $path]..."
	ttk::progressbar $p.b -maximum 1.0 -length 360
	ttk::button $p.c -text "Cancel" -command [list set [V $w](cancel) 1]
	pack $p.l -side left -padx 6
	pack $p.b -side left -fill x -expand 1 -padx 6
	pack $p.c -side left -padx 6
	place $p -in $w.cards -relx 0 -rely 0 -relwidth 1 -relheight 1
	foreach b {open export bin} { $w.bar.$b state disabled }
	update idletasks
	try {
		set t [::NsTrace::Load $path [list ::nsstats::Progress $w]]
	} on error {msg} {
		set S(loading) 0
		destroy $p
		foreach b {open export} { $w.bar.$b state !disabled }
		$w.bar.bin state {!disabled readonly}
		$w.info configure -text "Not read: $msg"
		return -code error $msg
	}
	destroy $p
	foreach b {open export} { $w.bar.$b state !disabled }
	$w.bar.bin state {!disabled readonly}
	set S(loading) 0
	if { $S(trace) ne "" } { ::NsTrace::Delete $S(trace) }
	set S(trace) $t
	set S(file) $path
	set nam [file rootname $path].nam
	$w.bar.nam configure -state [expr {[file exists $nam] ? "normal" : "disabled"}]
	Fill $w
	Totals $w
	# the table and the graph half and half the first time
	if { ![info exists S(split)] } {
		set S(split) 1
		update idletasks
		set H [winfo height $w.pw]
		if { $H > 120 } { catch { $w.pw sashpos 0 [expr {int($H * 0.45)}] } }
	}
	set s [::NsTrace::Summary $t]
	set text "[file tail $path]   [dict get $s format] trace, [dict get $s lines] lines"
	if { [dict get $s bad] } { append text ", [dict get $s bad] not read" }
	append text ",  packet types: [join [lmap {k v} [dict get $s types] { list $k $v }] {, }]"
	$w.info configure -text $text
	DrawGraph $w
}

proc ::nsstats::Progress {w part} {
	upvar #0 [V $w] S
	if { ![winfo exists $w.progress] } { error "closed" }
	$w.progress.b configure -value $part
	update
	if { $S(cancel) } { error "stopped" }
}

# ------------------------------------------------------------------ the tables

# The horizontal scroll bar of a table, there only while the columns are wider than the table
proc ::nsstats::XScroll {sb first last} {
	$sb set $first $last
	set need [expr {$first > 0.0 || $last < 1.0}]
	if { $need && [winfo manager $sb] eq "" } {
		pack $sb -side bottom -fill x -before [winfo parent $sb].y
	} elseif { !$need && [winfo manager $sb] ne "" } {
		pack forget $sb
	}
}

proc ::nsstats::Grid {g columns} {
	$g clear
	$g configure -columns [lmap c $columns { lindex $c 0 }]
	# the widths are for Segoe UI 9 (ten digits 70 pixels); wider fonts (DejaVu Sans on Linux) get wider
	# columns, and a column is never narrower than its title
	set scale [expr {max(1.0, [font measure TkDefaultFont 0123456789] / 70.0)}]
	foreach c $columns {
		lassign $c id text width anchor extra
		set width [expr {max(round($width * $scale), [font measure TkDefaultFont $text] + 20)}]
		$g column configure $id -text $text -width $width -anchor $anchor -editable 0 {*}$extra
	}
}

proc ::nsstats::Fill {w} {
	upvar #0 [V $w] S
	variable palette
	set t $S(trace)

	# the flows: a color each, the busiest that are not acks ticked for the graph
	set flows [::NsTrace::Flows $t]
	set S(flows) $flows
	set S(colors) {}
	set badges {}
	set i 0
	foreach flow $flows {
		set color [lindex $palette [expr {$i % [llength $palette]}]]
		dict set S(colors) $flow $color
		lappend badges [Label $flow] $color
		incr i
	}
	set g $w.nb.flows.g
	Grid $g [list \
		{graph Graph 52 center {-type check -editable 1 -sort none -filterbutton 0}} \
		[list flow Flow 150 w [list -type badge -colors $badges]] \
		{fid FID 44 e} {sent Sent 64 e} {received Received 72 e} {dropped Dropped 68 e} \
		{loss "Loss %" 110 w {-type progress -maximum 100 -format %.2f%%}} \
		{throughput "Throughput kb/s" 112 e {-format %.1f}} \
		{trend Trend 110 w {-type sparkline -sparktype area -sort none -filterbutton 0}} \
		{delay "Delay ms" 76 e {-format %.2f}} {mindelay "Min ms" 66 e {-format %.2f}} \
		{maxdelay "Max ms" 66 e {-format %.2f}} {jitter "Jitter ms" 72 e {-format %.3f}} \
		{bytes Bytes 90 e}]
	$g configure -frozencolumns 2
	set chosen 0
	foreach flow $flows {
		set f [::NsTrace::Flow $t $flow]
		set on [expr {[dict get $f type] ne "ack" && $chosen < 6}]
		if { $on } { incr chosen }
		$g insert end [list $on [Label $flow] [dict get $f fid] [dict get $f sent] [dict get $f received] \
			[dict get $f dropped] [dict get $f loss] [expr {[dict get $f throughput] / 1000.0}] \
			[Trend $t $flow] [Ms [dict get $f delay]] [Ms [dict get $f mindelay]] [Ms [dict get $f maxdelay]] \
			[Ms [dict get $f jitter]] [dict get $f bytes]]
	}

	# the links (wired) or the nodes (wireless)
	set g $w.nb.places.g
	if { [set ${t}::format] eq "wired" } {
		$w.nb tab $w.nb.places -text Links
		Grid $g {{from From 70 e} {to To 70 e} {packets Packets 80 e} {bytes Bytes 96 e}
			{rate "Rate kb/s" 96 e {-format %.1f}} {drops Drops 70 e} {maxq "Max queue" 84 e}}
		foreach {key l} [::NsTrace::Links $t] {
			lassign $key from to
			$g insert end [list $from $to [dict get $l packets] [dict get $l bytes] \
				[expr {[dict get $l rate] / 1000.0}] [dict get $l drops] [dict get $l maxq]]
		}
	} else {
		$w.nb tab $w.nb.places -text Nodes
		Grid $g {{node Node 70 e} {sent Sent 84 e} {received Received 84 e} {forwarded Forwarded 90 e}
			{dropped Dropped 84 e}}
		foreach {id n} [::NsTrace::Nodes $t] {
			$g insert end [list $id {*}[lmap k {sent received forwarded dropped} { dict get $n $k }]]
		}
	}

	# the drops: where or why
	set g $w.nb.drops.g
	set reasons [::NsTrace::DropReasons $t]
	set all 0
	foreach {k n} $reasons { incr all $n }
	Grid $g [list [list where [expr {[set ${t}::format] eq "wired" ? "Queue" : "Layer and reason"}] 260 w] \
		{drops Drops 80 e} {share Share 200 w {-type progress -maximum 100 -format %.1f%%}}]
	foreach {k n} $reasons { $g insert end [list [Reason $k] $n [expr {100.0 * $n / max(1, $all)}]] }
}

proc ::nsstats::Label {flow} {
	lassign $flow type src dst
	return "$type $src → $dst"
}

proc ::nsstats::Ms {s} {
	if { $s eq "" } { return "" }
	return [expr {$s * 1000.0}]
}

# The throughput of a flow in 30 steps, for the sparkline of its row
proc ::nsstats::Trend {t flow} {
	return [lmap v [::NsTrace::Series $t throughput $flow 30] { expr {round($v)} }]
}

# The reasons ns-2 gives for its drops, in words
proc ::nsstats::Reason {key} {
	lassign $key layer reason
	set words {NRTE "no route" IFQ "interface queue full" COL "collision" ARP "ARP queue full"
		RET "retries exhausted" TTL "TTL expired" CBK "link layer failure" LOOP "routing loop"
		END "end of simulation" ERR "error" DUP "duplicate" BSY "busy" NRG "out of energy" SAL "sleeping"}
	if { [dict exists $words $reason] } { return "$layer $reason ([dict get $words $reason])" }
	return $key
}

proc ::nsstats::Bytes {n} {
	if { $n >= 1e9 } { return "[format %.3g [expr {$n / 1e9}]] GB" }
	if { $n >= 1e6 } { return "[format %.3g [expr {$n / 1e6}]] MB" }
	if { $n >= 1e3 } { return "[format %.3g [expr {$n / 1e3}]] kB" }
	return "$n B"
}

# A check box of the Graph column clicked
proc ::nsstats::Edited {w d} {
	lassign $d row col value
	if { $col eq "graph" || $col == 0 } { after idle [list ::nsstats::DrawGraph $w] }
}

# ------------------------------------------------------------------ the totals

proc ::nsstats::Totals {w} {
	upvar #0 [V $w] S
	set s [::NsTrace::Summary $S(trace)]
	set c $w.cards
	$c.duration.k configure -value [format %.4g [dict get $s duration]] \
		-delta "" -caption "[format %.3f [dict get $s start]] to [format %.3f [dict get $s end]] s"
	$c.sent.k configure -value [Count [dict get $s sent]] -caption "[dict get $s flows] flows"
	$c.received.k configure -value [Count [dict get $s received]] -caption [Bytes [dict get $s bytes]]
	$c.dropped.k configure -value [Count [dict get $s dropped]] -goodtrend down \
		-delta [format "%.2f%%" [dict get $s loss]] -trend [expr {[dict get $s dropped] ? "up" : "flat"}] \
		-caption lost
	lassign [Split [::NsTrace::Rate [dict get $s throughput]]] value units
	$c.throughput.k configure -value $value -units $units -caption "all flows"
	# the throughput of all the flows over the run as its sparkline
	set sum {}
	foreach flow $S(flows) {
		set i 0
		foreach v [::NsTrace::Series $S(trace) throughput $flow 40] {
			lset sum $i [expr {([llength $sum] > $i ? [lindex $sum $i] : 0) + $v}]
			incr i
		}
	}
	$c.throughput.k set [lmap v $sum { expr {round($v)} }]
	lassign [Split [::NsTrace::Seconds [dict get $s delay]]] value units
	$c.delay.k configure -value $value -units $units -caption "end to end, average"
}

proc ::nsstats::Split {text} {
	if { [regexp {^(\S+) (.+)$} $text -> v u] } { return [list $v $u] }
	return [list $text ""]
}

proc ::nsstats::Count {n} {
	if { $n >= 1000000 } { return "[format %.3g [expr {$n / 1e6}]]M" }
	if { $n >= 10000 } { return "[format %.3g [expr {$n / 1e3}]]k" }
	return $n
}

# ------------------------------------------------------------------ the graph

proc ::nsstats::graph {w kind} {
	upvar #0 [V $w] S
	set S(graph) $kind
	DrawGraph $w
}

# The flows ticked in the Graph column, in the order of the data
proc ::nsstats::Chosen {w} {
	upvar #0 [V $w] S
	set g $w.nb.flows.g
	set out [list]
	set n [$g size]
	for {set i 0} {$i < $n} {incr i} {
		if { [$g get $i graph] } { lappend out [lindex $S(flows) $i] }
	}
	return $out
}

proc ::nsstats::BinWidth {w} {
	upvar #0 [V $w] S
	if { $S(bin) eq "Auto" } { return [::NsTrace::AutoBin $S(trace)] }
	return [lindex $S(bin) 0]
}

proc ::nsstats::Refresh {w} {
	DrawGraph $w
}

proc ::nsstats::DrawGraph {w args} {
	upvar #0 [V $w] S
	if { ![info exists S(trace)] || ![winfo exists $w.g] } return
	set g $w.g
	$g element delete {*}[$g element names]
	$g marker delete {*}[$g marker names]
	if { $S(trace) eq "" || $S(loading) } return
	set kind $S(graph)
	set flows [Chosen $w]
	if { ![llength $flows] } {
		$g marker create text -coords {0 0} -text "Tick flows in the Graph column of the table" -name empty
		$g axis configure x -min 0 -max 1 -title ""
		$g axis configure y -min 0 -max 1 -title "" -command ""
		return
	}
	set i 0
	foreach flow $flows {
		set xs [list]; set ys [list]
		if { $kind eq "cdf" } {
			# the delays sorted, at most 600 points along the curve
			set ds [lsort -real [lmap {time d} [::NsTrace::Delays $S(trace) $flow] { expr {$d * 1000.0} }]]
			set n [llength $ds]
			set step [expr {max(1, $n / 600)}]
			for {set j 0} {$j < $n} {incr j $step} { lappend xs [lindex $ds $j]; lappend ys [expr {100.0 * ($j + 1) / $n}] }
			if { $n } { lappend xs [lindex $ds end]; lappend ys 100.0 }
		} else {
			lassign [::NsTrace::Range $S(trace)] t0 t1
			set bin [BinWidth $w]
			set n [expr {max(1, min(4000, int(ceil(($t1 - $t0) / $bin))))}]
			set t1 [expr {$t0 + $n * $bin}]
			set j 0
			foreach v [::NsTrace::Series $S(trace) $kind $flow $n $t0 $t1] {
				# the delay has no value where nothing arrived: the line breaks there
				lappend xs [expr {$t0 + ($j + 0.5) * $bin}]
				if { $v eq "" } {
					lappend ys ""
				} else {
					lappend ys [switch -- $kind { throughput { expr {$v / 1000.0} } delay { expr {$v * 1000.0} }
						bytes { expr {$v / 1000.0} } default { set v } }]
				}
				incr j
			}
		}
		set opts [list -color [dict get $S(colors) $flow] -symbol none -linewidth 2]
		if { [lindex $flow 0] eq "ack" } { lappend opts -dashes {4 3} }
		if { $kind eq "throughput" && [llength $flows] <= 3 } { lappend opts -area 1 -areaopacity 0.15 }
		if { $kind eq "cdf" } { lappend opts -smooth step }
		Pieces $g e$i [Label $flow] $xs $ys $opts
		incr i
	}
	set titles {throughput {"Time (s)" "kb/s"} delay {"Time (s)" "ms"} bytes {"Time (s)" "kB received"}
		drops {"Time (s)" "drops per bin"} cdf {"Delay (ms)" "% of packets"}}
	lassign [dict get $titles $kind] xt yt
	$g axis configure x -min "" -max "" -title $xt
	$g axis configure y -min [expr {$kind in {cdf} ? 0 : ""}] -max [expr {$kind eq "cdf" ? 100 : ""}] -title $yt
	# the time a viewer is at, when one is linked
	if { $S(cursor) ne "" && $kind ne "cdf" } { Cursor $w $S(cursor) }
}

# A line on the graph in pieces, broken where a value is empty: the first piece is named in the legend
proc ::nsstats::Pieces {g name label xs ys opts} {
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

# A line at a time on the graph, such as the play position of a NAM viewer
proc ::nsstats::Cursor {w time} {
	upvar #0 [V $w] S
	set S(cursor) $time
	set g $w.g
	if { $time eq "" || $S(graph) eq "cdf" } { catch { $g marker delete cursor }; return }
	if { [$g marker exists cursor] } {
		$g marker configure cursor -coords [list $time -Inf $time Inf]
	} else {
		$g marker create line -name cursor -coords [list $time -Inf $time Inf] -outline [rtk::palette accent] \
			-linewidth 1 -xor 1
	}
}

# ------------------------------------------------------------------ the rest

proc ::nsstats::export {w what path} {
	upvar #0 [V $w] S
	if { $S(trace) eq "" } { error "no trace read" }
	switch -- $what {
		report {
			set f [::open $path w]
			fconfigure $f -encoding utf-8
			puts -nonewline $f [::NsTrace::Report $S(trace)]
			close $f
		}
		png { $w.g export $path }
		default { ::NsTrace::Csv $S(trace) $what $path [expr {$what eq "series" ? [BinWidth $w] : ""}] }
	}
	return $path
}

proc ::nsstats::ExportChoose {w what} {
	upvar #0 [V $w] S
	if { $S(trace) eq "" } return
	set ext [expr {$what eq "report" ? ".txt" : ($what eq "png" ? ".png" : ".csv")}]
	set path [tk_getSaveFile -parent $w -initialdir [file dirname $S(file)] \
		-initialfile "[file rootname [file tail $S(file)]]-$what$ext" -defaultextension $ext]
	if { $path eq "" } return
	if { [catch { export $w $what $path } msg] } {
		$w.info configure -text "Not written: $msg"
	} else {
		$w.info configure -text "Written: $path"
	}
}

proc ::nsstats::CopyReport {w} {
	upvar #0 [V $w] S
	if { $S(trace) eq "" } return
	clipboard clear -displayof $w
	clipboard append -displayof $w [::NsTrace::Report $S(trace)]
	$w.info configure -text "The report is on the clipboard"
}

proc ::nsstats::OpenNam {w} {
	upvar #0 [V $w] S
	set nam [file rootname $S(file)].nam
	if { ![file exists $nam] } return
	if { $S(opennam) ne "" } {
		uplevel #0 [list {*}$S(opennam) $nam]
	} else {
		package require namviewer
		::namviewer::open $nam
	}
}

# Light or dark for this view alone: its tkribbon widgets take the colors of a theme of their own
proc ::nsstats::ToggleTheme {w} {
	set dark [expr {[Luma [rtk::palette bg]] < 0.5}]
	set now [rtk::themescope $w]
	if { $now ne "" } { set dark [expr {$now ne "light"}] }
	rtk::themescope $w [expr {$dark ? "light" : "darkgray"}]
}

proc ::nsstats::Luma {color} {
	lassign [winfo rgb . $color] r g b
	return [expr {($r * 0.299 + $g * 0.587 + $b * 0.114) / 65535.0}]
}

package provide nsstats 1.0
