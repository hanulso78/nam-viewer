# showcase.tcl - an ns-2 (2.35) script: three TCP flows, a CBR stream and on/off bursts through a diamond
# of routers whose upper link fails for two seconds. Run it with ns (ns showcase.tcl); it writes
# showcase.nam for the NAM viewer and showcase.tr, the packet trace. The two files beside it are traces of
# the same network, so they can be tried without ns-2.
#
#                SV
#                |
#   S0 \        R1        / D0
#   S1 -- R0 <      > R2 -- D1          R0-R1, R1-R2 1.2Mb 12ms;  R0-R3, R3-R2 0.8Mb 16ms
#   S2 /        R3        \ D2
#                |
#                CL

set ns [new Simulator]
$ns rtproto DV
foreach {fid color} {1 Blue 2 Green 3 Purple 4 Red 5 Orange} { $ns color $fid $color }

set nf [open showcase.nam w]
set tf [open showcase.tr w]
$ns namtrace-all $nf
$ns trace-all $tf

proc finish {} {
	global ns nf tf
	$ns flush-trace
	close $nf
	close $tf
	exit 0
}

foreach name {S0 S1 S2 R0 R1 R2 R3 D0 D1 D2 SV CL} {
	set node($name) [$ns node]
	$node($name) label $name
}
foreach name {R0 R1 R2 R3} { $node($name) shape box; $node($name) color gray }
foreach name {SV CL} { $node($name) shape hexagon }

proc link {a b bw delay orient limit} {
	global ns node
	$ns duplex-link $node($a) $node($b) $bw $delay DropTail
	$ns duplex-link-op $node($a) $node($b) orient $orient
	$ns queue-limit $node($a) $node($b) $limit
	$ns queue-limit $node($b) $node($a) $limit
}
link S0 R0 5Mb 4ms right-down 40
link S1 R0 5Mb 4ms right 40
link S2 R0 5Mb 4ms right-up 40
link R0 R1 1.2Mb 12ms right-up 18
link R1 R2 1.2Mb 12ms right-down 18
link R0 R3 0.8Mb 16ms right-down 14
link R3 R2 0.8Mb 16ms right-up 14
link R2 D0 5Mb 4ms right-up 40
link R2 D1 5Mb 4ms right 40
link R2 D2 5Mb 4ms right-down 40
link SV R1 2Mb 6ms down 30
link R3 CL 2Mb 6ms down 30
foreach {a b} {R0 R1 R0 R3 R1 R2 R3 R2} { $ns duplex-link-op $node($a) $node($b) queuePos 0.5 }

# FTP over TCP: S0 -> D0, S1 -> D1, S2 -> D2
foreach {fid from to start} {1 S0 D0 0.2 2 S1 D1 0.6 3 S2 D2 1.6} {
	set tcp [new Agent/TCP/Reno]
	$tcp set fid_ $fid
	$tcp set window_ 64
	$ns attach-agent $node($from) $tcp
	set sink [new Agent/TCPSink]
	$ns attach-agent $node($to) $sink
	$ns connect $tcp $sink
	set ftp [new Application/FTP]
	$ftp attach-agent $tcp
	$ns at $start "$ftp start"
	$ns at 8.0 "$ftp stop"
}

# CBR over UDP from the server to the client
set udp [new Agent/UDP]
$udp set fid_ 4
$ns attach-agent $node(SV) $udp
set null [new Agent/Null]
$ns attach-agent $node(CL) $null
$ns connect $udp $null
set cbr [new Application/Traffic/CBR]
$cbr attach-agent $udp
$cbr set packetSize_ 800
$cbr set interval_ 0.011
$ns at 0.1 "$cbr start"
$ns at 8.0 "$cbr stop"

# on/off bursts S1 -> D2
set udp2 [new Agent/UDP]
$udp2 set fid_ 5
$ns attach-agent $node(S1) $udp2
set null2 [new Agent/Null]
$ns attach-agent $node(D2) $null2
$ns connect $udp2 $null2
set exp [new Application/Traffic/Exponential]
$exp attach-agent $udp2
$exp set packetSize_ 600
$exp set burst_time_ 250ms
$exp set idle_time_ 400ms
$exp set rate_ 600k
$ns at 2.2 "$exp start"
$ns at 8.0 "$exp stop"

# the upper link of the core fails for two seconds; the routes go round by R3
$ns rtmodel-at 3.0 down $node(R0) $node(R1)
$ns rtmodel-at 5.0 up $node(R0) $node(R1)
$ns at 3.0 "$node(R3) color orange"
$ns at 5.0 "$node(R3) color gray"
$ns at 6.5 "$node(D2) color red"

foreach {t text} {
	0.1 "server SV starts CBR to client CL" 0.2 "TCP S0 -> D0 starts" 0.6 "TCP S1 -> D1 starts"
	1.6 "TCP S2 -> D2 starts" 2.2 "bursts S1 -> D2" 3.0 "link R0-R1 fails, traffic goes round by R3"
	5.0 "link R0-R1 is back"
} { $ns at $t "$ns trace-annotate \"$text\"" }

$ns at 8.2 "finish"
$ns run
