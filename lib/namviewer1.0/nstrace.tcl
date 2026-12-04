# nstrace.tcl - reads the packet trace of ns-2 (the .tr file of $ns trace-all) and counts what happened to
# each flow: the packets sent, received and dropped, the bytes, the throughput, the delays and their jitter,
# over the whole run and over time; the traffic and drops of each link (wired) or node (wireless), and the
# reasons of the drops. The numbers people usually get from awk scripts, with CSV files to take away.
#
# Three formats, found from the lines themselves:
#   wired          + 1.84375 0 2 cbr 210 ------- 0 0.0 3.1 225 610
#                  event time from to type size flags fid src.port dst.port seq uid
#   wireless (old) s 10.000000000 _0_ AGT  --- 0 cbr 512 [0 0 0 0] ------- [0:0 1:0 32 0] [0] 0 0
#                  event time _node_ layer reason uid type size [mac] flags [src:port dst:port ttl next] ...
#   wireless (new) s -t 10.0 -Hs 0 -Hd -2 -Ni 0 -Nx 5.0 -Ny 2.0 -Nl AGT -Nw --- -Is 0.0 -Id 1.0 -It cbr
#                  -Il 512 -If 0 -Ii 0 ...                ($ns use-newtrace)
#
# A packet of a flow is sent where it starts: its first "+" at its source node (wired), "s" at the agent
# layer of its source (wireless); received at the agent of its destination ("r" on a link into it, wired).
# The delay is the time between the two for the same packet id.
#
#   package require nstrace
#   set t [NsTrace::Load out.tr]
#   NsTrace::Summary $t                 dict: format, duration, sent, received, dropped, bytes, ...
#   NsTrace::Flows $t                   the flows, the busiest first: "type src dst" (src and dst node.port)
#   NsTrace::Flow $t $flow              dict: sent received dropped loss bytes throughput delay ...
#   NsTrace::Series $t throughput|delay|drops|bytes $flow $n     n values over the run
#   NsTrace::Csv $t flows|links|nodes|drops|series|delays file ?bin?
#   NsTrace::Report $t                  the summary as text

namespace eval ::NsTrace {
	variable counter 0
	# the width of the parts of time counted for the series, in seconds
	variable bucket 0.01
}

proc ::NsTrace::Load {path {progress ""}} {
	set f [open $path r]
	fconfigure $f -encoding iso8859-1 -translation auto -buffersize 1048576
	try {
		set t [Parse $f [file size $path] $progress]
		set ${t}::file $path
	} finally {
		close $f
	}
	return $t
}

proc ::NsTrace::LoadText {text} {
	set f [file tempfile tmp]
	puts -nonewline $f $text
	seek $f 0
	try {
		set t [Parse $f [string length $text] ""]
	} finally {
		close $f
		catch { file delete $tmp }
	}
	return $t
}

proc ::NsTrace::Delete {t} {
	catch { namespace delete $t }
}

# The format of a trace from a few of its lines: wired, wireless, newwireless, or "" if none
proc ::NsTrace::Format {lines} {
	foreach line $lines {
		# the new wireless lines have the node's fields (-Ni, -Nl); a .nam file's look alike without them
		if { [regexp {^[srfdD] -t \S+ .*-N[il] } $line] } { return newwireless }
		if { [regexp {^[srfdDN] \S+ _\d+_ } $line] } { return wireless }
		if { [regexp {^[-+rdh] [\d.e+-]+ \d+ \d+ \S+ \d+ \S+ -?\d+ \S+ \S+ -?\d+ \d+} $line] } { return wired }
	}
	return ""
}

# Whether a file is a trace of ns-2, from its start
proc ::NsTrace::IsTrace {path} {
	if { [catch { open $path r } f] } { return 0 }
	fconfigure $f -encoding iso8859-1
	set text [read $f 4096]
	close $f
	return [expr {[Format [lrange [split $text \n] 0 end-1]] ne ""}]
}

proc ::NsTrace::Parse {f size progress} {
	variable counter
	variable bucket
	set t ::NsTrace::t[incr counter]
	namespace eval $t {
		variable file ""
		variable format ""
		variable tmin ""
		variable tmax 0.0
		variable lines 0
		variable bad 0
		variable types				;# array type -> events
		variable flows [dict create] ;# flow -> {type src dst fid}
		variable sent; variable recv; variable drops; variable bytes; variable first; variable last
		variable dn; variable dsum; variable dmin; variable dmax; variable jit; variable prev
		variable rb					;# array "flow,bucket" -> bytes received
		variable ds					;# array "flow,bucket" -> sum of the delays
		variable dc					;# array "flow,bucket" -> packets received
		variable lb					;# array "flow,bucket" -> drops
		variable delays				;# array flow -> "time delay\n" for each packet received
		variable born				;# array uid -> time sent
		variable links [dict create] ;# "from to" -> dict: packets bytes drops maxq first last
		variable inq				;# array "from,to" -> packets in its queue
		variable nodes [dict create] ;# node -> dict: sent received forwarded dropped
		variable reasons [dict create] ;# "layer reason" -> drops
	}
	upvar #0 ${t}::format format ${t}::tmin tmin ${t}::tmax tmax ${t}::lines lines ${t}::bad bad \
		${t}::types types ${t}::flows flows ${t}::sent sent ${t}::recv recv ${t}::drops drops \
		${t}::bytes bytes ${t}::first first ${t}::last last ${t}::dn dn ${t}::dsum dsum ${t}::dmin dmin \
		${t}::dmax dmax ${t}::jit jit ${t}::prev prev ${t}::rb rb ${t}::ds ds ${t}::dc dc ${t}::lb lb \
		${t}::delays delays ${t}::born born ${t}::links links ${t}::inq inq ${t}::nodes nodes \
		${t}::reasons reasons

	# the format from the first lines that tell it
	set head [list]
	set ahead [list]
	while { [llength $head] < 50 && [gets $f line] >= 0 } {
		lappend ahead $line
		if { [string trim $line] ne "" } { lappend head $line }
	}
	set format [Format $head]
	if { $format eq "" } {
		namespace delete $t
		error "not a packet trace of ns-2"
	}
	set read 0
	set next 1048576
	set pending $ahead
	while { 1 } {
		if { [llength $pending] } {
			set line [lindex $pending 0]
			set pending [lrange $pending 1 end]
		} elseif { [gets $f line] < 0 } {
			break
		}
		incr lines
		incr read [expr {[string length $line] + 1}]
		if { $progress ne "" && $read >= $next } {
			set next [expr {$read + 1048576}]
			{*}$progress [expr {min(1.0, double($read) / max(1, $size))}]
		}
		# one event: ev time node layer reason uid type size src dst (the wired: from to fid seq)
		switch -- $format {
			wired {
				if { [scan $line "%1s %f %d %d %s %d %s %d %s %s %d %d" ev time from to type size flags fid src dst seq uid] != 12 } {
					if { [string trim $line] ne "" } { incr bad }
					continue
				}
				set layer ""; set reason ""
			}
			wireless {
				# scan, not a regexp: forty times faster on the millions of lines of a long run
				set n [scan $line "%1s %f _%d_ %s %s %d %s %d \[%*\[^\]\]\] %*s \[%d:%d %d:%d" \
					ev time node layer reason uid type size sn sp dn_ dp]
				if { $n != 12 || $ev ni {s r f d D} } {
					# ARP and the like carry no addresses: only their drops are counted
					if { $n >= 7 && $ev in {d D} } {
						dict incr reasons "$layer $reason"
						Node nodes $node dropped
						incr types($type)
					} elseif { ![regexp {^[MNsrfdD] } $line] && [string trim $line] ne "" } {
						incr bad
					}
					continue
				}
				set src $sn.$sp; set dst $dn_.$dp
			}
			newwireless {
				if { ![regexp {^([srfdD]) (-t .*)$} $line -> ev rest] || [catch { dict create {*}$rest } a]
						|| ![dict exists $a -t] || ![dict exists $a -Ii] } {
					if { ![regexp {^[MNsrfdDv] } $line] && [string trim $line] ne "" } { incr bad }
					continue
				}
				set time [dict get $a -t]
				set node [Get $a -Ni 0]
				set layer [Get $a -Nl ""]
				set reason [Get $a -Nw ---]
				set uid [dict get $a -Ii]
				set type [Get $a -It [Get $a -Pn ""]]
				set size [Get $a -Il 0]
				set src [Get $a -Is ""]
				set dst [Get $a -Id ""]
				if { $src eq "" || $dst eq "" } {
					if { $ev in {d D} } { dict incr reasons "$layer $reason"; Node nodes $node dropped }
					continue
				}
			}
		}
		incr types($type)
		if { $tmin eq "" || $time < $tmin } { set tmin $time }
		if { $time > $tmax } { set tmax $time }
		set flow "$type $src $dst"
		set srcNode [lindex [split $src .] 0]
		set dstNode [lindex [split $dst .] 0]
		set b [expr {int($time / $bucket)}]

		if { $format eq "wired" } {
			switch -- $ev {
				+ {
					if { $from == $srcNode && ![info exists born($uid)] } {
						set born($uid) $time
						Sent $t $flow $type $src $dst $fid
					}
					Link links "$from $to" $time maxq [incr inq($from,$to)]
				}
				- {
					if { [info exists inq($from,$to)] && $inq($from,$to) > 0 } { incr inq($from,$to) -1 }
				}
				r {
					Link links "$from $to" $time packets $size
					if { $to == $dstNode } { Received $t $flow $uid $time $size $b }
				}
				d {
					Link links "$from $to" $time drops 1
					if { [info exists inq($from,$to)] && $inq($from,$to) > 0 } { incr inq($from,$to) -1 }
					Dropped $t $flow $uid $b
				}
			}
		} else {
			if { $layer eq "AGT" } {
				if { $ev eq "s" && $node == $srcNode && ![info exists born($uid)] } {
					set born($uid) $time
					Sent $t $flow $type $src $dst ""
					Node nodes $node sent
				} elseif { $ev eq "r" && $node == $dstNode } {
					Received $t $flow $uid $time $size $b
					Node nodes $node received
				}
			} elseif { $ev eq "f" } {
				Node nodes $node forwarded
			}
			if { $ev in {d D} } {
				dict incr reasons "$layer $reason"
				Node nodes $node dropped
				# a packet of a flow lost on the way (not a routing packet dropped at a node it was not for)
				if { [dict exists $flows $flow] } { Dropped $t $flow $uid $b }
			}
		}
	}
	if { $tmin eq "" } { set tmin 0.0 }
	array unset born
	return $t
}

proc ::NsTrace::Get {d key default} {
	if { [dict exists $d $key] } { return [dict get $d $key] }
	return $default
}

# A link of a wired trace: a packet received (packets, its size), a drop, or its queue's length
proc ::NsTrace::Link {var key time what n} {
	upvar 1 $var links
	if { ![dict exists $links $key] } {
		dict set links $key [dict create packets 0 bytes 0 drops 0 maxq 0 first $time last $time]
	}
	switch -- $what {
		packets {
			dict set links $key packets [expr {[dict get $links $key packets] + 1}]
			dict set links $key bytes [expr {[dict get $links $key bytes] + $n}]
			dict set links $key last $time
		}
		drops { dict set links $key drops [expr {[dict get $links $key drops] + 1}] }
		maxq { if { $n > [dict get $links $key maxq] } { dict set links $key maxq $n } }
	}
}

proc ::NsTrace::Node {var node what} {
	upvar 1 $var nodes
	if { ![dict exists $nodes $node] } {
		dict set nodes $node [dict create sent 0 received 0 forwarded 0 dropped 0]
	}
	dict with nodes $node { incr $what }
}

proc ::NsTrace::Sent {t flow type src dst fid} {
	upvar #0 ${t}::flows flows ${t}::sent sent
	if { ![dict exists $flows $flow] } {
		dict set flows $flow [list $type $src $dst $fid]
		foreach v {sent recv drops bytes dn dsum jit} { set ${t}::${v}($flow) 0 }
	}
	incr sent($flow)
}

proc ::NsTrace::Received {t flow uid time size b} {
	upvar #0 ${t}::born born ${t}::flows flows
	if { ![dict exists $flows $flow] || ![info exists born($uid)] } return
	upvar #0 ${t}::recv recv ${t}::bytes bytes ${t}::first first ${t}::last last ${t}::dn dn \
		${t}::dsum dsum ${t}::dmin dmin ${t}::dmax dmax ${t}::jit jit ${t}::prev prev ${t}::rb rb \
		${t}::ds ds ${t}::dc dc ${t}::delays delays
	set d [expr {$time - $born($uid)}]
	unset born($uid)
	incr recv($flow)
	incr bytes($flow) $size
	if { ![info exists first($flow)] } { set first($flow) $time }
	set last($flow) $time
	incr dn($flow)
	set dsum($flow) [expr {$dsum($flow) + $d}]
	if { ![info exists dmin($flow)] || $d < $dmin($flow) } { set dmin($flow) $d }
	if { ![info exists dmax($flow)] || $d > $dmax($flow) } { set dmax($flow) $d }
	if { [info exists prev($flow)] } { set jit($flow) [expr {$jit($flow) + abs($d - $prev($flow))}] }
	set prev($flow) $d
	incr rb($flow,$b) $size
	set ds($flow,$b) [expr {([info exists ds($flow,$b)] ? $ds($flow,$b) : 0.0) + $d}]
	incr dc($flow,$b)
	append delays($flow) $time " " $d \n
}

proc ::NsTrace::Dropped {t flow uid b} {
	upvar #0 ${t}::flows flows ${t}::drops drops ${t}::lb lb ${t}::born born
	if { ![dict exists $flows $flow] } return
	incr drops($flow)
	incr lb($flow,$b)
	unset -nocomplain born($uid)
}

# ------------------------------------------------------------------ questions

proc ::NsTrace::Range {t} {
	return [list [set ${t}::tmin] [set ${t}::tmax]]
}

# The flows, the most bytes received first
proc ::NsTrace::Flows {t} {
	upvar #0 ${t}::flows flows ${t}::bytes bytes ${t}::sent sent
	set list [list]
	dict for {flow meta} $flows { lappend list [list $flow $bytes($flow) $sent($flow)] }
	return [lmap e [lsort -integer -decreasing -index 1 [lsort -integer -decreasing -index 2 $list]] {
		lindex $e 0
	}]
}

proc ::NsTrace::Flow {t flow} {
	upvar #0 ${t}::flows flows ${t}::sent sent ${t}::recv recv ${t}::drops drops ${t}::bytes bytes \
		${t}::first first ${t}::last last ${t}::dn dn ${t}::dsum dsum ${t}::dmin dmin ${t}::dmax dmax \
		${t}::jit jit
	lassign [dict get $flows $flow] type src dst fid
	set d [dict create type $type src $src dst $dst fid $fid sent $sent($flow) received $recv($flow) \
		dropped $drops($flow) bytes $bytes($flow)]
	dict set d loss [expr {$sent($flow) > 0 ? 100.0 * max(0, $sent($flow) - $recv($flow)) / $sent($flow) : 0.0}]
	# the throughput over the time packets arrived
	set span [expr {[info exists first($flow)] ? $last($flow) - $first($flow) : 0.0}]
	dict set d first [expr {[info exists first($flow)] ? $first($flow) : ""}]
	dict set d last [expr {[info exists last($flow)] ? $last($flow) : ""}]
	dict set d throughput [expr {$span > 0 ? $bytes($flow) * 8.0 / $span : 0.0}]
	if { $dn($flow) > 0 } {
		dict set d delay [expr {$dsum($flow) / $dn($flow)}]
		dict set d mindelay $dmin($flow)
		dict set d maxdelay $dmax($flow)
		dict set d jitter [expr {$dn($flow) > 1 ? $jit($flow) / ($dn($flow) - 1) : 0.0}]
	} else {
		foreach k {delay mindelay maxdelay jitter} { dict set d $k "" }
	}
	return $d
}

# The links of a wired trace, "from to" sorted: dict packets bytes drops maxq first last rate
proc ::NsTrace::Links {t} {
	upvar #0 ${t}::links links
	set out [list]
	foreach key [lsort -dictionary [dict keys $links]] {
		set l [dict get $links $key]
		set span [expr {[dict get $l last] - [dict get $l first]}]
		dict set l rate [expr {$span > 0 ? [dict get $l bytes] * 8.0 / $span : 0.0}]
		lappend out $key $l
	}
	return $out
}

# The nodes of a wireless trace: dict sent received forwarded dropped
proc ::NsTrace::Nodes {t} {
	upvar #0 ${t}::nodes nodes
	set out [list]
	foreach id [lsort -integer [dict keys $nodes]] { lappend out $id [dict get $nodes $id] }
	return $out
}

# The drops by "layer reason" (wireless), the most first; by link for a wired trace
proc ::NsTrace::DropReasons {t} {
	upvar #0 ${t}::reasons reasons ${t}::format format
	if { $format eq "wired" } {
		set reasons [dict create]
		foreach {key l} [Links $t] {
			if { [dict get $l drops] } { dict set reasons "queue [join $key { → }]" [dict get $l drops] }
		}
	}
	return [lsort -stride 2 -index 1 -integer -decreasing $reasons]
}

proc ::NsTrace::Summary {t} {
	upvar #0 ${t}::format format ${t}::lines lines ${t}::bad bad ${t}::types types ${t}::file file
	lassign [Range $t] t0 t1
	set s 0; set r 0; set d 0; set bytes 0; set dsum 0.0; set dn 0
	foreach flow [Flows $t] {
		set f [Flow $t $flow]
		incr s [dict get $f sent]; incr r [dict get $f received]; incr d [dict get $f dropped]
		incr bytes [dict get $f bytes]
		if { [dict get $f delay] ne "" } {
			set dsum [expr {$dsum + [dict get $f delay] * [dict get $f received]}]
			incr dn [dict get $f received]
		}
	}
	set all 0
	foreach k [array names types] { incr all $types($k) }
	return [dict create file $file format $format lines $lines bad $bad events $all start $t0 end $t1 \
		duration [expr {$t1 - $t0}] flows [dict size [set ${t}::flows]] sent $s received $r dropped $d \
		bytes $bytes loss [expr {$s > 0 ? 100.0 * max(0, $s - $r) / $s : 0.0}] \
		throughput [expr {$t1 > $t0 ? $bytes * 8.0 / ($t1 - $t0) : 0.0}] \
		delay [expr {$dn > 0 ? $dsum / $dn : ""}] types [lsort -stride 2 -index 1 -integer -decreasing [array get types]]]
}

# n values over the run (or from t0 to t1) of a flow: throughput (bits/s), delay (s, "" where nothing
# arrived), drops (count), bytes (received so far)
proc ::NsTrace::Series {t kind flow n {t0 ""} {t1 ""}} {
	variable bucket
	upvar #0 ${t}::rb rb ${t}::ds ds ${t}::dc dc ${t}::lb lb
	lassign [Range $t] r0 r1
	if { $t0 eq "" } { set t0 $r0 }
	if { $t1 eq "" } { set t1 $r1 }
	set span [expr {max(1e-9, $t1 - $t0)}]
	set w [expr {$span / $n}]
	# the buckets in each bin
	set out [list]
	set total 0
	if { $kind eq "bytes" } {
		foreach name [array names rb "$flow,*"] {
			if { [lindex [split $name ,] end] * $bucket < $t0 } { incr total $rb($name) }
		}
	}
	for {set i 0} {$i < $n} {incr i} {
		set b0 [expr {int(($t0 + $i * $w) / $bucket)}]
		set b1 [expr {int(($t0 + ($i + 1) * $w) / $bucket)}]
		if { $b1 <= $b0 } { set b1 [expr {$b0 + 1}] }
		set sum 0; set dsum 0.0; set count 0
		for {set b $b0} {$b < $b1} {incr b} {
			switch -- $kind {
				throughput - bytes { if { [info exists rb($flow,$b)] } { incr sum $rb($flow,$b) } }
				delay {
					if { [info exists dc($flow,$b)] } {
						set dsum [expr {$dsum + $ds($flow,$b)}]
						incr count $dc($flow,$b)
					}
				}
				drops { if { [info exists lb($flow,$b)] } { incr sum $lb($flow,$b) } }
			}
		}
		switch -- $kind {
			throughput { lappend out [expr {$sum * 8.0 / (($b1 - $b0) * $bucket)}] }
			bytes { incr total $sum; lappend out $total }
			delay { lappend out [expr {$count ? $dsum / $count : ""}] }
			drops { lappend out $sum }
		}
	}
	return $out
}

# The delays of a flow: a list "time delay ..." for each packet received
proc ::NsTrace::Delays {t flow} {
	upvar #0 ${t}::delays delays
	if { ![info exists delays($flow)] } { return {} }
	return [string trim $delays($flow)]
}

# ------------------------------------------------------------------ CSV and text

proc ::NsTrace::Csv {t what path {bin ""}} {
	set f [open $path w]
	fconfigure $f -encoding utf-8 -translation crlf
	try {
		puts -nonewline $f [CsvText $t $what $bin]
	} finally {
		close $f
	}
}

proc ::NsTrace::CsvText {t what {bin ""}} {
	set rows [list]
	switch -- $what {
		flows {
			lappend rows {type src dst fid sent received dropped loss_percent bytes throughput_bps
				delay_avg_s delay_min_s delay_max_s jitter_s first_s last_s}
			foreach flow [Flows $t] {
				set f [Flow $t $flow]
				lappend rows [list {*}[lmap k {type src dst fid} { dict get $f $k }]  {*}[lmap k {sent received dropped loss bytes throughput delay mindelay maxdelay jitter
						first last} { Fmt [dict get $f $k] }]]
			}
		}
		links {
			lappend rows {from to packets bytes rate_bps drops max_queue first_s last_s}
			foreach {key l} [Links $t] {
				lassign $key from to
				lappend rows [list $from $to {*}[lmap k {packets bytes rate drops maxq first last} { Fmt [dict get $l $k] }]]
			}
		}
		nodes {
			lappend rows {node sent received forwarded dropped}
			foreach {id n} [Nodes $t] {
				lappend rows [list $id {*}[lmap k {sent received forwarded dropped} { dict get $n $k }]]
			}
		}
		drops {
			lappend rows {where drops}
			foreach {k n} [DropReasons $t] { lappend rows [list $k $n] }
		}
		series {
			# a row each bin: the time and the throughput, delay and drops of each flow
			lassign [Range $t] t0 t1
			if { $bin eq "" || $bin <= 0 } { set bin [AutoBin $t] }
			set n [expr {max(1, int(ceil(($t1 - $t0) / $bin)))}]
			set t1 [expr {$t0 + $n * $bin}]
			set head [list time_s]
			set cols [list]
			foreach flow [Flows $t] {
				set name [string map {" " _} $flow]
				lappend head ${name}_throughput_bps ${name}_delay_s ${name}_drops
				lappend cols [Series $t throughput $flow $n $t0 $t1] [Series $t delay $flow $n $t0 $t1] \
					[Series $t drops $flow $n $t0 $t1]
			}
			lappend rows $head
			for {set i 0} {$i < $n} {incr i} {
				set row [list [Fmt [expr {$t0 + ($i + 1) * $bin}]]]
				foreach c $cols { lappend row [Fmt [lindex $c $i]] }
				lappend rows $row
			}
		}
		delays {
			lappend rows {type src dst time_s delay_s}
			foreach flow [Flows $t] {
				lassign $flow type src dst
				foreach {time d} [Delays $t $flow] { lappend rows [list $type $src $dst $time [Fmt $d]] }
			}
		}
		default { error "unknown table \"$what\": flows, links, nodes, drops, series or delays" }
	}
	set out ""
	foreach row $rows { append out [join [lmap v $row { CsvField $v }] ,] \n }
	return $out
}

proc ::NsTrace::CsvField {v} {
	if { [regexp {[",\n]} $v] } { return "\"[string map {\" \"\"} $v]\"" }
	return $v
}

proc ::NsTrace::Fmt {v} {
	if { [string is double -strict $v] && ![string is integer -strict $v] } { return [format %.6g $v] }
	return $v
}

# A bin for the series: about 100 of them over the run, a round number
proc ::NsTrace::AutoBin {t} {
	lassign [Range $t] t0 t1
	set raw [expr {max(0.01, ($t1 - $t0) / 100.0)}]
	foreach step {0.01 0.02 0.05 0.1 0.2 0.5 1 2 5 10 20 50 100} {
		if { $step >= $raw } { return $step }
	}
	return 100
}

proc ::NsTrace::Rate {bps} {
	if { $bps eq "" } { return "-" }
	if { $bps >= 1e6 } { return "[format %.3g [expr {$bps / 1e6}]] Mb/s" }
	if { $bps >= 1e3 } { return "[format %.3g [expr {$bps / 1e3}]] kb/s" }
	return "[format %.3g $bps] b/s"
}

proc ::NsTrace::Seconds {s} {
	if { $s eq "" } { return "-" }
	if { $s < 1 } { return "[format %.3g [expr {$s * 1000}]] ms" }
	return "[format %.4g $s] s"
}

proc ::NsTrace::Report {t} {
	set s [Summary $t]
	set out ""
	append out "[file tail [dict get $s file]]: [dict get $s format] trace, [dict get $s lines] lines\n"
	append out [format "time %.3f s to %.3f s (%.3f s)\n" [dict get $s start] [dict get $s end] [dict get $s duration]]
	append out [format "packets sent %d, received %d, dropped %d, lost %.2f %%\n" [dict get $s sent] \
		[dict get $s received] [dict get $s dropped] [dict get $s loss]]
	append out "throughput [Rate [dict get $s throughput]], delay [Seconds [dict get $s delay]]\n\n"
	append out [format "%-28s %8s %8s %8s %7s %12s %10s %10s\n" flow sent recv drop loss% throughput delay jitter]
	foreach flow [Flows $t] {
		set f [Flow $t $flow]
		append out [format "%-28s %8d %8d %8d %7.2f %12s %10s %10s\n" $flow [dict get $f sent] \
			[dict get $f received] [dict get $f dropped] [dict get $f loss] [Rate [dict get $f throughput]] \
			[Seconds [dict get $f delay]] [Seconds [dict get $f jitter]]]
	}
	return $out
}
