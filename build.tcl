# build.tcl - makes the single executable of NAM Viewer: the program (namview.tcl as main.tcl), its packages,
# icons and examples in a zip archive attached to a tclkit of Tcl/Tk 9 with tkribbon.
#
#     tclkit-cli.exe build.tcl ?win|linux|all? ?-kit dir? ?-wrap wrap9.tcl? ?-version x.y?
#
# win    dist/<version>/nam-viewer-<version>-win-amd64.exe, with the icon icons/app.ico, and
#        dist/<version>/nam-viewer-cli-<version>-win-amd64.exe, the command line alone (a console program)
# linux  dist/<version>/nam-viewer-<version>-linux-x86_64.tar.gz, the executables in a folder with the README
#
# The command-line programs (nam-viewer-cli) are the same main.tcl and lib on a console tclkit without Tk
# (tclkit-cli of MyTcl's tools, next to wrap9.tcl: 9.0.4/tclkit-cli.exe and ../linux/tclkit/9.0.4/tclkit-cli).
#
# -kit is the folder of the tkribbon tclkits (tclkit-tkribbon-*-tcl9.0.4-win-amd64.exe and
# tclkit-tkribbon-*-tcl9.0.4-linux-x86_64.tar.gz); -wrap is wrap9.tcl of MyTcl's tools. Both can also be
# given as the environment variables NAMVIEWER_KIT and NAMVIEWER_WRAP.

set root [file dirname [file normalize [info script]]]

namespace eval ::build {
	variable root $::root
	variable kit D:/Works/tkribbon/build/tclkit-dev/0.4.1
	variable wrap D:/Works/mytcl/tools/tclkit/wrap9.tcl
	variable version ""
	variable tcl 9.0.4
}

proc ::build::Say {text} { puts $text; flush stdout }

# The version of the program, from namview.tcl
proc ::build::Version {} {
	variable root
	set f [open [file join $root namview.tcl] r]
	set data [read $f]
	close $f
	if { ![regexp {variable version ([0-9.]+)} $data -> v] } { error "no version in namview.tcl" }
	return $v
}

# build/app.vfs: main.tcl and the files the program reads
proc ::build::Vfs {} {
	variable root
	set vfs [file join $root build app.vfs]
	file delete -force $vfs
	file mkdir $vfs
	file copy [file join $root namview.tcl] [file join $vfs main.tcl]
	foreach d {lib icons examples} {
		file copy [file join $root $d] [file join $vfs $d]
	}
	file delete -force {*}[glob -nocomplain -directory [file join $vfs icons] *.ico mkicon-*]
	return $vfs
}

# build/cli.vfs: main.tcl and the packages, for a console tclkit
proc ::build::CliVfs {} {
	variable root
	set vfs [file join $root build cli.vfs]
	file delete -force $vfs
	file mkdir $vfs
	file copy [file join $root namview.tcl] [file join $vfs main.tcl]
	file copy [file join $root lib] [file join $vfs lib]
	return $vfs
}

# The console tclkit of MyTcl's tools: win or linux
proc ::build::CliRuntime {system} {
	variable wrap
	variable tcl
	set tools [file dirname $wrap]
	set path [expr {$system eq "win" ? [file join $tools $tcl tclkit-cli.exe]
		: [file join [file dirname $tools] linux tclkit $tcl tclkit-cli]}]
	if { ![file isfile $path] } { error "no console tclkit at $path" }
	return $path
}

proc ::build::Runtime {pattern} {
	variable kit
	variable tcl
	set found [lsort -dictionary [glob -nocomplain -directory $kit [string map [list @ $tcl] $pattern]]]
	if { ![llength $found] } { error "no tclkit [string map [list @ $tcl] $pattern] in $kit" }
	return [lindex $found end]
}

proc ::build::Wrap {out vfs runtime args} {
	variable wrap
	file mkdir [file dirname $out]
	file delete -force $out
	set r [catch { exec [info nameofexecutable] $wrap $out $vfs -runtime $runtime {*}$args 2>@1 } msg]
	if { $msg ne "" } { Say $msg }
	if { $r || ![file isfile $out] } { error "wrapping $out failed" }
	Say "[file nativename $out]   [format %.1f [expr {[file size $out] / 1048576.0}]] MB"
}

proc ::build::Win {vfs} {
	variable root
	variable version
	set out [file join $root dist $version nam-viewer-$version-win-amd64.exe]
	Wrap $out $vfs [Runtime tclkit-tkribbon-*-tcl@-win-amd64.exe] -icon [file join $root icons app.ico]
	set out [file join $root dist $version nam-viewer-cli-$version-win-amd64.exe]
	Wrap $out [CliVfs] [CliRuntime win] -icon [file join $root icons app.ico]
}

# ------------------------------------------------------------------ tar files, for Linux

# The files of a .tar.gz: {name data ...}
proc ::build::Untar {path} {
	set f [open $path rb]
	set data [zlib gunzip [read $f]]
	close $f
	set files [list]
	set p 0
	while { $p + 512 <= [string length $data] } {
		set name [string trimright [string range $data $p [expr {$p + 99}]] \0]
		if { $name eq "" } break
		set size [scan [string trim [string range $data [expr {$p + 124}] [expr {$p + 135}]] " \0"] %o]
		set type [string index $data [expr {$p + 156}]]
		incr p 512
		if { $type in {0 "" \0} } { lappend files $name [string range $data $p [expr {$p + $size - 1}]] }
		incr p [expr {($size + 511) / 512 * 512}]
	}
	return $files
}

# A ustar header
proc ::build::TarHeader {name size mode type} {
	set h [binary format a100a8a8a8a12a12a8a1a100a6a2a32a32a8a8a155a12 \
		$name [format %07o $mode] [format %07o 0] [format %07o 0] [format %011o $size] \
		[format %011o [clock seconds]] "        " $type "" "ustar" "00" "" "" "" "" "" ""]
	binary scan $h cu* bytes
	set sum 0
	foreach b $bytes { incr sum $b }
	return [string replace $h 148 155 [binary format a8 [format "%06o\0 " $sum]]]
}

# A .tar.gz of {name mode data ...}; the folders of the names are made too
proc ::build::Tar {path entries} {
	set out ""
	set dirs [dict create]
	foreach {name mode data} $entries {
		set d [file dirname $name]
		if { $d ne "." && ![dict exists $dirs $d] } {
			dict set dirs $d 1
			append out [TarHeader $d/ 0 0o755 5]
		}
		append out [TarHeader $name [string length $data] $mode 0] $data
		append out [string repeat \0 [expr {(512 - [string length $data] % 512) % 512}]]
	}
	append out [string repeat \0 1024]
	set f [open $path wb]
	puts -nonewline $f [zlib gzip $out -level 9]
	close $f
}

proc ::build::Read {path} {
	set f [open $path rb]
	set data [read $f]
	close $f
	return $data
}

proc ::build::Linux {vfs} {
	variable root
	variable version
	set files [Untar [Runtime tclkit-tkribbon-*-tcl@-linux-x86_64.tar.gz]]
	if { [llength $files] != 2 } { error "the Linux tclkit archive holds more than one file" }
	set tmp [file join $root build linux]
	file delete -force $tmp
	file mkdir $tmp
	set runtime [file join $tmp tclkit]
	set f [open $runtime wb]
	puts -nonewline $f [lindex $files 1]
	close $f
	set exe [file join $tmp nam-viewer]
	Wrap $exe $vfs $runtime
	set cli [file join $tmp nam-viewer-cli]
	Wrap $cli [CliVfs] [CliRuntime linux]
	set name nam-viewer-$version-linux-x86_64
	set out [file join $root dist $version $name.tar.gz]
	Tar $out [list $name/nam-viewer 0o755 [Read $exe] $name/nam-viewer-cli 0o755 [Read $cli] \
		$name/README.md 0o644 [Read [file join $root README.md]]]
	Say "[file nativename $out]   [format %.1f [expr {[file size $out] / 1048576.0}]] MB"
}

proc ::build::Main {argv} {
	variable kit
	variable wrap
	variable version
	if { [info exists ::env(NAMVIEWER_KIT)] } { set kit $::env(NAMVIEWER_KIT) }
	if { [info exists ::env(NAMVIEWER_WRAP)] } { set wrap $::env(NAMVIEWER_WRAP) }
	set target win
	for { set i 0 } { $i < [llength $argv] } { incr i } {
		set a [lindex $argv $i]
		switch -- $a {
			-kit { set kit [lindex $argv [incr i]] }
			-wrap { set wrap [lindex $argv [incr i]] }
			-version { set version [lindex $argv [incr i]] }
			win - linux - all { set target $a }
			default { error "usage: tclkit-cli build.tcl ?win|linux|all? ?-kit dir? ?-wrap wrap9.tcl? ?-version x.y?" }
		}
	}
	if { ![package vsatisfies [package provide Tcl] 9-] } { error "build.tcl runs in Tcl 9 (wrap9.tcl does)" }
	if { ![file isfile $wrap] } { error "no wrap9.tcl at $wrap" }
	if { $version eq "" } { set version [Version] }
	set vfs [Vfs]
	if { $target in {win all} } { Win $vfs }
	if { $target in {linux all} } { Linux $vfs }
	Notes
}

# dist/<version>/release-notes.md, from release-notes/<version>.md
proc ::build::Notes {} {
	variable root
	variable version
	set notes [file join $root release-notes $version.md]
	if { ![file isfile $notes] } {
		Say "no release-notes/$version.md"
		return
	}
	file mkdir [file join $root dist $version]
	file copy -force $notes [file join $root dist $version release-notes.md]
	Say [file nativename [file join $root dist $version release-notes.md]]
}

if { [catch { ::build::Main $argv } msg] } {
	puts stderr $msg
	exit 1
}
exit 0
