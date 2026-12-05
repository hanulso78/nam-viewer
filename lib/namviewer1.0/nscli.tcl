# nscli.tcl - the command line of NAM Viewer: the numbers of ns-2's packet traces without a window, for
# scripts that run many simulations (instead of awk). Tcl only, no Tk.
#
#   nam-viewer --summary out1.tr out2.tr ...        a CSV row of totals for each trace
#   nam-viewer --report out.tr                      the report as text (totals, flows, links or nodes, drops)
#   nam-viewer --csv flows|links|nodes|drops|series|delays out.tr ?--bin seconds?
#   nam-viewer --xgraph-data throughput|delay|drops|bytes out.tr ?--bin seconds? ?--flows type?
#                                                   a data file for xgraph (and NAM Viewer): a set per flow
#   ... -o file                                     into a file instead of the standard output
#
#   package require nscli
#   nscli::main $argv        the exit code: 0, 1 for an error, 2 for a wrong command line

package require nstrace

namespace eval ::nscli {
	variable usage {Usage:
  nam-viewer ?file.nam|file.tr|data ...?            open the files in the window
  nam-viewer -xgraph data ... ?xgraph-option ...?    the data files on one graph, as xgraph
  nam-viewer --summary file.tr ...                   a CSV row of totals for each packet trace
  nam-viewer --report file.tr                        the report as text
  nam-viewer --csv flows|links|nodes|drops|series|delays file.tr ?--bin seconds?
  nam-viewer --xgraph-data throughput|delay|drops|bytes file.tr ?--bin seconds? ?--type tcp|cbr|...?
                                                     a data file for xgraph, a set for each flow
Options of the commands:
  -o file          write into the file instead of the standard output
  --bin seconds    the time step of series (default: about a hundredth of the run)
  --type name      only the flows of this packet type (tcp, cbr, ack, ...)
  --help, --version}
	variable version 1.1
}

# Is this a command line for nscli (a first argument --something)?
proc ::nscli::wanted {argv} {
	return [string match --* [lindex $argv 0]]
}

proc ::nscli::main {argv} {
	variable usage
	variable version
	if { [catch { Parse $argv } opts] } {
		Err "nam-viewer: $opts"
		Err "Try: nam-viewer --help"
		return 2
	}
	set cmd [dict get $opts cmd]
	if { $cmd eq "--help" } { Out $usage\n $opts; return 0 }
	if { [info exists ::app::version] } { set version $::app::version }
	if { $cmd eq "--version" } { Out "NAM Viewer $version\n" $opts; return 0 }
	if { [catch { Run $opts } msg] } {
		Err "nam-viewer: $msg"
		return 1
	}
	return 0
}

proc ::nscli::Parse {argv} {
	set opts [dict create cmd [lindex $argv 0] what "" files {} out "" bin "" type ""]
	set cmd [lindex $argv 0]
	if { $cmd ni {--summary --report --csv --xgraph-data --help -h --version} } { error "unknown command $cmd" }
	if { $cmd eq "-h" } { dict set opts cmd --help }
	set rest [lrange $argv 1 end]
	for { set i 0 } { $i < [llength $rest] } { incr i } {
		set a [lindex $rest $i]
		switch -- $a {
			-o - --output { dict set opts out [Value $rest [incr i] $a] }
			--bin { dict set opts bin [Value $rest [incr i] $a] }
			--type { dict set opts type [Value $rest [incr i] $a] }
			default {
				if { [string match -* $a] && ![file exists $a] } { error "unknown option $a" }
				dict lappend opts files $a
			}
		}
	}
	if { $cmd in {--csv --xgraph-data} } {
		set what [lindex [dict get $opts files] 0]
		set kinds [expr {$cmd eq "--csv" ? {flows links nodes drops series delays} : {throughput delay drops bytes}}]
		if { $what ni $kinds } { error "$cmd wants one of: [join $kinds {, }]" }
		dict set opts what $what
		dict set opts files [lrange [dict get $opts files] 1 end]
	}
	if { [dict get $opts cmd] in {--report --csv --xgraph-data} && [llength [dict get $opts files]] != 1 } {
		error "[dict get $opts cmd] wants one packet trace"
	}
	if { [dict get $opts cmd] eq "--summary" && ![llength [dict get $opts files]] } {
		error "--summary wants packet traces"
	}
	set bin [dict get $opts bin]
	if { $bin ne "" && (![string is double -strict $bin] || $bin <= 0) } { error "--bin wants seconds, not $bin" }
	return $opts
}

proc ::nscli::Value {list i option} {
	if { $i >= [llength $list] } { error "$option wants a value" }
	return [lindex $list $i]
}

proc ::nscli::Load {path} {
	if { ![file isfile $path] } { error "no such file: $path" }
	if { ![::NsTrace::IsTrace $path] } { error "not a packet trace of ns-2: $path" }
	return [::NsTrace::Load $path]
}

proc ::nscli::Run {opts} {
	set out ""
	set files [dict get $opts files]
	switch -- [dict get $opts cmd] {
		--summary {
			set keys {sent received dropped loss throughput delay duration flows bytes format}
			append out [join [concat file $keys] ,]\n
			foreach path $files {
				set t [Load $path]
				set s [::NsTrace::Summary $t]
				set row [list [::NsTrace::CsvField $path]]
				foreach k $keys {
					set v [dict get $s $k]
					if { $k in {loss throughput duration} } { set v [format %.6g $v] }
					if { $k eq "delay" && $v ne "" } { set v [format %.6g $v] }
					lappend row $v
				}
				append out [join $row ,]\n
				::NsTrace::Delete $t
			}
		}
		--report {
			set t [Load [lindex $files 0]]
			set out [::NsTrace::Report $t]
			::NsTrace::Delete $t
		}
		--csv {
			set t [Load [lindex $files 0]]
			set what [dict get $opts what]
			set bin [expr {$what eq "series" ? [Bin $t $opts] : ""}]
			set out [::NsTrace::CsvText $t $what $bin]
			::NsTrace::Delete $t
		}
		--xgraph-data {
			set t [Load [lindex $files 0]]
			set out [XGraphData $t [dict get $opts what] [Bin $t $opts] [dict get $opts type]]
			::NsTrace::Delete $t
		}
	}
	Out $out $opts
}

proc ::nscli::Bin {t opts} {
	if { [dict get $opts bin] ne "" } { return [dict get $opts bin] }
	return [::NsTrace::AutoBin $t]
}

# A series of each flow as a data file of xgraph: throughput in Mb/s, delay in ms, drops and kB a bin
proc ::nscli::XGraphData {t kind bin type} {
	set units {throughput {"Throughput" "Mb/s"} delay {"Delay" "ms"} drops {"Drops" "drops per bin"}
		bytes {"Bytes received" "kB"}}
	lassign [dict get $units $kind] title unit
	set s [::NsTrace::Summary $t]
	set out "TitleText: $title ([file tail [dict get $s file]])\nXUnitText: Time (s)\nYUnitText: $unit\n"
	lassign [::NsTrace::Range $t] t0 t1
	set n [expr {max(1, int(ceil(($t1 - $t0) / $bin)))}]
	foreach flow [::NsTrace::Flows $t] {
		if { $type ne "" && [lindex $flow 0] ne $type } continue
		append out "\n\"[lindex $flow 0] [lindex $flow 1] -> [lindex $flow 2]\n"
		set j 0
		foreach v [::NsTrace::Series $t $kind $flow $n $t0 [expr {$t0 + $n * $bin}]] {
			set x [expr {$t0 + ($j + 0.5) * $bin}]
			incr j
			if { $v eq "" } continue
			set y [switch -- $kind { throughput { expr {$v / 1e6} } delay { expr {$v * 1000.0} }
				bytes { expr {$v / 1000.0} } default { set v } }]
			append out [format "%.6g %.6g\n" $x $y]
		}
	}
	return $out
}

proc ::nscli::Out {text opts} {
	set path [dict get $opts out]
	if { $path eq "" } {
		fconfigure stdout -encoding utf-8
		puts -nonewline stdout $text
		flush stdout
	} else {
		set f [open $path w]
		fconfigure $f -encoding utf-8
		puts -nonewline $f $text
		close $f
	}
}

proc ::nscli::Err {text} {
	catch { puts stderr $text }
}
