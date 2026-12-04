# simple.tcl - an ns-2 (2.35) script: two flows through a bottleneck. Run it with ns (ns simple.tcl); it
# writes out.nam, which MyTcl opens in its NAM viewer (File > Open, or packages/namviewer1.0 in a program).
# simple.nam beside it is a trace of the same network, so the viewer can be tried without ns-2.
#
#   n0 --2Mb 10ms--\
#                   n2 --1.7Mb 20ms-- n3     FTP over TCP n0 -> n3 (blue), CBR over UDP n1 -> n3 (red)
#   n1 --2Mb 10ms--/

set ns [new Simulator]
$ns color 1 Blue
$ns color 2 Red

set nf [open out.nam w]
$ns namtrace-all $nf

proc finish {} {
	global ns nf
	$ns flush-trace
	close $nf
	exit 0
}

set n0 [$ns node]
set n1 [$ns node]
set n2 [$ns node]
set n3 [$ns node]

$ns duplex-link $n0 $n2 2Mb 10ms DropTail
$ns duplex-link $n1 $n2 2Mb 10ms DropTail
$ns duplex-link $n2 $n3 1.7Mb 20ms DropTail
$ns queue-limit $n2 $n3 10

$ns duplex-link-op $n0 $n2 orient right-down
$ns duplex-link-op $n1 $n2 orient right-up
$ns duplex-link-op $n2 $n3 orient right
$ns duplex-link-op $n2 $n3 queuePos 0.5

# FTP over TCP from n0 to n3
set tcp [new Agent/TCP]
$tcp set class_ 2
$tcp set fid_ 1
$ns attach-agent $n0 $tcp
set sink [new Agent/TCPSink]
$ns attach-agent $n3 $sink
$ns connect $tcp $sink
set ftp [new Application/FTP]
$ftp attach-agent $tcp

# CBR over UDP from n1 to n3
set udp [new Agent/UDP]
$udp set fid_ 2
$ns attach-agent $n1 $udp
set null [new Agent/Null]
$ns attach-agent $n3 $null
$ns connect $udp $null
set cbr [new Application/Traffic/CBR]
$cbr attach-agent $udp
$cbr set packetSize_ 1000
$cbr set rate_ 1mb

$ns at 0.1 "$cbr start"
$ns at 1.0 "$ftp start"
$ns at 4.0 "$ftp stop"
$ns at 4.0 "$cbr stop"
$ns at 4.5 "finish"
$ns run
