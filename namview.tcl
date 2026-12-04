# namview.tcl - NAM Viewer: plays the animation traces of ns-2 (.nam) and shows the statistics of its packet
# traces (.tr). A program of tkribbon's widgets: the ribbon, the backstage, the start page, the tabs, the status
# bar, the graphs and tables of the viewers, and rtk::canvas2d for the network where the kit has it.
#
#     namview ?file.nam|file.tr ...?

package require Tk
package require tkribbon
package require tkgraph

namespace eval ::app {
	variable version 1.0
	variable dir [file dirname [file normalize [info script]]]
	variable pages [dict create]
	variable count 0
	variable icons [list]
	variable recent [list]
	variable theme light
	variable geometry 1280x820
	variable playing 0
	variable graphs 0
	variable range 0
	variable speed ""
	variable bin Auto
	variable last ""
	# Img's window format, for pictures of the network on the Tk canvas
	variable img [expr {![catch { package require img::window }]}]
}
lappend auto_path [file join $::app::dir lib]
package require namviewer
package require nsstats

# ------------------------------------------------------------------ settings

proc ::app::SettingsFile {} {
	if { $::tcl_platform(platform) eq "windows" && [info exists ::env(APPDATA)] } {
		set d [file join $::env(APPDATA) "NAM Viewer"]
	} elseif { [info exists ::env(XDG_CONFIG_HOME)] && $::env(XDG_CONFIG_HOME) ne "" } {
		set d [file join $::env(XDG_CONFIG_HOME) nam-viewer]
	} else {
		set d [file join [file home] .config nam-viewer]
	}
	return [file join $d settings.txt]
}

proc ::app::LoadSettings {} {
	variable recent
	variable theme
	variable geometry
	if { [catch {
		set f [open [SettingsFile] r]
		fconfigure $f -encoding utf-8
		set d [read $f]
		close $f
		if { [dict exists $d recent] } { set recent [lrange [dict get $d recent] 0 9] }
		if { [dict exists $d theme] && [dict get $d theme] in {light darkgray} } { set theme [dict get $d theme] }
		if { [dict exists $d geometry] } { set geometry [dict get $d geometry] }
	}] } { return }
}

proc ::app::SaveSettings {} {
	variable recent
	variable theme
	variable geometry
	# the size of the window once it is on the screen, and not maximized
	if { [winfo ismapped .] && [wm state .] eq "normal" } { set geometry [wm geometry .] }
	catch {
		file mkdir [file dirname [SettingsFile]]
		set f [open [SettingsFile] w]
		fconfigure $f -encoding utf-8
		puts $f [list recent $recent theme $theme geometry $geometry]
		close $f
	}
}

proc ::app::AddRecent {path} {
	variable recent
	# not the examples inside the program
	if { [string match //zipfs:* $path] || [string match [file join $::app::dir examples]* $path] } return
	set recent [lrange [linsert [lsearch -all -inline -not -exact $recent $path] 0 $path] 0 9]
	FillRecent
	SaveSettings
}

# ------------------------------------------------------------------ icons

# The icons of the Visual Studio Image Library, in the colors of the theme; made again under the same names when
# the theme changes, and the ribbon follows
proc ::app::Icon {name {size 16}} {
	variable icons
	set img ::app::icon_${name}_$size
	if { $img ni [image names] } {
		lappend icons [list $img $name $size]
		MakeIcon $img $name $size
	}
	return $img
}

proc ::app::MakeIcon {img name size} {
	variable theme
	set mode [expr {$theme eq "light" ? "light" : "dark"}]
	image create photo $img -file [file join $::app::dir icons ${name}_16x.svg] \
		-format [list svg -size $size -theme $mode]
}

proc ::app::RecolorIcons {} {
	variable icons
	foreach i $icons { MakeIcon {*}$i }
}

# ------------------------------------------------------------------ the window

proc ::app::Build {} {
	variable theme
	variable geometry
	::rtk::theme $theme
	. configure -background [::rtk::palette bg]
	wm title . "NAM Viewer"
	wm geometry . $geometry
	wm minsize . 760 520
	wm protocol . WM_DELETE_WINDOW ::app::Quit
	catch { wm iconphoto . -default [image create photo -file [file join $::app::dir icons app.png]] }

	BuildRibbon
	rtk::statusbar .sb
	.sb add msg -text "Ready" -stretch 1
	.sb add time -text "" -width 260
	.sb add theme -text "" -width 90
	pack .sb -side bottom -fill x
	rtk::notebook .nb -tabstyle box
	pack .nb -side top -fill both -expand 1
	bind .nb <<NotebookTabClose>> {::app::Close %d}
	bind .nb <<NotebookTabChanged>> ::app::Sync

	rtk::startpage .nb.start -title "NAM Viewer $::app::version" \
		-subtitle "The animations and the packet traces of ns-2, on Windows and Linux. Made with tkribbon." \
		-starttext "Open" -recenttext "Recent traces"
	.nb.start action add open -text "Open a trace" -detail "An animation (.nam) or a packet trace (.tr)" \
		-image [Icon OpenFolder 32] -command ::app::Choose
	foreach {id text detail} {
		showcase "Example: a wired network" "12 nodes, TCP and CBR flows, a link going down and up"
		wireless "Example: a wireless network" "20 moving nodes with AODV, their range and energy"
		simple "Example: four nodes" "The first script of every ns-2 course"
	} {
		.nb.start action add $id -text $text -detail $detail -image [Icon Document 32] \
			-command [list ::app::OpenExample $id]
	}
	.nb add .nb.start -text "Start" -closable 0 -image [Icon StatusInformation]
	FillRecent

	BuildBackstage
	bind all <Control-o> ::app::Choose
	bind all <Control-O> ::app::Choose
	bind all <Control-w> { ::app::Close [.nb select] }
	bind all <Control-W> { ::app::Close [.nb select] }
	bind all <F5> { ::app::Do toggle }
	# files dropped from Explorer
	if { [llength [info commands ::rtk::dnd]] } {
		catch { rtk::dnd target . -types files -command ::app::Dropped }
	}
	Sync
	Poll
}

proc ::app::BuildRibbon {} {
	variable speed
	rtk::ribbon .r -systemtab "File" -systemcommand { ::app::ShowBackstage "" } -search 0
	pack .r -side top -fill x

	.r tab add home -text "Home"
	.r group add home gfile -text "File"
	.r item add gfile open -text "Open" -image [Icon OpenFolder 32] -command ::app::Choose \
		-tooltip "Open\nAn animation trace (.nam) or a packet trace (.tr). Ctrl+O"
	rtk::ribbonmenu .r.examples
	foreach {id text} {showcase "Wired network (12 nodes)" wireless "Wireless network (20 nodes)" simple "Four nodes"} {
		.r.examples add command -label $text -command [list ::app::OpenExample $id]
	}
	.r item add gfile examples -type menu -text "Examples" -image [Icon Document 32] -menu .r.examples
	.r item add gfile close -text "Close" -image [Icon Close] -size medium -command { ::app::Close [.nb select] } \
		-tooltip "Close\nThe trace of this tab. Ctrl+W"

	.r group add home gplay -text "Playback"
	.r item add gplay play -text "Play" -image [Icon Run 32] -command { ::app::Do toggle } \
		-tooltip "Play or pause\nSpace on the network, or F5"
	.r item add gplay start -text "Start" -image [Icon Restart] -size medium -command { ::app::Do seek start } \
		-tooltip "Back to the start\nHome"
	.r item add gplay back -text "Back" -image [Icon Backwards] -size medium -command { ::app::Do Step -1 } \
		-tooltip "A step back\nLeft arrow"
	.r item add gplay fwd -text "Forward" -image [Icon Forwards] -size medium -command { ::app::Do Step 1 } \
		-tooltip "A step forward\nRight arrow"
	ttk::combobox .r.speed -width 9 -state readonly -textvariable ::app::speed \
		-values {"0.01 s/s" "0.02 s/s" "0.05 s/s" "0.1 s/s" "0.2 s/s" "0.5 s/s" "1 s/s" "2 s/s" "5 s/s" "10 s/s"}
	bind .r.speed <<ComboboxSelected>> ::app::SpeedChosen
	.r item add gplay speed -type widget -window .r.speed -text "Speed" \
		-tooltip "Speed\nSeconds of the simulation in a second"

	.r group add home gview -text "View"
	.r item add gview fit -text "Fit" -image [Icon ZoomToFit 32] -command { ::app::Do fit } \
		-tooltip "Fit\nThe whole network in the window (or a double click on it)"
	.r item add gview graphs -type check -text "Graphs" -image [Icon LineChart] -size medium \
		-variable ::app::graphs -command ::app::GraphsChosen \
		-tooltip "Graphs\nThroughput, delay, queues and drops of the flows under the network"
	.r item add gview range -type check -text "Range" -image [Icon Web] -size medium \
		-variable ::app::range -command ::app::RangeChosen \
		-tooltip "Range\nThe transmission range of the wireless nodes"

	.r group add home ganalyze -text "Analysis"
	.r item add ganalyze stats -text "Statistics" -image [Icon BarChart 32] -command ::app::Companion \
		-tooltip "Statistics\nThe packet trace (.tr) of the same run: flows, links, drops, delay"
	.r item add ganalyze anim -text "Animation" -image [Icon Run] -size medium -command ::app::Companion \
		-tooltip "Animation\nThe animation trace (.nam) of the same run"
	ttk::combobox .r.bin -width 8 -state readonly -textvariable ::app::bin \
		-values {Auto "0.01 s" "0.02 s" "0.05 s" "0.1 s" "0.2 s" "0.5 s" "1 s" "2 s" "5 s" "10 s"}
	bind .r.bin <<ComboboxSelected>> ::app::BinChosen
	.r item add ganalyze bin -type widget -window .r.bin -text "Bin" \
		-tooltip "Bin\nThe time step of the graphs of the statistics"

	.r group add home gexport -text "Export"
	.r item add gexport picture -text "Picture" -image [Icon Image 32] -command ::app::ExportPicture \
		-tooltip "Picture\nA PNG of the network, or of the graph of the statistics"
	rtk::ribbonmenu .r.csv
	foreach {what label} {flows "Flows" links "Links" nodes "Nodes" drops "Drops"
			series "Series over time" delays "Delay of each packet"} {
		.r.csv add command -label "$label (CSV)..." -command [list ::app::Do ExportChoose $what]
	}
	.r.csv add separator
	.r.csv add command -label "Report (text)..." -command { ::app::Do ExportChoose report }
	.r.csv add command -label "Copy the report" -command { ::app::Do CopyReport }
	.r item add gexport csv -type menu -text "Tables" -image [Icon Table 32] -menu .r.csv \
		-tooltip "Tables\nThe numbers of the statistics as CSV files, for a spreadsheet or a plot"

	.r tab add look -text "View"
	.r group add look gtheme -text "Theme"
	foreach {style text} {light Light darkgray Dark} {
		.r item add gtheme t_$style -type radio -text $text -image [Icon ColorPalette] -size medium \
			-variable ::app::theme -value $style -command [list ::app::SetTheme $style]
	}
	.r group add look ghelp -text "Help"
	.r item add ghelp about -text "About" -image [Icon StatusInformation 32] -command { ::app::ShowBackstage about }
	.r qat {open play}
}

proc ::app::BuildBackstage {} {
	::rtk::backstage .bs
	set B [.bs body]
	.bs add open -text "Open..." -image [Icon OpenFolder] -command ::app::Choose
	.bs add start -text "Start page" -image [Icon StatusInformation] -command { .nb select .nb.start }
	ttk::frame $B.about
	ttk::label $B.about.name -text "NAM Viewer $::app::version" -font {TkDefaultFont 16 bold}
	ttk::label $B.about.what -wraplength 620 -justify left -text \
		"Plays the animation traces of the ns-2 network simulator (.nam): the network, the packets in the\
		colors of their flows, the queues, the drops, links going down, wireless nodes moving with their\
		range. Shows the statistics of its packet traces (.tr): throughput, delay, jitter and loss of every\
		flow, the links and nodes, the reasons of the drops, as tables, graphs and CSV files."
	ttk::label $B.about.made -text "Made with tkribbon, the Tcl/Tk widget set of the ribbon, graphs, tables\
		and Direct2D canvas, and built with MyTcl, the Tcl/Tk IDE." -wraplength 620 -justify left
	set r "Tcl/Tk [info patchlevel]"
	ttk::label $B.about.ver -text "$r, tkribbon [package provide tkribbon], tkgraph [package provide tkgraph],\
		[expr {[catch {package require tkcanvas2d} v] ? "Tk canvas" : "canvas2d $v"}]"
	ttk::label $B.about.icons -text "Icons: Visual Studio Image Library (Microsoft)."
	pack $B.about.name -anchor w -pady {0 12}
	pack $B.about.what $B.about.made -anchor w -pady {0 10}
	foreach {id name url} {
		site "NAM Viewer" https://github.com/hanulso78/nam-viewer
		tkribbon tkribbon https://github.com/hanulso78/tkribbon-release
		mytcl MyTcl https://github.com/hanulso78/mytcl-release
	} {
		ttk::label $B.about.$id -text "$name: $url" -foreground [::rtk::palette accent] -cursor hand2
		bind $B.about.$id <Button-1> [list ::app::Browse $url]
	}
	pack $B.about.ver $B.about.icons -anchor w -pady {0 4}
	pack $B.about.site -anchor w -pady {12 4}
	pack $B.about.tkribbon $B.about.mytcl -anchor w -pady {0 4}
	.bs add about -text "About" -image [Icon StatusInformation] -page $B.about
	.bs add exit -text "Exit" -image [Icon Exit] -command ::app::Quit -bottom 1
}

proc ::app::Browse {url} {
	if { $::tcl_platform(platform) eq "windows" } {
		catch { exec {*}[auto_execok start] "" $url & }
	} else {
		catch { exec xdg-open $url & }
	}
}

proc ::app::ShowBackstage {{page ""} args} {
	if { $page ne "" } { .bs show $page } else { .bs show }
}

proc ::app::FillRecent {} {
	variable recent
	if { ![winfo exists .nb.start] } return
	.nb.start recent clear
	set i 0
	foreach path $recent {
		if { ![file exists $path] } continue
		.nb.start recent add r[incr i] -text [file tail $path] -detail [file nativename $path] \
			-note [clock format [file mtime $path] -format "%Y-%m-%d"] -command [list ::app::Open $path]
	}
}

# ------------------------------------------------------------------ opening and closing traces

proc ::app::Choose {} {
	set paths [tk_getOpenFile -parent . -title "Open ns-2 traces" -multiple 1 \
		-filetypes {{"ns-2 traces" {.nam .tr}} {"NAM animation traces" {.nam}} {"Packet traces" {.tr}} {"All files" *}}]
	foreach path $paths { Open $path }
}

proc ::app::OpenExample {name} {
	Open [file join $::app::dir examples $name.nam]
}

proc ::app::Dropped {event info} {
	if { $event ne "drop" } { return copy }
	foreach path [dict get $info files] {
		if { [file isfile $path] } { after idle [list ::app::Open $path] }
	}
	return copy
}

proc ::app::Kind {path} {
	if { [string tolower [file extension $path]] eq ".nam" } { return nam }
	if { ![catch { ::NsTrace::IsTrace $path } is] && $is } { return tr }
	return nam
}

proc ::app::Open {path} {
	variable pages
	variable count
	variable theme
	set path [file normalize $path]
	dict for {page d} $pages {
		if { [dict get $d file] eq $path } {
			.nb select $page
			return [dict get $d view]
		}
	}
	if { ![file isfile $path] } {
		Status "No such file: [file nativename $path]"
		return ""
	}
	set kind [Kind $path]
	set page [frame .nb.p[incr count] -background [::rtk::palette bg]]
	set v $page.v
	if { $kind eq "nam" } {
		::namviewer::viewer $v -theme [expr {$theme eq "light" ? "light" : "dark"}] -openstats ::app::Open
	} else {
		::nsstats::view $v -opennam ::app::Open
	}
	# the ribbon has the commands of the tool bar
	pack forget $v.bar
	pack $v -fill both -expand 1
	dict set pages $page [dict create kind $kind file $path view $v]
	.nb add $page -text [file tail $path] -image [Icon [expr {$kind eq "nam" ? "Run" : "BarChart"}]]
	.nb select $page
	Sync
	Status "Reading [file nativename $path]..."
	update idletasks
	if { $kind eq "nam" } {
		set failed [catch { ::namviewer::load $v $path } msg]
	} else {
		set failed [catch { ::nsstats::load $v $path } msg]
	}
	if { ![winfo exists $v] } { return "" }
	upvar #0 [View $page] S
	if { $failed || $S(trace) eq "" } {
		Close $page
		if { $failed } { Status "Not read: $msg" } else { Status "Not read: [file nativename $path]" }
		return ""
	}
	AddRecent $path
	Status [Summary $page]
	Sync
	return $v
}

proc ::app::Close {page} {
	variable pages
	if { $page eq "" || ![dict exists $pages $page] } return
	dict unset pages $page
	.nb forget $page
	destroy $page
	Sync
}

proc ::app::Quit {} {
	SaveSettings
	exit
}

# ------------------------------------------------------------------ the current page

proc ::app::Current {} {
	variable pages
	set page [.nb select]
	if { $page ne "" && [dict exists $pages $page] } { return $page }
	return ""
}

# The array of the viewer of a page
proc ::app::View {page} {
	variable pages
	set d [dict get $pages $page]
	set v [dict get $d view]
	if { [dict get $d kind] eq "nam" } { return [::namviewer::V $v] }
	return [::nsstats::V $v]
}

# A command of the viewer of the current page: namviewer::$cmd or nsstats::$cmd with the viewer and args
proc ::app::Do {cmd args} {
	variable pages
	set page [Current]
	if { $page eq "" } return
	set d [dict get $pages $page]
	set ns [expr {[dict get $d kind] eq "nam" ? "::namviewer" : "::nsstats"}]
	if { [llength [info commands ${ns}::$cmd]] } {
		${ns}::$cmd [dict get $d view] {*}$args
	}
	Sync
}

proc ::app::Summary {page} {
	variable pages
	set d [dict get $pages $page]
	upvar #0 [View $page] S
	if { [dict get $d kind] eq "nam" } { return $S(summary) }
	set s [::NsTrace::Summary $S(trace)]
	return [format "%s   %d flows, %d packets sent, %d received, %d dropped (%.2f%%)" \
		[file tail [dict get $d file]] [llength [::NsTrace::Flows $S(trace)]] \
		[dict get $s sent] [dict get $s received] [dict get $s dropped] [dict get $s loss]]
}

# The ribbon as the current page wants it
proc ::app::Sync {} {
	variable pages
	variable graphs
	variable range
	variable speed
	variable bin
	set page [Current]
	set kind ""
	set loaded 0
	if { $page ne "" } {
		set d [dict get $pages $page]
		set kind [dict get $d kind]
		upvar #0 [View $page] S
		set loaded [expr {$S(trace) ne "" && !$S(loading)}]
	}
	set nam [expr {$kind eq "nam" && $loaded ? "normal" : "disabled"}]
	set tr [expr {$kind eq "tr" && $loaded ? "normal" : "disabled"}]
	foreach id {play start back fwd fit graphs} { .r item configure $id -state $nam }
	.r.speed state [expr {$nam eq "normal" ? "!disabled" : "disabled"}]
	.r.bin state [expr {$tr eq "normal" ? "!disabled" : "disabled"}]
	.r item configure csv -state $tr
	.r item configure picture -state [expr {$loaded ? "normal" : "disabled"}]
	.r item configure close -state [expr {$page ne "" ? "normal" : "disabled"}]
	set file [expr {$page ne "" ? [dict get $d file] : ""}]
	.r item configure stats -state [expr {$kind eq "nam" && $loaded && [file exists [file rootname $file].tr]
		? "normal" : "disabled"}]
	.r item configure anim -state [expr {$kind eq "tr" && $loaded && [file exists [file rootname $file].nam]
		? "normal" : "disabled"}]
	if { $kind eq "nam" && $loaded } {
		set graphs $S(showGraphs)
		set range $S(showRange)
		set speed [::namviewer::RateText $S(rate)]
		.r item configure range -state [expr {$S(wireless) && [::NamTrace::Radius $S(trace)] > 0
			? "normal" : "disabled"}]
	} else {
		set graphs 0
		set range 0
		.r item configure range -state disabled
	}
	# a picture of the network needs rtk::canvas2d or Img; one of the statistics, the graph
	if { $kind eq "nam" && $loaded && !$S(fancy) && !$::app::img } {
		.r item configure picture -state disabled
	}
	if { $kind eq "tr" } { set bin $S(bin) }
	if { $page ne "" } {
		wm title . "[file tail $file] - NAM Viewer"
		if { $loaded } { Status [Summary $page] }
	} else {
		wm title . "NAM Viewer"
		Status "Open a trace, drop one here, or try an example"
	}
	.sb set theme [expr {$::app::theme eq "light" ? "Light" : "Dark"}]
}

proc ::app::Status {text} {
	.sb set msg $text
}

# The time of the play and the Play button, as the viewer has them
proc ::app::Poll {} {
	variable playing
	variable last
	set text ""
	set play 0
	set page [Current]
	if { $page ne "" && [dict get $::app::pages $page kind] eq "nam" } {
		upvar #0 [View $page] S
		if { $S(trace) ne "" } {
			lassign [::NamTrace::Range $S(trace)] t0 t1
			set text [format "%.3f s of %.3f s   at %s" $S(time) $t1 [::namviewer::RateText $S(rate)]]
			set play $S(playing)
		}
	}
	if { $text ne $last } {
		.sb set time $text
		set last $text
	}
	if { $play != $playing } {
		set playing $play
		.r item configure play -text [expr {$play ? "Pause" : "Play"}] -image [Icon [expr {$play ? "Pause" : "Run"}] 32]
	}
	after 100 ::app::Poll
}

# ------------------------------------------------------------------ commands of the ribbon

proc ::app::SpeedChosen {} {
	Do rate [lindex $::app::speed 0]
}

proc ::app::GraphsChosen {} {
	set page [Current]
	if { $page eq "" } return
	upvar #0 [View $page] S
	set S(showGraphs) $::app::graphs
	Do ShowGraphs
}

proc ::app::RangeChosen {} {
	set page [Current]
	if { $page eq "" } return
	upvar #0 [View $page] S
	set S(showRange) $::app::range
	Do Redraw
}

proc ::app::BinChosen {} {
	set page [Current]
	if { $page eq "" } return
	upvar #0 [View $page] S
	set S(bin) $::app::bin
	Do Refresh
}

proc ::app::Companion {} {
	variable pages
	set page [Current]
	if { $page eq "" } return
	set d [dict get $pages $page]
	set other [file rootname [dict get $d file]].[expr {[dict get $d kind] eq "nam" ? "tr" : "nam"}]
	if { [file exists $other] } { Open $other }
}

proc ::app::ExportPicture {} {
	variable pages
	set page [Current]
	if { $page eq "" } return
	if { [dict get $pages $page kind] eq "nam" } { Do ExportChoose } else { Do ExportChoose png }
}

proc ::app::SetTheme {style} {
	variable theme
	variable pages
	set theme $style
	::rtk::theme $style
	::rtk::themeribbon .r
	RecolorIcons
	. configure -background [::rtk::palette bg]
	foreach id {site tkribbon mytcl} {
		catch { [.bs body].about.$id configure -foreground [::rtk::palette accent] }
	}
	dict for {page d} $pages {
		$page configure -background [::rtk::palette bg]
		if { [dict get $d kind] eq "nam" } {
			upvar #0 [View $page] S
			# the network in the light or dark of its own
			if { ($S(theme) eq "light") != ($style eq "light") } { ::namviewer::ToggleTheme [dict get $d view] }
		} else {
			catch { rtk::themescope [dict get $d view] $style }
		}
	}
	Sync
	SaveSettings
}

# ------------------------------------------------------------------ start

proc ::app::Main {argv} {
	LoadSettings
	Build
	foreach path $argv {
		after idle [list ::app::Open $path]
	}
}

if { ![info exists ::app::started] } {
	set ::app::started 1
	::app::Main $argv
}
