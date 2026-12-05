# namviewer 1.0: a viewer of ns-2's animation traces (.nam files), and namtrace, the reader of them;
# nstrace, the reader of ns-2's packet traces (.tr files), and nsstats, a view of their statistics;
# xgraph, the reader of the data files of xgraph, and xgview, a graph of them.
# Tcl and Tk 8.6 or 9.0; the viewer draws on tkribbon's rtk::canvas2d where that is.

if { ![package vsatisfies [package provide Tcl] 8.6-] } { return }
package ifneeded namtrace 1.0 "[list source -encoding utf-8 [file join $dir namtrace.tcl]]; package provide namtrace 1.0"
package ifneeded namviewer 1.0 [list source -encoding utf-8 [file join $dir namviewer.tcl]]
package ifneeded nstrace 1.0 "[list source -encoding utf-8 [file join $dir nstrace.tcl]]; package provide nstrace 1.0"
package ifneeded nsstats 1.0 [list source -encoding utf-8 [file join $dir nsstats.tcl]]
package ifneeded xgraph 1.0 "[list source -encoding utf-8 [file join $dir xgraph.tcl]]; package provide xgraph 1.0"
package ifneeded xgview 1.0 "[list source -encoding utf-8 [file join $dir xgview.tcl]]; package provide xgview 1.0"
package ifneeded nscli 1.0 "[list source -encoding utf-8 [file join $dir nscli.tcl]]; package provide nscli 1.0"
package ifneeded namrecord 1.0 [list source -encoding utf-8 [file join $dir namrecord.tcl]]
