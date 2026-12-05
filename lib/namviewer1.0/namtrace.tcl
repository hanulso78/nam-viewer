# namtrace.tcl - reads the animation trace of ns-2 (a .nam file) and answers what is happening at a time:
# the nodes and links, the packets on the links, the queues, the drops, the radio broadcasts and where the
# nodes of a wireless network have moved; and the traffic of each flow over time for graphs. No drawing
# here: the viewer (namviewer.tcl) asks and draws.
#
# The lines of a .nam file, one event each ("-t *" for the setup at the start):
#   V -t * -v 1.0a5 -a 0                      version
#   W -t * -x 670 -y 670                      the size of the world of a wireless network
#   n -t * -s 0 -S UP -v circle -c black      a node (-x -y where it is, -l or -b its label, -z its size)
#   l -t * -s 0 -d 1 -S UP -r 1000000 -D 0.01 -c black -o right    a link: bandwidth, delay, orientation
#   q -t * -s 2 -d 3 -a 0.5                   the queue of a link drawn at an angle
#   c -t * -i 1 -n blue                       a color for the packets of attribute 1
#   + - h r d -t 0.1 -s 0 -d 2 -p tcp -e 1000 -c 0 -a 1 -i 3 -x {0.0 2.0 7 ------- null}
#                                             a packet into a queue, out of it, onto a link, received, dropped:
#                                             -c its conversation, -a its color, -i its id, -x {from to seq ...}
#   h -t 1.0 -s 3 -d -1 ... -R 250 -D 0.001   a radio broadcast: its radius and how long it takes
#   v -t 1.0 -e sim_annotation 1.0 3 text     an annotation
#   n -t 2.0 -s 1 -S DOWN / -S COLOR -c red / -x -y -U -V -T    a node changed or moving
#   l -t 2.0 -s 0 -d 1 -S DOWN                a link down or up
#
# The packets are kept as strings, one each, read with scan when they are needed: a trace of millions of
# packets stays in memory.

namespace eval ::NamTrace {
	variable counter 0
	# the width of the parts of time the flows are counted in
	variable bucket 0.01
}

# Reads a file: a token for the other commands. progress, if given, is called with the part read (0..1);
# an error from it stops the reading
proc ::NamTrace::Load {path {progress ""}} {
	set f [open $path r]
	fconfigure $f -encoding iso8859-1 -translation auto -buffersize 1048576
	set size [file size $path]
	try {
		set t [Parse $f $size $progress]
	} finally {
		close $f
	}
	return $t
}

proc ::NamTrace::LoadText {text} {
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

proc ::NamTrace::Delete {t} {
	catch { namespace delete $t }
}

proc ::NamTrace::Parse {f size progress} {
	variable counter
	variable bucket
	set t ::NamTrace::t[incr counter]
	namespace eval $t {
		variable nodes [dict create]		;# id -> dict: shape color label x y state size wireless
		variable links [dict create]		;# "s d" (s < d) -> dict: s d bw delay color orient state
		variable colors [dict create]		;# packet attribute -> color
		variable queues [dict create]		;# "s d" -> angle of the queue, in turns
		variable flights [list]				;# "start end s d attr size type uid", by start
		variable maxFlight 0.0
		variable drops [list]				;# "time s d attr size type uid", by time
		variable waves [list]				;# "time s radius duration", by time
		variable maxWave 0.0
		variable radius 0.0					;# the radius of the broadcasts, the largest
		variable qtimes						;# array "s d" -> "time length" each time the queue changes
		variable moves						;# array id -> "time x y u v until" each time a node moves
		variable nodeEvents [list]			;# {time id attrs}: color, state, label
		variable linkEvents [list]			;# {time key attrs}
		variable notes [list]				;# {time text}
		variable world ""					;# {width height} of a wireless network
		variable flows [dict create]		;# "type conv" -> dict: attr from to sent recv drops bytes
		variable recv						;# array flow -> dict bucket -> bytes received at the end
		variable delay						;# array flow -> dict bucket -> {sum count} of the delays
		variable lost						;# array flow -> dict bucket -> drops
		variable tmin ""
		variable tmax 0.0
		variable version ""
		variable lines 0
		variable bad 0
		variable sorted 1
		array set qtimes {}
		array set moves {}
		array set recv {}
		array set delay {}
		array set lost {}
	}
	foreach v {nodes links colors queues flights maxFlight drops waves maxWave radius qtimes moves nodeEvents
			linkEvents notes world flows recv delay lost tmin tmax version lines bad sorted} {
		upvar #0 ${t}::$v $v
	}

	array set onLink {}		;# "s,d,uid" -> index in flights, of the packets on a link
	array set qlen {}
	array set inQueue {}	;# "s,d,uid" of the packets in the queues
	array set born {}		;# uid -> the time a packet left the node it was made in
	set last -1e300
	set read 0
	set next 0
	while { [gets $f line] >= 0 } {
		incr lines
		incr read [string length $line]
		if { $progress ne "" && $read >= $next } {
			{*}$progress [expr {$size > 0 ? min(1.0, double($read) / $size) : 0}]
			set next [expr {$read + 1048576}]
		}
		set kind [string index $line 0]
		if { $kind eq "" || $kind eq "#" } continue
		if { $kind eq "v" } {
			# v -t 1.0 -e sim_annotation 1.0 3 text of the note
			if { [regexp {^v\s+-t\s+(\S+)\s+-e\s+sim_annotation\s+\S+\s+\S+\s+(.*)$} $line -> time text] } {
				lappend notes [list $time [string trim $text]]
			}
			continue
		}
		if { [catch { dict create {*}[lrange $line 1 end] } a] && [catch { Flags $line } a] } {
			incr bad
			continue
		}
		set time [expr {[dict exists $a -t] ? [dict get $a -t] : "*"}]
		if { $time ne "*" } {
			if { ![string is double -strict $time] } { incr bad; continue }
			if { $tmin eq "" || $time < $tmin } { set tmin $time }
			if { $time > $tmax } { set tmax $time }
		}
		switch -- $kind {
			h - r - d - + - - {
				if { ![dict exists $a -s] || ![dict exists $a -d] } { incr bad; continue }
				set s [dict get $a -s]
				set d [dict get $a -d]
				set uid [expr {[dict exists $a -i] ? [dict get $a -i] : ""}]
				set attr [expr {[dict exists $a -a] ? [dict get $a -a] : 0}]
				set bytes [expr {[dict exists $a -e] ? [dict get $a -e] : 0}]
				set type [expr {[dict exists $a -p] ? [dict get $a -p] : "-"}]
				if { $type eq "" } { set type - }
				# the flow: the type and conversation; where the packet was made and goes, of -x
				set conv [expr {[dict exists $a -c] ? [dict get $a -c] : $attr}]
				set flow [list $type $conv]
				set from ""; set to ""
				if { [dict exists $a -x] && [llength [set x [dict get $a -x]]] >= 2 } {
					set from [lindex [split [lindex $x 0] .] 0]
					set to [lindex [split [lindex $x 1] .] 0]
				}
				if { ![dict exists $flows $flow] } {
					dict set flows $flow [dict create attr $attr from $from to $to sent 0 recv 0 drops 0 bytes 0]
				}
				switch -- $kind {
					h {
						if { [dict exists $a -R] } {
							set R [dict get $a -R]
							set D [expr {[dict exists $a -D] ? [dict get $a -D] : 0}]
							lappend waves "$time $s $R $D"
							if { $D > $maxWave } { set maxWave $D }
							if { $R > $radius } { set radius $R }
						}
						if { $time < $last } { set sorted 0 }
						set last $time
						if { $d ne "-1" } {
							set onLink($s,$d,$uid) [llength $flights]
							lappend flights "$time -1 $s $d $attr $bytes $type $uid"
						}
						if { $s eq $from && ![info exists born($uid)] } {
							set born($uid) $time
							dict set flows $flow sent [expr {[dict get $flows $flow sent] + 1}]
						}
					}
					r {
						if { [info exists onLink($s,$d,$uid)] } {
							set i $onLink($s,$d,$uid)
							unset onLink($s,$d,$uid)
							scan [lindex $flights $i] %f start
							lset flights $i "$start $time $s $d $attr $bytes $type $uid"
							if { $time - $start > $maxFlight } { set maxFlight [expr {$time - $start}] }
						}
						# at the node it was sent to: received, with its delay
						if { $d eq $to && $to ne "" } {
							set b [expr {int($time / $bucket)}]
							Add recv($flow) $b $bytes
							dict set flows $flow recv [expr {[dict get $flows $flow recv] + 1}]
							dict set flows $flow bytes [expr {[dict get $flows $flow bytes] + $bytes}]
							if { [info exists born($uid)] } {
								set dl [expr {$time - $born($uid)}]
								unset born($uid)
								if { ![info exists delay($flow)] } { set delay($flow) [dict create] }
								if { [dict exists $delay($flow) $b] } {
									lassign [dict get $delay($flow) $b] sum n
									dict set delay($flow) $b [list [expr {$sum + $dl}] [expr {$n + 1}]]
								} else {
									dict set delay($flow) $b [list $dl 1]
								}
							}
						}
					}
				}
				if { $kind in {+ - d} } {
					if { $kind eq "d" } {
						lappend drops "$time $s $d $attr $bytes $type $uid"
						Add lost($flow) [expr {int($time / $bucket)}] 1
						dict set flows $flow drops [expr {[dict get $flows $flow drops] + 1}]
						unset -nocomplain born($uid)
					} elseif { $kind eq "+" && $s eq $from && ![info exists born($uid)] } {
						set born($uid) $time
						dict set flows $flow sent [expr {[dict get $flows $flow sent] + 1}]
					}
					# the queue of the link: a packet in with +, out with - or dropped (a drop follows
					# the + of the packet that does not fit)
					set key [list $s $d]
					if { ![info exists qlen($key)] } { set qlen($key) 0 }
					if { $kind eq "+" } {
						if { [info exists inQueue($s,$d,$uid)] } continue
						set inQueue($s,$d,$uid) 1
						incr qlen($key)
					} elseif { [info exists inQueue($s,$d,$uid)] } {
						unset inQueue($s,$d,$uid)
						incr qlen($key) -1
					} else continue
					lappend qtimes($key) "$time $qlen($key)"
				}
			}
			n {
				if { ![dict exists $a -s] } { incr bad; continue }
				set id [dict get $a -s]
				if { $time eq "*" || ![dict exists $nodes $id] } {
					set node [expr {[dict exists $nodes $id] ? [dict get $nodes $id] : [dict create shape circle \
						color black label "" state UP]}]
					foreach {opt key} {-v shape -c color -l label -b label -x x -y y -S state -z size} {
						if { [dict exists $a $opt] } { dict set node $key [dict get $a $opt] }
					}
					if { [dict exists $a -w] } { dict set node wireless 1 }
					if { $time eq "*" && [dict get $node state] ni {UP DOWN} } { dict set node state UP }
					dict set nodes $id $node
				}
				if { $time ne "*" } {
					# a move: where from, how fast, until when
					if { [dict exists $a -x] && [dict exists $a -y] } {
						set u [expr {[dict exists $a -U] ? [dict get $a -U] : ([dict exists $a -u] ? [dict get $a -u] : 0)}]
						set v [expr {[dict exists $a -V] ? [dict get $a -V] : 0}]
						set until [expr {[dict exists $a -T] ? $time + [dict get $a -T] : $time}]
						lappend moves($id) "$time [dict get $a -x] [dict get $a -y] $u $v $until"
					}
					set change [dict remove $a -t -s -x -y -U -u -V -T -Z -z -w]
					if { [dict size $change] } { lappend nodeEvents [list $time $id $change] }
				}
			}
			l {
				if { ![dict exists $a -s] || ![dict exists $a -d] } { incr bad; continue }
				set s [dict get $a -s]
				set d [dict get $a -d]
				set key [LinkKey $s $d]
				if { $time eq "*" || ![dict exists $links $key] } {
					set link [expr {[dict exists $links $key] ? [dict get $links $key] : [dict create s $s d $d \
						bw 0 delay 0 color black orient "" state UP]}]
					foreach {opt k} {-r bw -D delay -c color -o orient -O orient -S state} {
						if { [dict exists $a $opt] } { dict set link $k [dict get $a $opt] }
					}
					# the orientation as seen from s: a link given from its other end turns around
					foreach o {-o -O} {
						if { [dict exists $a $o] && $s != [dict get $link s] } {
							dict set link orient [Opposite [dict get $a $o]]
						}
					}
					dict set links $key $link
				}
				if { $time ne "*" } { lappend linkEvents [list $time $key $a] }
			}
			q {
				if { [dict exists $a -s] && [dict exists $a -d] } {
					dict set queues [list [dict get $a -s] [dict get $a -d]] [Get $a -a 0.5]
				}
			}
			c {
				if { [dict exists $a -i] && [dict exists $a -n] } {
					dict set colors [dict get $a -i] [dict get $a -n]
				}
			}
			W {
				if { [dict exists $a -x] && [dict exists $a -y] } {
					set world [list [dict get $a -x] [dict get $a -y]]
				}
			}
			V {
				set version [Get $a -v ""]
			}
		}
	}
	if { $tmin eq "" } { set tmin 0.0 }
	# the packets never received: on the link for its delay, or a moment
	set i 0
	foreach fl $flights {
		if { [scan $fl "%f %f %s %s" start end s d] == 4 && $end < 0 } {
			set dl [LinkDelay $t $s $d]
			set end [expr {$start + ($dl > 0 ? $dl : 0.002)}]
			lset flights $i "$start $end [lrange $fl 2 end]"
			if { $end - $start > $maxFlight } { set maxFlight [expr {$end - $start}] }
		}
		incr i
	}
	if { !$sorted } {
		set flights [lmap fl [lsort -real -index 0 $flights] { join $fl " " }]
	}
	# a node that only links name
	dict for {key link} $links {
		foreach id [list [dict get $link s] [dict get $link d]] {
			if { ![dict exists $nodes $id] } {
				dict set nodes $id [dict create shape circle color black label "" state UP]
			}
		}
	}
	if { $progress ne "" } { {*}$progress 1.0 }
	return $t
}

# The options of a line that has flags without a value (-w of a wireless node, -x of an agent removed)
proc ::NamTrace::Flags {line} {
	set words [lrange $line 1 end]
	set a [dict create]
	set n [llength $words]
	for {set i 0} {$i < $n} {incr i} {
		set k [lindex $words $i]
		if { [string index $k 0] ne "-" } { error "not an option: $k" }
		set v [lindex $words $i+1]
		if { $i + 1 >= $n || ([string index $v 0] eq "-" && ![string is double -strict $v]) } {
			dict set a $k 1
		} else {
			dict set a $k $v
			incr i
		}
	}
	return $a
}

proc ::NamTrace::Add {var key n} {
	upvar 1 $var d
	if { ![info exists d] } { set d [dict create] }
	if { [dict exists $d $key] } {
		dict set d $key [expr {[dict get $d $key] + $n}]
	} else {
		dict set d $key $n
	}
}

proc ::NamTrace::Get {d key default} {
	if { [dict exists $d $key] } { return [dict get $d $key] }
	return $default
}

proc ::NamTrace::LinkKey {s d} {
	if { [string is integer -strict $s] && [string is integer -strict $d] } {
		return [expr {$s < $d ? [list $s $d] : [list $d $s]}]
	}
	return [lsort [list $s $d]]
}

proc ::NamTrace::Opposite {orient} {
	set a [Angle $orient]
	if { $a eq "" } { return "" }
	return "[expr {fmod($a + 180.0, 360.0)}]deg"
}

# The angle of an orientation in degrees, counterclockwise from the right: right 0, up 90, left-down 225;
# "60deg", or a number of degrees. "" when there is none
proc ::NamTrace::Angle {orient} {
	set o [string tolower $orient]
	set names {right 0 up 90 left 180 down 270 right-up 45 up-right 45 left-up 135 up-left 135
		left-down 225 down-left 225 right-down 315 down-right 315}
	if { [dict exists $names $o] } { return [dict get $names $o] }
	if { [regexp {^(-?[\d.]+)\s*deg$} $o -> deg] } { return [expr {double($deg)}] }
	if { [string is double -strict $o] } {
		# nam also takes a fraction of a turn
		return [expr {abs($o) <= 2.0 ? $o * 360.0 : double($o)}]
	}
	return ""
}

# The first of a list of strings, sorted by the number they start with, whose number is greater than a
# time: a binary search reading the numbers with scan (the strings stay strings)
proc ::NamTrace::After {list time} {
	set lo 0
	set hi [llength $list]
	while { $lo < $hi } {
		set mid [expr {($lo + $hi) / 2}]
		scan [lindex $list $mid] %f v
		if { $v <= $time } { set lo [expr {$mid + 1}] } else { set hi $mid }
	}
	return $lo
}

# ------------------------------------------------------------------ questions

proc ::NamTrace::Info {t} {
	set n ${t}::
	return [dict create nodes [dict size [set ${n}nodes]] links [dict size [set ${n}links]] \
		packets [llength [set ${n}flights]] drops [llength [set ${n}drops]] start [set ${n}tmin] \
		end [set ${n}tmax] version [set ${n}version] lines [set ${n}lines] bad [set ${n}bad] \
		broadcasts [llength [set ${n}waves]] wireless [Wireless $t]]
}

proc ::NamTrace::Nodes {t} { return [set ${t}::nodes] }
proc ::NamTrace::Links {t} { return [set ${t}::links] }
proc ::NamTrace::Colors {t} { return [set ${t}::colors] }
proc ::NamTrace::Queues {t} { return [set ${t}::queues] }
proc ::NamTrace::Notes {t} { return [set ${t}::notes] }
proc ::NamTrace::Range {t} { return [list [set ${t}::tmin] [set ${t}::tmax]] }
proc ::NamTrace::World {t} { return [set ${t}::world] }
proc ::NamTrace::Radius {t} { return [set ${t}::radius] }

# A network whose nodes have places of their own (a wireless one): the places are drawn, not a layout
proc ::NamTrace::Wireless {t} {
	upvar #0 ${t}::nodes nodes ${t}::world world
	if { [dict size $nodes] == 0 } { return 0 }
	if { $world ne "" } { return 1 }
	dict for {id n} $nodes {
		if { ![dict exists $n x] || ![dict exists $n y] } { return 0 }
	}
	return 1
}

# Nodes that move
proc ::NamTrace::Mobile {t} {
	return [expr {[array size ${t}::moves] > 0}]
}

# The packets on the links at a time: {s d head tail attr size type uid}, head and tail the parts of the
# link (0 at s, 1 at d) the front and the back of the packet have come to. The front reaches d after the
# delay of the link, the back when the packet is received.
# A packet shorter on its link than least (a radio hop of a millisecond) is shown for that long, as a dot
# going across.
proc ::NamTrace::Flights {t time {least 0.0}} {
	upvar #0 ${t}::flights flights ${t}::maxFlight max
	set last [expr {[After $flights $time] - 1}]
	if { $last < 0 } { return {} }
	set first [After $flights [expr {$time - max($max, $least) - 1e-9}]]
	set res [list]
	foreach fl [lrange $flights $first $last] {
		scan $fl "%f %f %s %s %s %d %s %s" start end s d attr size type uid
		if { $end - $start < $least } {
			if { $start + $least <= $time || $start > $time } continue
			set head [expr {($time - $start) / $least}]
			lappend res [list $s $d $head $head $attr $size $type $uid]
			continue
		}
		if { $end <= $time || $start > $time } continue
		set delay [LinkDelay $t $s $d]
		set span [expr {$end - $start}]
		if { $delay <= 0 || $delay > $span } { set delay $span }
		set tx [expr {$span - $delay}]
		set head [expr {min(1.0, ($time - $start) / $delay)}]
		set tail [expr {max(0.0, ($time - $start - $tx) / $delay)}]
		lappend res [list $s $d $head $tail $attr $size $type $uid]
	}
	return $res
}

proc ::NamTrace::LinkDelay {t s d} {
	upvar #0 ${t}::links links
	set key [LinkKey $s $d]
	if { [dict exists $links $key] } {
		return [Seconds [dict get $links $key delay]]
	}
	return 0
}

# "10ms", "0.01" -> seconds
proc ::NamTrace::Seconds {v} {
	if { [string is double -strict $v] } { return $v }
	if { [regexp {^([\d.eE+-]+)\s*(s|ms|us|ns)?$} $v -> n unit] } {
		switch -- $unit {
			ms { return [expr {$n / 1e3}] }
			us { return [expr {$n / 1e6}] }
			ns { return [expr {$n / 1e9}] }
			default { return [expr {double($n)}] }
		}
	}
	return 0
}

# "1Mb", "1000000" -> bits per second
proc ::NamTrace::Bits {v} {
	if { [string is double -strict $v] } { return $v }
	if { [regexp -nocase {^([\d.eE+-]+)\s*([kmg]?)b?$} $v -> n unit] } {
		switch -- [string tolower $unit] {
			k { return [expr {$n * 1e3}] }
			m { return [expr {$n * 1e6}] }
			g { return [expr {$n * 1e9}] }
			default { return [expr {double($n)}] }
		}
	}
	return 0
}

# The number of packets in the queue of the link from s to d at a time
proc ::NamTrace::QueueLength {t s d time} {
	upvar #0 ${t}::qtimes qtimes
	set key [list $s $d]
	if { ![info exists qtimes($key)] } { return 0 }
	set i [expr {[After $qtimes($key) $time] - 1}]
	if { $i < 0 } { return 0 }
	scan [lindex $qtimes($key) $i] "%f %d" tm n
	return $n
}

# The links that have a queue: {s d} each (not the queues of a node's own layers, or of broadcasts)
proc ::NamTrace::QueueLinks {t} {
	upvar #0 ${t}::links links
	set res [list]
	foreach key [array names ${t}::qtimes] {
		lassign $key s d
		if { [dict exists $links [LinkKey $s $d]] } { lappend res $key }
	}
	return [lsort -dictionary $res]
}

# The largest queue of a link over the whole trace
proc ::NamTrace::QueueMax {t s d} {
	upvar #0 ${t}::qtimes qtimes
	set key [list $s $d]
	if { ![info exists qtimes($key)] } { return 0 }
	set max 0
	foreach e $qtimes($key) {
		scan $e "%f %d" tm n
		if { $n > $max } { set max $n }
	}
	return $max
}

# The drops between two times (from excluded): {time s d attr size type uid}
proc ::NamTrace::Drops {t from to} {
	upvar #0 ${t}::drops drops
	set first [After $drops $from]
	set last [expr {[After $drops $to] - 1}]
	set res [list]
	foreach dr [lrange $drops $first $last] {
		lappend res [split $dr " "]
	}
	return $res
}

# The radio broadcasts going on at a time, each shown for at least a part of a second: {start s radius
# duration}
proc ::NamTrace::Waves {t time {least 0.0}} {
	upvar #0 ${t}::waves waves ${t}::maxWave max
	set life [expr {max($max, $least)}]
	set first [After $waves [expr {$time - $life - 1e-9}]]
	set last [expr {[After $waves $time] - 1}]
	set res [list]
	foreach wv [lrange $waves $first $last] {
		scan $wv "%f %s %f %f" start s r d
		if { $start + max($d, $least) < $time } continue
		lappend res [list $start $s $r $d]
	}
	return $res
}

# Where a node is at a time, in the units of the trace: {x y}, "" if it has no place
proc ::NamTrace::Position {t id time} {
	upvar #0 ${t}::nodes nodes ${t}::moves moves
	if { [info exists moves($id)] } {
		set i [expr {[After $moves($id) $time] - 1}]
		if { $i >= 0 } {
			scan [lindex $moves($id) $i] "%f %f %f %f %f %f" mt x y u v until
			set dt [expr {min($time, $until) - $mt}]
			if { $dt > 0 } {
				set x [expr {$x + $u * $dt}]
				set y [expr {$y + $v * $dt}]
			}
			return [list $x $y]
		}
	}
	if { [dict exists $nodes $id x] && [dict exists $nodes $id y] } {
		return [list [dict get $nodes $id x] [dict get $nodes $id y]]
	}
	return ""
}

# The state of the nodes and links at a time: the setup with the changes until then.
# {nodes links}, the same dicts as Nodes and Links
proc ::NamTrace::StateAt {t time} {
	upvar #0 ${t}::nodes nodes ${t}::links links ${t}::nodeEvents nodeEvents ${t}::linkEvents linkEvents
	set ns $nodes
	foreach ev $nodeEvents {
		lassign $ev et id a
		if { $et > $time } break
		if { ![dict exists $ns $id] } continue
		foreach {opt key} {-c color -S state -l label -b label -v shape} {
			if { [dict exists $a $opt] } {
				set v [dict get $a $opt]
				# -S COLOR -c red, -S DLABEL -l text: the change is in the other option
				if { $opt eq "-S" && $v ni {UP DOWN} } continue
				dict set ns $id $key $v
			}
		}
	}
	set ls $links
	foreach ev $linkEvents {
		lassign $ev et key a
		if { $et > $time } break
		if { ![dict exists $ls $key] } continue
		foreach {opt k} {-S state -c color} {
			if { [dict exists $a $opt] } {
				set v [dict get $a $opt]
				if { $opt eq "-S" && $v ni {UP DOWN} } continue
				dict set ls $key $k $v
			}
		}
	}
	return [list $ns $ls]
}

# The notes until a time, the last first
proc ::NamTrace::NotesUntil {t time {n 5}} {
	set res [list]
	foreach note [set ${t}::notes] {
		if { [lindex $note 0] > $time } break
		set res [linsert $res 0 $note]
	}
	return [lrange $res 0 $n-1]
}

# How busy the trace is: {sends drops} for each of n parts of its time, for the time line
proc ::NamTrace::Density {t n} {
	upvar #0 ${t}::flights flights ${t}::drops drops ${t}::waves waves
	lassign [Range $t] t0 t1
	set span [expr {$t1 > $t0 ? $t1 - $t0 : 1.0}]
	set sends [lrepeat $n 0]
	set dropped [lrepeat $n 0]
	foreach list [list $flights $waves] {
		foreach e $list {
			scan $e %f s
			set i [expr {max(0, min($n - 1, int(($s - $t0) / $span * $n)))}]
			lset sends $i [expr {[lindex $sends $i] + 1}]
		}
	}
	foreach e $drops {
		scan $e %f s
		set i [expr {max(0, min($n - 1, int(($s - $t0) / $span * $n)))}]
		lset dropped $i [expr {[lindex $dropped $i] + 1}]
	}
	return [list $sends $dropped]
}

# ------------------------------------------------------------------ the flows, for graphs

# The flows of packets: "type conversation" -> dict: attr (its color), from, to (nodes), sent, recv,
# drops, bytes. The flows with packets received or dropped, the busiest first
proc ::NamTrace::Flows {t} {
	set res [dict create]
	set order [list]
	dict for {flow f} [set ${t}::flows] {
		if { [dict get $f recv] + [dict get $f drops] == 0 } continue
		lappend order [list $flow [expr {[dict get $f recv] + [dict get $f drops]}]]
	}
	foreach e [lsort -integer -decreasing -index 1 $order] {
		dict set res [lindex $e 0] [dict get [set ${t}::flows] [lindex $e 0]]
	}
	return $res
}

# A series over n parts of the trace's time for a flow:
#   throughput  bits per second received at the node it is for
#   delay       the mean time from the node it was made in to that node, in seconds ("" where none)
#   drops       packets dropped
proc ::NamTrace::Series {t what flow n} {
	variable bucket
	upvar #0 ${t}::recv recv ${t}::delay delay ${t}::lost lost
	lassign [Range $t] t0 t1
	set span [expr {$t1 > $t0 ? $t1 - $t0 : 1.0}]
	set part [expr {$span / $n}]
	switch -- $what {
		throughput { set src recv }
		delay { set src delay }
		drops { set src lost }
	}
	set sums [lrepeat $n 0.0]
	set counts [lrepeat $n 0]
	if { [info exists ${src}($flow)] } {
		dict for {b v} [set ${src}($flow)] {
			set i [expr {int((($b + 0.5) * $bucket - $t0) / $span * $n)}]
			if { $i < 0 || $i >= $n } { set i [expr {max(0, min($n - 1, $i))}] }
			if { $what eq "delay" } {
				lassign $v sum c
				lset sums $i [expr {[lindex $sums $i] + $sum}]
				lset counts $i [expr {[lindex $counts $i] + $c}]
			} else {
				lset sums $i [expr {[lindex $sums $i] + $v}]
			}
		}
	}
	set res [list]
	for {set i 0} {$i < $n} {incr i} {
		switch -- $what {
			throughput { lappend res [expr {[lindex $sums $i] * 8.0 / $part}] }
			delay { lappend res [expr {[lindex $counts $i] ? [lindex $sums $i] / [lindex $counts $i] : ""}] }
			drops { lappend res [lindex $sums $i] }
		}
	}
	return $res
}

# The length of a link's queue over n parts of the trace's time: the largest in each
proc ::NamTrace::QueueSeries {t s d n} {
	upvar #0 ${t}::qtimes qtimes
	lassign [Range $t] t0 t1
	set span [expr {$t1 > $t0 ? $t1 - $t0 : 1.0}]
	set res [lrepeat $n 0]
	set key [list $s $d]
	if { ![info exists qtimes($key)] } { return $res }
	set prev 0
	set j 0
	foreach e $qtimes($key) {
		scan $e "%f %d" tm len
		set i [expr {max(0, min($n - 1, int(($tm - $t0) / $span * $n)))}]
		# the parts between keep the length it had
		while { $j < $i } { if { [lindex $res $j] < $prev } { lset res $j $prev }; incr j }
		if { [lindex $res $i] < $len } { lset res $i $len }
		if { [lindex $res $i] < $prev } { lset res $i $prev }
		set prev $len
	}
	while { $j < $n } { if { [lindex $res $j] < $prev } { lset res $j $prev }; incr j }
	return $res
}

# ------------------------------------------------------------------ layout

# Where the nodes are, in units of about one link: id -> {x y}, y down. The places of the file if every
# node has one (a wireless network: then Place turns a place of the trace into those units too); else the
# orientations of the links, followed from node to node; else a spring layout.
proc ::NamTrace::Layout {t} {
	upvar #0 ${t}::nodes nodes ${t}::links links ${t}::world world
	if { [Wireless $t] } {
		set xs [list]; set ys [list]
		if { $world ne "" } {
			lappend xs 0 [lindex $world 0]
			lappend ys 0 [lindex $world 1]
		}
		dict for {id n} $nodes {
			if { [dict exists $n x] } { lappend xs [dict get $n x]; lappend ys [dict get $n y] }
		}
		set x0 [tcl::mathfunc::min {*}$xs]; set x1 [tcl::mathfunc::max {*}$xs]
		set y0 [tcl::mathfunc::min {*}$ys]; set y1 [tcl::mathfunc::max {*}$ys]
		set big [expr {max($x1 - $x0, $y1 - $y0)}]
		set f [expr {$big > 0 ? max(1.0, sqrt([dict size $nodes])) * 1.5 / $big : 1.0}]
		# y goes up in the trace, down here
		set ${t}::xform [list $x0 $y1 $f]
		set pos [dict create]
		dict for {id n} $nodes {
			set p [Position $t $id -1e300]
			if { $p eq "" } { set p [list $x0 $y1] }
			dict set pos $id [Place $t {*}$p]
		}
		return $pos
	}
	set pos [dict create]
	# neighbours with the angle toward them
	set adj [dict create]
	dict for {key l} $links {
		set a [Angle [dict get $l orient]]
		dict lappend adj [dict get $l s] [list [dict get $l d] $a]
		dict lappend adj [dict get $l d] [list [dict get $l s] [expr {$a eq "" ? "" : fmod($a + 180.0, 360.0)}]]
	}
	set ids [lsort -dictionary [dict keys $nodes]]
	set offset 0.0
	foreach root $ids {
		if { [dict exists $pos $root] } continue
		# a part of the network not joined to the others goes to the right of them
		dict set pos $root [list $offset 0.0]
		set queue [list $root]
		while { [llength $queue] } {
			set id [lindex $queue 0]
			set queue [lrange $queue 1 end]
			lassign [dict get $pos $id] x y
			if { ![dict exists $adj $id] } continue
			foreach nb [dict get $adj $id] {
				lassign $nb other a
				if { [dict exists $pos $other] || $a eq "" } continue
				set r [expr {$a * acos(-1) / 180.0}]
				dict set pos $other [list [expr {$x + cos($r)}] [expr {$y - sin($r)}]]
				lappend queue $other
			}
		}
		set maxx $offset
		dict for {id p} $pos { set maxx [expr {max($maxx, [lindex $p 0])}] }
		set offset [expr {$maxx + 1.5}]
	}
	# without orientations: a circle, then springs
	set oriented 0
	dict for {key l} $links { if { [Angle [dict get $l orient]] ne "" } { set oriented 1; break } }
	if { !$oriented && [dict size $nodes] > 1 } {
		set pos [Springs $ids $links]
	}
	return [Normalize $pos]
}

# A place of a wireless trace in the units of the layout
proc ::NamTrace::Place {t x y} {
	lassign [set ${t}::xform] x0 y1 f
	return [list [expr {($x - $x0) * $f}] [expr {($y1 - $y) * $f}]]
}

# A length of a wireless trace (a radius) in the units of the layout
proc ::NamTrace::Length {t len} {
	if { ![info exists ${t}::xform] } { return 0 }
	return [expr {$len * [lindex [set ${t}::xform] 2]}]
}

# The corners of the world of a wireless trace in the units of the layout, "" if none
proc ::NamTrace::WorldBox {t} {
	upvar #0 ${t}::world world
	if { $world eq "" || ![info exists ${t}::xform] } { return "" }
	return [concat [Place $t 0 [lindex $world 1]] [Place $t [lindex $world 0] 0]]
}

# Places the nodes of a network without orientations: each part of it (nodes joined by links) by stress
# majorization on the hops between its nodes, started from a pivot MDS; the parts side by side, the biggest
# first. The links come out about 1 long.
proc ::NamTrace::Springs {ids links} {
	set adj [dict create]
	foreach id $ids { dict set adj $id {} }
	dict for {key l} $links {
		set s [dict get $l s]; set d [dict get $l d]
		if { $s eq $d || ![dict exists $adj $s] || ![dict exists $adj $d] } continue
		dict lappend adj $s $d
		dict lappend adj $d $s
	}
	# the parts
	set seen [dict create]
	set parts [list]
	foreach id $ids {
		if { [dict exists $seen $id] } continue
		dict set seen $id 1
		set part [list $id]
		for { set k 0 } { $k < [llength $part] } { incr k } {
			foreach nb [dict get $adj [lindex $part $k]] {
				if { ![dict exists $seen $nb] } { dict set seen $nb 1; lappend part $nb }
			}
		}
		lappend parts $part
	}
	set parts [lsort -command [list apply {{a b} { expr {[llength $b] - [llength $a]} }}] $parts]
	set pos [dict create]
	set offset 0.0
	foreach part $parts {
		set p [Stress $part $adj]
		set xs [list]; set ys [list]
		dict for {id xy} $p { lappend xs [lindex $xy 0]; lappend ys [lindex $xy 1] }
		set x0 [tcl::mathfunc::min {*}$xs]; set x1 [tcl::mathfunc::max {*}$xs]
		set y0 [tcl::mathfunc::min {*}$ys]
		dict for {id xy} $p {
			dict set pos $id [list [expr {[lindex $xy 0] - $x0 + $offset}] [expr {[lindex $xy 1] - $y0}]]
		}
		set offset [expr {$offset + $x1 - $x0 + 1.5}]
	}
	return $pos
}

# The hops from a node to the others of its part: a list in the order of the part (index -> hops)
proc ::NamTrace::Hops {from nbs n {limit 1000000}} {
	set dist [lrepeat $n -1]
	lset dist $from 0
	set queue [list $from]
	set k 0
	while { $k < [llength $queue] } {
		set i [lindex $queue $k]
		incr k
		set d [lindex $dist $i]
		if { $d >= $limit } continue
		incr d
		foreach j [lindex $nbs $i] {
			if { [lindex $dist $j] < 0 } { lset dist $j $d; lappend queue $j }
		}
	}
	return $dist
}

proc ::NamTrace::Stress {part adj} {
	# the same picture each time
	expr {srand(12345)}
	set n [llength $part]
	if { $n == 1 } { return [dict create [lindex $part 0] {0.0 0.0}] }
	# the nodes by their index in the part
	set index [dict create]
	set i 0
	foreach id $part { dict set index $id $i; incr i }
	set nbs [lmap id $part { lmap nb [dict get $adj $id] { dict get $index $nb } }]
	if { $n == 2 } { return [dict create [lindex $part 0] {0.0 0.0} [lindex $part 1] {1.0 0.0}] }

	# pivots far from each other, and the hops from each
	set k [expr {min($n, 30)}]
	set pivots [list 0]
	set rows [list [Hops 0 $nbs $n]]
	set near [lindex $rows 0]
	while { [llength $pivots] < $k } {
		set best -1; set far -1
		for { set j 0 } { $j < $n } { incr j } {
			if { [lindex $near $j] > $far } { set far [lindex $near $j]; set best $j }
		}
		if { $far <= 0 } break
		lappend pivots $best
		set row [Hops $best $nbs $n]
		lappend rows $row
		set near [lmap a $near b $row { expr {min($a, $b)} }]
	}
	set k [llength $pivots]

	# pivot MDS: the squared hops centred twice, the two strongest directions
	set sq [lmap row $rows { lmap d $row { expr {double($d) * $d} } }]
	set rmean [lmap row $sq { expr {[tcl::mathop::+ {*}$row] / $n} }]
	set cmean [list]
	for { set j 0 } { $j < $n } { incr j } {
		set s 0.0
		foreach row $sq { set s [expr {$s + [lindex $row $j]}] }
		lappend cmean [expr {$s / $k}]
	}
	set all [expr {[tcl::mathop::+ {*}$rmean] / $k}]
	# C: k rows of n
	set C [lmap row $sq rm $rmean { lmap v $row cm $cmean { expr {-0.5 * ($v - $rm - $cm + $all)} } }]
	# B = C Ct (k x k)
	set B [list]
	foreach a $C {
		set brow [list]
		foreach b $C {
			set s 0.0
			foreach x $a y $b { set s [expr {$s + $x * $y}] }
			lappend brow $s
		}
		lappend B $brow
	}
	set vecs [list]
	foreach dim {0 1} {
		set v [lmap _ $pivots { expr {rand() - 0.5} }]
		for { set it 0 } { $it < 60 } { incr it } {
			# without the direction found before
			foreach u $vecs {
				set dot 0.0
				foreach x $v y $u { set dot [expr {$dot + $x * $y}] }
				set v [lmap x $v y $u { expr {$x - $dot * $y} }]
			}
			set w [lmap brow $B { set s 0.0; foreach x $brow y $v { set s [expr {$s + $x * $y}] }; set s }]
			set len [expr {sqrt([tcl::mathop::+ {*}[lmap x $w { expr {$x * $x} }]])}]
			if { $len < 1e-12 } break
			set v [lmap x $w { expr {$x / $len} }]
		}
		lappend vecs $v
	}
	# the places: the hops projected on the two directions
	set xs [list]; set ys [list]
	for { set j 0 } { $j < $n } { incr j } {
		set x 0.0; set y 0.0
		foreach row $C a [lindex $vecs 0] b [lindex $vecs 1] {
			set c [lindex $row $j]
			set x [expr {$x + $c * $a}]
			set y [expr {$y + $c * $b}]
		}
		lappend xs $x; lappend ys $y
	}
	# links about 1 long
	set sum 0.0; set cnt 0
	for { set i 0 } { $i < $n } { incr i } {
		foreach j [lindex $nbs $i] {
			set sum [expr {$sum + hypot([lindex $xs $i] - [lindex $xs $j], [lindex $ys $i] - [lindex $ys $j])}]
			incr cnt
		}
	}
	set f [expr {$cnt && $sum > 1e-9 ? $cnt / $sum : 1.0}]
	# a little noise, so that nodes in the same place come apart
	set xs [lmap x $xs { expr {$x * $f + (rand() - 0.5) * 0.05} }]
	set ys [lmap y $ys { expr {$y * $f + (rand() - 0.5) * 0.05} }]

	# the pairs that pull: all of them in a small part; else those up to 3 hops apart and the pivots
	set terms [list]
	if { $n <= 160 } {
		for { set i 0 } { $i < $n } { incr i } {
			set row [Hops $i $nbs $n]
			set t [list]
			for { set j 0 } { $j < $n } { incr j } {
				if { $j != $i } { lappend t $j [lindex $row $j] }
			}
			lappend terms $t
		}
	} else {
		for { set i 0 } { $i < $n } { incr i } {
			set row [Hops $i $nbs $n 3]
			set t [list]
			set mine [dict create]
			for { set j 0 } { $j < $n } { incr j } {
				if { $j != $i && [lindex $row $j] > 0 } { lappend t $j [lindex $row $j]; dict set mine $j 1 }
			}
			foreach p $pivots prow $rows {
				if { $p != $i && ![dict exists $mine $p] } { lappend t $p [lindex $prow $i] }
			}
			lappend terms $t
		}
	}
	# stress majorization, node by node
	set rounds [expr {$n <= 160 ? 80 : 50}]
	for { set it 0 } { $it < $rounds } { incr it } {
		for { set i 0 } { $i < $n } { incr i } {
			set xi [lindex $xs $i]; set yi [lindex $ys $i]
			set sx 0.0; set sy 0.0; set sw 0.0
			foreach {j d} [lindex $terms $i] {
				set dx [expr {$xi - [lindex $xs $j]}]
				set dy [expr {$yi - [lindex $ys $j]}]
				set len [expr {max(1e-6, hypot($dx, $dy))}]
				set w [expr {1.0 / ($d * $d)}]
				set sx [expr {$sx + $w * ([lindex $xs $j] + $d * $dx / $len)}]
				set sy [expr {$sy + $w * ([lindex $ys $j] + $d * $dy / $len)}]
				set sw [expr {$sw + $w}]
			}
			if { $sw > 0 } {
				lset xs $i [expr {$sx / $sw}]
				lset ys $i [expr {$sy / $sw}]
			}
		}
	}
	set pos [dict create]
	foreach id $part x $xs y $ys { dict set pos $id [list $x $y] }
	return $pos
}

# Moves the places to start at 0 0
proc ::NamTrace::Normalize {pos} {
	if { [dict size $pos] == 0 } { return $pos }
	set xs [list]
	set ys [list]
	dict for {id p} $pos { lappend xs [lindex $p 0]; lappend ys [lindex $p 1] }
	set x0 [tcl::mathfunc::min {*}$xs]
	set y0 [tcl::mathfunc::min {*}$ys]
	set res [dict create]
	dict for {id p} $pos {
		dict set res $id [list [expr {[lindex $p 0] - $x0}] [expr {[lindex $p 1] - $y0}]]
	}
	return $res
}
