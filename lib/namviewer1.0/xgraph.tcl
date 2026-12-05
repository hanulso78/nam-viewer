# xgraph.tcl - reads the data files of xgraph, the plotting program ns-2 scripts call at the end of a run
# ("exec xgraph out0.tr out1.tr -geometry 800x400 &"), and its command line. No drawing here: the view
# (xgview.tcl) draws what this reads.
#
# A data file holds points, one "x y" a line, in sets:
#   0.5 120.0                    a point (white space or a comma between the numbers; more columns are
#   1.0 132.5                    more sets with the same x, named after their column)
#                                an empty line ends a set
#   "TCP Reno                    a line starting with a quote names the next set (also: a line of text alone)
#   move 0 0 / draw 1 1          a new line of the set / the next point of it
#   TitleText: Throughput        options of the graph: TitleText, XUnitText, YUnitText, LogX, LogY,
#   XUnitText: Time (s)          Markers, NoLines, BarGraph; others are read and ignored
#   # comment                    lines starting with # or ; and lines of text that are not names
#
#   package require xgraph
#   set g [XGraph::New]                             a graph: options and sets
#   XGraph::Args $g {out0.tr out1.tr -t Title -geometry 800x400}   the command line of xgraph: files and options
#   XGraph::Read $g file                            the sets of a file added to the graph
#   XGraph::Sets $g                                 {name xs ys ...} of each set, as lists
#   XGraph::Option $g name                          title, xunit, yunit, logx, logy, markers, nolines, bar
#   XGraph::IsData file                             1 for a file of numbers in columns
#   XGraph::Csv $g file                             the sets as a CSV file (x and the y of each set)

namespace eval ::XGraph {
	variable counter 0
	# the options of xgraph's command line that take a value, and what they set
	variable valued {
		-t title -x xunit -y yunit -tf "" -lf "" -fn "" -bg "" -fg "" -bd "" -bw "" -lw "" -lx "" -ly ""
		-geometry "" -display "" -zg "" -zw "" -brw "" -brb "" -xrm ""
	}
	variable flags {-lnx logx -lny logy -m markers -M markers -p markers -P markers -nl nolines -bar bar
		-bb "" -tk "" -rv "" -db ""}
}

proc ::XGraph::New {} {
	variable counter
	set g ::XGraph::g[incr counter]
	namespace eval $g {
		variable opts {title "" xunit "" yunit "" logx 0 logy 0 markers 0 nolines 0 bar 0}
		variable sets {}
		variable files {}
		variable given {}	;# the options of the command line, which win over the files
	}
	return $g
}

proc ::XGraph::Delete {g} {
	catch { namespace delete $g }
}

proc ::XGraph::Option {g name} {
	if { [dict exists [set ${g}::given] $name] } { return [dict get [set ${g}::given] $name] }
	return [dict get [set ${g}::opts] $name]
}

proc ::XGraph::SetOption {g name value} {
	dict set ${g}::opts $name $value
}

proc ::XGraph::Sets {g} {
	return [set ${g}::sets]
}

proc ::XGraph::Files {g} {
	return [set ${g}::files]
}

# The files of a command line of xgraph, and its options set on the graph; "=WxH+X+Y" is a geometry
proc ::XGraph::Args {g argv} {
	variable valued
	variable flags
	set files [list]
	for { set i 0 } { $i < [llength $argv] } { incr i } {
		set a [lindex $argv $i]
		if { [dict exists $valued $a] } {
			set what [dict get $valued $a]
			set v [lindex $argv [incr i]]
			if { $what ne "" } { dict set ${g}::given $what $v }
		} elseif { [dict exists $flags $a] } {
			set what [dict get $flags $a]
			if { $what ne "" } { dict set ${g}::given $what 1 }
		} elseif { [string index $a 0] eq "=" } {
			continue
		} elseif { [string index $a 0] eq "-" && ![file exists $a] } {
			# another option of xgraph: a color of a set (-0 red), a font, ...; its value is skipped when it
			# is not a file
			set next [lindex $argv [expr {$i + 1}]]
			if { $next ne "" && [string index $next 0] ne "-" && ![file exists $next] } { incr i }
		} else {
			lappend files $a
		}
	}
	return $files
}

# Is the file one of numbers in columns? (the first lines that are not empty, comments or options)
proc ::XGraph::IsData {path} {
	if { [catch { open $path r } f] } { return 0 }
	fconfigure $f -encoding iso8859-1
	set text [read $f 4096]
	close $f
	set numbers 0
	set others 0
	foreach line [lrange [split $text \n] 0 end-1] {
		set line [string trim $line]
		if { $line eq "" || [string index $line 0] in {# ; \"} || [regexp {^[A-Za-z.0-9]+\s*:} $line] } continue
		if { [regexp {^(move|draw)\s} $line] } { incr numbers; continue }
		set cols [Columns $line]
		if { [llength $cols] >= 2 && [Numbers $cols] } { incr numbers } else { incr others }
		if { $numbers + $others >= 20 } break
	}
	return [expr {$numbers > 0 && $others <= $numbers / 10}]
}

proc ::XGraph::Columns {line} {
	return [regexp -all -inline {[^\s,]+} $line]
}

proc ::XGraph::Numbers {cols} {
	foreach c $cols {
		if { ![string is double -strict $c] } { return 0 }
	}
	return 1
}

# Reads a data file into the graph: its sets are added after those there
proc ::XGraph::Read {g path} {
	set f [open $path r]
	fconfigure $f -encoding utf-8
	catch { fconfigure $f -profile replace }
	set text [read $f]
	close $f
	lappend ${g}::files $path
	ReadText $g $text [file tail $path]
}

proc ::XGraph::ReadText {g text name} {
	upvar #0 ${g}::sets sets
	set base $name
	set label ""
	set count 0
	# the set being read: its x and y, or of each column
	set xs [list]; set yss [list]
	set flush {
		if { [llength $xs] } {
			set k 0
			foreach ys $yss {
				set n [expr {$label ne "" ? $label : $base}]
				if { $count && $label eq "" } { append n " ($count)" }
				if { [llength $yss] > 1 } { append n " [expr {$k + 2}]" }
				lappend sets [list $n $xs $ys]
				incr k
			}
			incr count
		}
		set xs [list]; set yss [list]; set label ""
	}
	foreach line [split $text \n] {
		set line [string trim $line]
		if { $line eq "" } { eval $flush; continue }
		set c [string index $line 0]
		if { $c eq "#" || $c eq ";" } continue
		if { $c eq "\"" } {
			eval $flush
			set label [string trim [string trim $line \"]]
			continue
		}
		if { [regexp {^([A-Za-z.0-9]+)\s*:\s*(.*)$} $line -> key value] } {
			Setting $g $key $value
			continue
		}
		if { [regexp {^(move|draw)\s+(.*)$} $line -> how rest] } {
			if { $how eq "move" } {
				set keep $label
				eval $flush
				set label $keep
			}
			set line $rest
		}
		set cols [Columns $line]
		if { [llength $cols] < 2 || ![Numbers $cols] } {
			# a line of text alone names the next set
			if { [llength $cols] && ![string is double -strict [lindex $cols 0]] } {
				eval $flush
				set label $line
			}
			continue
		}
		lappend xs [expr {double([lindex $cols 0])}]
		set k 0
		foreach v [lrange $cols 1 end] {
			if { $k >= [llength $yss] } {
				# a column that starts later: empty values before it
				lappend yss [lrepeat [expr {[llength $xs] - 1}] ""]
			}
			set ys [lindex $yss $k]
			lset yss $k {}
			lappend ys [expr {double($v)}]
			lset yss $k $ys
			incr k
		}
		# columns missing on this line
		for {} { $k < [llength $yss] } { incr k } {
			set ys [lindex $yss $k]
			lset yss $k {}
			lappend ys ""
			lset yss $k $ys
		}
	}
	eval $flush
	return [llength $sets]
}

# An option written in the file
proc ::XGraph::Setting {g key value} {
	set on [expr {[string tolower $value] in {1 on true yes}}]
	switch -- [string tolower $key] {
		titletext { SetOption $g title $value }
		xunittext { SetOption $g xunit $value }
		yunittext { SetOption $g yunit $value }
		logx { SetOption $g logx $on }
		logy { SetOption $g logy $on }
		markers - largepixels - pixelmarkers { if { $on } { SetOption $g markers 1 } }
		nolines { SetOption $g nolines $on }
		bargraph { SetOption $g bar $on }
	}
}

# The sets as CSV: a column of x and one of y for each set, a row for each point
proc ::XGraph::Csv {g path} {
	set f [open $path w]
	fconfigure $f -encoding utf-8
	puts -nonewline $f [CsvText $g]
	close $f
	return $path
}

proc ::XGraph::CsvText {g} {
	set sets [Sets $g]
	set head [list]
	set n 0
	foreach s $sets {
		lassign $s name xs
		lappend head [CsvField "$name x"] [CsvField "$name y"]
		set n [expr {max($n, [llength $xs])}]
	}
	set out [join $head ,]\n
	for { set i 0 } { $i < $n } { incr i } {
		set row [list]
		foreach s $sets {
			lassign $s name xs ys
			lappend row [lindex $xs $i] [lindex $ys $i]
		}
		append out [join $row ,]\n
	}
	return $out
}

proc ::XGraph::CsvField {v} {
	if { [regexp {[",\n]} $v] } { return "\"[string map {\" \"\"} $v]\"" }
	return $v
}
