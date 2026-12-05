# namrecord.tcl - the animation of a NAM viewer (namviewer.tcl) as a moving picture: an animated GIF, written
# here in Tcl (the colors brought down to 256 and Tk's GIF writer for each frame), or an MP4 video made by
# ffmpeg from PNG frames when ffmpeg is on the PATH.
#
#   package require namrecord
#   namrecord::possible .v                  1 if the viewer can make pictures (rtk::canvas2d, or Img)
#   namrecord::ffmpeg                       the ffmpeg program, or ""
#   namrecord::record .v out.gif|out.mp4 ?-from s? ?-to s? ?-rate s/s? ?-fps n? ?-scale f? ?-progress cmd?
#                                           -progress is called with the part done (0..1); a break or an
#                                           error from it stops the recording
#   namrecord::dialog .v                    asks for the file and the options, and shows the progress

package require Tk 8.6-
package require namviewer

namespace eval ::namrecord {
	variable gifs 0
}

proc ::namrecord::possible {w} {
	upvar #0 [::namviewer::V $w] S
	if { ![info exists S(trace)] || $S(trace) eq "" } { return 0 }
	return [expr {$S(fancy) || ![catch { package require img::window }]}]
}

proc ::namrecord::ffmpeg {} {
	set exe [auto_execok ffmpeg]
	return [lindex $exe 0]
}

proc ::namrecord::TempDir {} {
	foreach v {TEMP TMP TMPDIR} {
		if { [info exists ::env($v)] && [file isdirectory $::env($v)] } { set base $::env($v); break }
	}
	if { ![info exists base] } { set base /tmp }
	set dir [file join $base namviewer-[pid]-[clock clicks]]
	file mkdir $dir
	return $dir
}

# A PNG file of the network as it is drawn now
proc ::namrecord::Png {w path scale} {
	upvar #0 [::namviewer::V $w] S
	if { $S(fancy) } {
		$w.c export $path -scale $scale
		return $path
	}
	update idletasks
	package require img::window
	set img [image create photo -format window -data $w.c]
	try {
		if { $scale < 0.75 } {
			set half [image create photo]
			$half copy $img -subsample 2 2
			image delete $img
			set img $half
		}
		$img write $path -format png
	} finally {
		image delete $img
	}
	return $path
}

# The time of the frame in a corner of the network
proc ::namrecord::Stamp {w on} {
	upvar #0 [::namviewer::V $w] S
	set c $w.c
	$c delete recstamp
	if { !$on } return
	set W [winfo width $c]
	set H [winfo height $c]
	$c create text [expr {$W - 12}] [expr {$H - 10}] -anchor se -tags recstamp -fill [::namviewer::C $w dim] \
		-font TkFixedFont -text [format "%.3f s" $S(time)]
}

proc ::namrecord::record {w path args} {
	upvar #0 [::namviewer::V $w] S
	if { $S(trace) eq "" } { error "no animation" }
	lassign [::NamTrace::Range $S(trace)] t0 t1
	array set o [list -from $t0 -to $t1 -rate $S(rate) -fps 10 -scale 1.0 -progress "" -stamp 1]
	array set o $args
	set from [expr {max($t0, double($o(-from)))}]
	set to [expr {min($t1, double($o(-to)))}]
	if { $to <= $from } { error "the end is not after the start" }
	if { $o(-rate) <= 0 } { error "the speed is not above zero" }
	if { $o(-fps) <= 0 } { error "the frames per second are not above zero" }
	set n [expr {max(1, int(ceil(($to - $from) / $o(-rate) * $o(-fps))))}]
	set ext [string tolower [file extension $path]]
	if { $ext ni {.gif .mp4} } { error "a recording is a .gif or an .mp4 file" }
	if { $ext eq ".mp4" && [ffmpeg] eq "" } { error "an MP4 video needs ffmpeg (https://ffmpeg.org) on the PATH" }
	::namviewer::pause $w
	set keep $S(time)
	set dir [TempDir]
	try {
		set step [expr {$o(-rate) / double($o(-fps))}]
		# the frames as PNG files; for a GIF also some first, for its colors
		if { $ext eq ".gif" } {
			set gif [GifOpen $path [Seeds $w]]
			foreach k {0 1 2 3 4 5} {
				::namviewer::seek $w [expr {$from + ($to - $from) * $k / 5.0}]
				Stamp $w $o(-stamp)
				GifSample $gif [Png $w [file join $dir sample.png] $o(-scale)]
			}
		}
		set delay 0.0
		for { set i 0 } { $i <= $n } { incr i } {
			::namviewer::seek $w [expr {min($to, $from + $i * $step)}]
			Stamp $w $o(-stamp)
			set png [file join $dir [format f%05d.png $i]]
			Png $w $png $o(-scale)
			if { $ext eq ".gif" } {
				# a GIF counts in hundredths of a second
				set delay [expr {$delay + 100.0 / $o(-fps)}]
				set cs [expr {int(round($delay))}]
				set delay [expr {$delay - $cs}]
				GifFrame $gif $png [expr {$i == $n ? max($cs, 150) : $cs}]
				file delete $png
			}
			if { $o(-progress) ne "" } {
				set r [catch { uplevel #0 [list {*}$o(-progress) [expr {($i + 1.0) / ($n + 1)}]] } msg]
				if { $r == 1 || $r == 3 } { error "stopped" }
			}
		}
		if { $ext eq ".gif" } {
			GifClose $gif
			unset gif
		} else {
			set r [catch { exec [ffmpeg] -y -loglevel error -framerate $o(-fps) -i [file join $dir f%05d.png] \
				-vf "pad=ceil(iw/2)*2:ceil(ih/2)*2,format=yuv420p" -c:v libx264 -crf 20 -movflags +faststart \
				$path 2>@1 } msg]
			if { $r || ![file isfile $path] } { error "ffmpeg: $msg" }
		}
	} on error {msg opts} {
		if { [info exists gif] } { catch { GifClose $gif }; catch { file delete $path } }
		return -options $opts $msg
	} finally {
		file delete -force $dir
		if { [winfo exists $w] } {
			Stamp $w 0
			::namviewer::seek $w $keep
		}
	}
	return $path
}

# ------------------------------------------------------------------ animated GIF

# The colors that should be there exactly: of the theme and of the flows
proc ::namrecord::Seeds {w} {
	upvar #0 [::namviewer::V $w] S
	set seeds [dict values $S(c)]
	if { [info exists S(colors)] } { lappend seeds {*}[dict values $S(colors)] }
	lappend seeds {*}$::namviewer::palette
	return [lmap c $seeds { if { [regexp {^#[0-9a-fA-F]{6}$} $c] } { string tolower $c } else continue }]
}

proc ::namrecord::GifOpen {path seeds} {
	variable gifs
	set g ::namrecord::gif[incr gifs]
	namespace eval $g {
		variable counts {}
		variable palette {}
		variable rgb {}
		variable cache {}
		variable f ""
		variable started 0
	}
	set ${g}::seeds $seeds
	set f [open $path wb]
	set ${g}::f $f
	return $g
}

# Counts the colors of a picture, for the palette
proc ::namrecord::GifSample {g png} {
	upvar #0 ${g}::counts counts
	set img [image create photo -file $png]
	set data [$img data]
	image delete $img
	set k 0
	foreach row $data {
		# every other row is enough
		if { [incr k] % 2 } continue
		foreach c $row { dict incr counts [string range $c 0 6] }
	}
}

# The 256 colors: the seeds that are there, then the most frequent
proc ::namrecord::Palette {g} {
	upvar #0 ${g}::counts counts ${g}::seeds seeds ${g}::palette palette ${g}::rgb rgb
	set palette [list]
	foreach c $seeds {
		if { $c ni $palette && [llength $palette] < 64 } { lappend palette $c }
	}
	foreach {c n} [lsort -stride 2 -index 1 -integer -decreasing $counts] {
		if { [llength $palette] >= 256 } break
		if { $c ni $palette } { lappend palette $c }
	}
	set rgb [lmap c $palette { scan $c #%2x%2x%2x }]
}

# The color of the palette nearest to r g b
proc ::namrecord::Nearest {g r gg b} {
	upvar #0 ${g}::rgb rgb ${g}::palette palette
	set best 0
	set bestd 1e9
	set i 0
	foreach p $rgb {
		lassign $p pr pg pb
		set d [expr {2 * ($r - $pr) ** 2 + 4 * ($gg - $pg) ** 2 + 3 * ($b - $pb) ** 2}]
		if { $d < $bestd } { set bestd $d; set best $i }
		incr i
	}
	return [lindex $palette $best]
}

# A frame: the picture in the colors of the palette, written by Tk, its image taken into the file
proc ::namrecord::GifFrame {g png delay} {
	upvar #0 ${g}::cache cache ${g}::palette palette ${g}::f f ${g}::started started
	if { ![llength $palette] } { Palette $g }
	set img [image create photo -file $png]
	set W [image width $img]
	set H [image height $img]
	set data [$img data]
	foreach c [lsort -unique [concat {*}$data]] {
		if { [dict exists $cache $c] } continue
		scan $c #%2x%2x%2x r gg b
		# near colors share their nearest (eight levels of each part)
		set key [format %d.%d.%d [expr {$r >> 3}] [expr {$gg >> 3}] [expr {$b >> 3}]]
		if { ![dict exists $cache $key] } {
			dict set cache $key [Nearest $g [expr {($r & ~7) + 4}] [expr {($gg & ~7) + 4}] [expr {($b & ~7) + 4}]]
		}
		set exact [string range $c 0 6]
		dict set cache $c [expr {$exact in $palette ? $exact : [dict get $cache $key]}]
	}
	$img blank
	$img put [lmap row $data { lmap c $row { dict get $cache $c } }]
	set tmp [file rootname $png].gif
	$img write $tmp -format gif
	image delete $img
	set fi [open $tmp rb]
	set bytes [read $fi]
	close $fi
	file delete $tmp
	if { !$started } {
		# the header, the size, no global colors; and to play again and again
		puts -nonewline $f [binary format a6ssccc GIF89a $W $H 0 0 0]
		puts -nonewline $f [binary format ccca11ccccc 0x21 0xff 11 NETSCAPE2.0 3 1 0 0 0]
		set started 1
	}
	# the delay, the frame stays under the next
	puts -nonewline $f [binary format ccccscc 0x21 0xf9 4 0x04 $delay 0 0]
	puts -nonewline $f [GifImage $bytes]
}

# The image of a GIF of one frame, with its global colors as its own
proc ::namrecord::GifImage {bytes} {
	binary scan $bytes @10cu packed
	set p 13
	set table ""
	set bits 0
	if { $packed & 0x80 } {
		set bits [expr {$packed & 7}]
		set len [expr {3 * (2 << $bits)}]
		set table [string range $bytes $p [expr {$p + $len - 1}]]
		incr p $len
	}
	# extensions before the image are left out
	while { $p < [string length $bytes] } {
		binary scan $bytes @${p}cu c
		if { $c == 0x2c } break
		if { $c != 0x21 } { error "not a GIF Tk would write" }
		incr p 2
		while { 1 } {
			binary scan $bytes @${p}cu n
			incr p [expr {$n + 1}]
			if { !$n } break
		}
	}
	binary scan $bytes @[expr {$p + 9}]cu ipacked
	set start [expr {$p + 10}]
	if { $ipacked & 0x80 } {
		# it has its colors already
		set q [expr {$start + 3 * (2 << ($ipacked & 7))}]
		set head [string range $bytes $p [expr {$p + 9}]]
		set table [string range $bytes $start [expr {$q - 1}]]
		set bits [expr {$ipacked & 7}]
		set start $q
	} else {
		set head [string range $bytes $p [expr {$p + 8}]][binary format c [expr {0x80 | ($ipacked & 0x40) | $bits}]]
	}
	# the data up to the end of the file (its last byte, ";", is not of the image)
	set end [string last \x3b $bytes]
	return $head$table[string range $bytes $start [expr {$end - 1}]]
}

proc ::namrecord::GifClose {g} {
	upvar #0 ${g}::f f
	if { $f ne "" } {
		puts -nonewline $f \x3b
		close $f
		set f ""
	}
	namespace delete $g
}

# ------------------------------------------------------------------ the dialog

proc ::namrecord::dialog {w {done ""}} {
	upvar #0 [::namviewer::V $w] S
	if { ![possible $w] } {
		tk_messageBox -parent $w -icon error -title "NAM Viewer" \
			-message "Recording needs pictures of the network: rtk::canvas2d or the Img package."
		return
	}
	lassign [::NamTrace::Range $S(trace)] t0 t1
	set d .namrecord
	catch { destroy $d }
	toplevel $d
	wm withdraw $d
	wm title $d "Record the animation"
	wm transient $d [winfo toplevel $w]
	wm resizable $d 0 0
	upvar #0 ::namrecord::form F
	array unset F
	array set F [list from [Num $t0] to [Num $t1] rate [Num $S(rate)] fps 10 size 100% stamp 1 \
		state "" w $w cancel 0 format GIF done $done]
	set mp4 [expr {[ffmpeg] ne ""}]
	set f [ttk::frame $d.f -padding 14]
	pack $f -fill both -expand 1
	set r 0
	foreach {key label hint} [list from "From" "seconds of the simulation" to "To" "of [Num $t0] to [Num $t1] s" \
			rate "Speed" "simulated seconds a second" fps "Frames a second" ""] {
		ttk::label $f.l$key -text $label
		ttk::entry $f.e$key -textvariable ::namrecord::form($key) -width 10
		ttk::label $f.h$key -text $hint -foreground gray50
		grid $f.l$key $f.e$key $f.h$key -row $r -sticky w -padx 4 -pady 3
		incr r
	}
	ttk::label $f.lsize -text "Size"
	ttk::combobox $f.esize -textvariable ::namrecord::form(size) -values {100% 50%} -state readonly -width 8
	ttk::label $f.hsize -text "[winfo width $w.c] x [winfo height $w.c] at 100%" -foreground gray50
	grid $f.lsize $f.esize $f.hsize -row $r -sticky w -padx 4 -pady 3
	incr r
	ttk::label $f.lformat -text "Format"
	ttk::combobox $f.eformat -textvariable ::namrecord::form(format) -state readonly -width 8 \
		-values [expr {$mp4 ? {GIF MP4} : {GIF}}]
	ttk::label $f.hformat -text [expr {$mp4 ? "MP4 by ffmpeg" : "MP4 needs ffmpeg on the PATH"}] -foreground gray50
	grid $f.lformat $f.eformat $f.hformat -row $r -sticky w -padx 4 -pady 3
	incr r
	ttk::checkbutton $f.stamp -text "The time in a corner" -variable ::namrecord::form(stamp)
	grid $f.stamp -row $r -column 1 -columnspan 2 -sticky w -padx 4 -pady 3
	incr r
	ttk::label $f.frames -text "" -foreground gray50
	grid $f.frames -row $r -column 0 -columnspan 3 -sticky w -padx 4 -pady {8 2}
	incr r
	ttk::progressbar $f.pb -mode determinate -maximum 1.0
	grid $f.pb -row $r -column 0 -columnspan 3 -sticky we -padx 4 -pady 4
	incr r
	set b [ttk::frame $f.b]
	ttk::button $b.ok -text "Record..." -default active -command ::namrecord::Go
	ttk::button $b.cancel -text "Cancel" -command ::namrecord::Cancel
	pack $b.cancel $b.ok -side right -padx 3
	grid $b -row $r -column 0 -columnspan 3 -sticky e -pady {8 0}
	foreach v {from to rate fps} { trace add variable ::namrecord::form($v) write ::namrecord::Count }
	Count
	bind $d <Return> ::namrecord::Go
	bind $d <Escape> ::namrecord::Cancel
	wm protocol $d WM_DELETE_WINDOW ::namrecord::Cancel
	# in the middle of the program's window
	update idletasks
	set top [winfo toplevel $w]
	set x [expr {[winfo rootx $top] + ([winfo width $top] - [winfo reqwidth $d]) / 2}]
	set y [expr {[winfo rooty $top] + ([winfo height $top] - [winfo reqheight $d]) / 3}]
	wm geometry $d +[expr {max(0, $x)}]+[expr {max(0, $y)}]
	wm deiconify $d
	focus $f.efrom
	catch { grab $d }
}

proc ::namrecord::Num {v} {
	return [string trimright [string trimright [format %.3f $v] 0] .]
}

# How many frames the options make
proc ::namrecord::Count {args} {
	upvar #0 ::namrecord::form F
	if { ![winfo exists .namrecord] } return
	set text ""
	if { [string is double -strict $F(from)] && [string is double -strict $F(to)] && [string is double -strict $F(rate)]
		&& [string is double -strict $F(fps)] && $F(rate) > 0 && $F(fps) > 0 && $F(to) > $F(from) } {
		set secs [expr {($F(to) - $F(from)) / $F(rate)}]
		set n [expr {int(ceil($secs * $F(fps))) + 1}]
		set text [format "%d frames, %.1f s to watch" $n $secs]
		if { $n > 1500 } { append text " (a lot: a higher speed makes fewer)" }
	}
	.namrecord.f.frames configure -text $text
}

proc ::namrecord::Go {} {
	upvar #0 ::namrecord::form F
	if { $F(state) ne "" } return
	set w $F(w)
	upvar #0 [::namviewer::V $w] S
	foreach v {from to rate fps} {
		if { ![string is double -strict $F($v)] } {
			tk_messageBox -parent .namrecord -icon error -title "NAM Viewer" -message "Not a number: $F($v)"
			return
		}
	}
	set ext [expr {$F(format) eq "MP4" ? ".mp4" : ".gif"}]
	set name [expr {$S(file) ne "" ? [file rootname [file tail $S(file)]] : "animation"}]
	set types [expr {$ext eq ".gif" ? {{"GIF animations" {.gif}}} : {{"MP4 videos" {.mp4}}}}]
	set path [tk_getSaveFile -parent .namrecord -title "Record the animation" -initialfile $name$ext \
		-initialdir [expr {$S(file) ne "" ? [file dirname $S(file)] : [pwd]}] -defaultextension $ext -filetypes $types]
	if { $path eq "" } return
	if { [string tolower [file extension $path]] ne $ext } { append path $ext }
	set F(state) recording
	set F(cancel) 0
	foreach c [winfo children .namrecord.f] {
		if { [winfo class $c] in {TEntry TCombobox TCheckbutton} } { $c state disabled }
	}
	.namrecord.f.b.ok state disabled
	set r [catch { record $w $path -from $F(from) -to $F(to) -rate $F(rate) -fps $F(fps) \
		-scale [expr {$F(size) eq "50%" ? 0.5 : 1.0}] -stamp $F(stamp) -progress ::namrecord::Progress } msg]
	set F(state) ""
	if { ![winfo exists .namrecord] } return
	if { $r } {
		if { $msg ne "stopped" } {
			tk_messageBox -parent .namrecord -icon error -title "NAM Viewer" -message "Not recorded: $msg"
		}
		foreach c [winfo children .namrecord.f] {
			if { [winfo class $c] in {TEntry TCombobox TCheckbutton} } { $c state !disabled }
		}
		.namrecord.f.b.ok state !disabled
		.namrecord.f.pb configure -value 0
		.namrecord.f.frames configure -text [expr {$msg eq "stopped" ? "Stopped" : ""}]
		return
	}
	destroy .namrecord
	if { $F(done) ne "" } { uplevel #0 [list {*}$F(done) $path] }
	set ::namrecord::last $path
}

proc ::namrecord::Progress {part} {
	upvar #0 ::namrecord::form F
	if { ![winfo exists .namrecord] } { return -code break }
	.namrecord.f.pb configure -value $part
	.namrecord.f.frames configure -text [format "Recording... %d%%" [expr {int($part * 100)}]]
	update
	if { $F(cancel) } { return -code break }
}

proc ::namrecord::Cancel {} {
	upvar #0 ::namrecord::form F
	if { $F(state) eq "recording" } {
		set F(cancel) 1
		return
	}
	destroy .namrecord
}

package provide namrecord 1.0
