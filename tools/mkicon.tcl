# mkicon.tcl - makes icons/app.png and icons/app.ico from icons/app.svg. Run by a Tk 9 wish or tclkit:
#
#     tclkit-tkribbon.exe tools/mkicon.tcl
#
# The .ico holds PNG images of 16 to 256 pixels (Windows Vista and later read them).

wm withdraw .
set dir [file dirname [file dirname [file normalize [info script]]]]
set svg [file join $dir icons app.svg]
set status 0
if { [catch {
	set f [open $svg rb]
	set data [read $f]
	close $f
	set pngs [list]
	foreach size {16 24 32 48 64 128 256} {
		set img [image create photo -data $data -format [list svg -scaletoheight $size]]
		set png [$img data -format png]
		lappend pngs $size $png
		if { $size == 64 } { $img write [file join $dir icons app.png] -format png }
		image delete $img
	}
	set count [expr {[llength $pngs] / 2}]
	set head [binary format sss 0 1 $count]
	set offset [expr {6 + 16 * $count}]
	set body ""
	foreach {size png} $pngs {
		set s [expr {$size >= 256 ? 0 : $size}]
		append head [binary format ccccssii $s $s 0 0 1 32 [string length $png] $offset]
		append body $png
		incr offset [string length $png]
	}
	set f [open [file join $dir icons app.ico] wb]
	puts -nonewline $f $head$body
	close $f
} msg] } {
	catch {
		set f [open [file join $dir icons mkicon-error.txt] w]
		puts $f $::errorInfo
		close $f
	}
	set status 1
}
exit $status
