# wireless.tcl - an ns-2 (2.35) wireless script: 20 mobile nodes in a 1000 x 700 world moving by random
# waypoints, AODV routing, three flows (CBR 0 -> 7, TCP 3 -> 10, CBR 12 -> 18); nodes 5, 9 and 14 run out of
# energy. Run it with ns (ns wireless.tcl); it writes wireless.nam for the NAM viewer and wireless.tr, the
# packet trace in the old wireless format. The two files beside it are traces of a network like it, so they
# can be tried without ns-2.

set val(chan)    Channel/WirelessChannel
set val(prop)    Propagation/TwoRayGround
set val(netif)   Phy/WirelessPhy
set val(mac)     Mac/802_11
set val(ifq)     Queue/DropTail/PriQueue
set val(ll)      LL
set val(ant)     Antenna/OmniAntenna
set val(ifqlen)  50
set val(rp)      AODV
set val(nn)      20
set val(x)       1000
set val(y)       700
set val(stop)    30.0

set ns [new Simulator]
$ns use-newtrace 0
set tf [open wireless.tr w]
set nf [open wireless.nam w]
$ns trace-all $tf
$ns namtrace-all-wireless $nf $val(x) $val(y)
foreach {fid color} {1 Blue 2 Red 4 Green} { $ns color $fid $color }

set topo [new Topography]
$topo load_flatgrid $val(x) $val(y)
create-god $val(nn)

$ns node-config -adhocRouting $val(rp) -llType $val(ll) -macType $val(mac) -ifqType $val(ifq) \
	-ifqLen $val(ifqlen) -antType $val(ant) -propType $val(prop) -phyType $val(netif) \
	-channel [new $val(chan)] -topoInstance $topo -agentTrace ON -routerTrace ON -macTrace OFF \
	-movementTrace ON -energyModel EnergyModel -initialEnergy 100 -rxPower 0.3 -txPower 0.6 \
	-idlePower 0.01 -sleepPower 0.001

# the nodes that run out of energy start with less of it
for {set i 0} {$i < $val(nn)} {incr i} {
	set n($i) [$ns node]
	$n($i) random-motion 0
	$n($i) set X_ [expr {30 + rand() * ($val(x) - 60)}]
	$n($i) set Y_ [expr {30 + rand() * ($val(y) - 60)}]
	$n($i) set Z_ 0.0
	$ns initial_node_pos $n($i) 20
}
foreach {i energy} {5 12 9 15 14 9} { [$n($i) set netif_(0)] set energy_ $energy }

# random waypoints: a new place now and then, at 8 to 30 m/s
for {set i 0} {$i < $val(nn)} {incr i} {
	for {set t [expr {rand() * 2}]} {$t < $val(stop)} {set t [expr {$t + 5 + rand() * 10}]} {
		$ns at $t "$n($i) setdest [expr {30 + rand() * ($val(x) - 60)}] [expr {30 + rand() * ($val(y) - 60)}] [expr {8 + rand() * 22}]"
	}
}

proc cbr {fid from to start interval} {
	global ns n val
	set udp [new Agent/UDP]
	$udp set fid_ $fid
	$ns attach-agent $n($from) $udp
	set null [new Agent/Null]
	$ns attach-agent $n($to) $null
	$ns connect $udp $null
	set cbr [new Application/Traffic/CBR]
	$cbr attach-agent $udp
	$cbr set packetSize_ 512
	$cbr set interval_ $interval
	$ns at $start "$cbr start"
	$ns at [expr {$val(stop) - 1}] "$cbr stop"
}
cbr 2 0 7 1.0 0.06
cbr 4 12 18 6.0 0.07

set tcp [new Agent/TCP]
$tcp set fid_ 1
$ns attach-agent $n(3) $tcp
set sink [new Agent/TCPSink]
$ns attach-agent $n(10) $sink
$ns connect $tcp $sink
set ftp [new Application/FTP]
$ftp attach-agent $tcp
$ns at 3.0 "$ftp start"
$ns at [expr {$val(stop) - 1}] "$ftp stop"

foreach {t text} {1.0 "CBR 0 to 7 starts" 3.0 "TCP 3 to 10 starts" 6.0 "CBR 12 to 18 starts"} {
	$ns at $t "$ns trace-annotate \"$text\""
}

for {set i 0} {$i < $val(nn)} {incr i} { $ns at $val(stop) "$n($i) reset" }
$ns at $val(stop) "$ns nam-end-wireless $val(stop)"
$ns at [expr {$val(stop) + 0.1}] "finish"
proc finish {} {
	global ns tf nf
	$ns flush-trace
	close $tf
	close $nf
	exit 0
}
$ns run
