# NAM Viewer

**NAM (Network Animator) for ns-2, on Windows and Linux**, with the statistics of the trace files.

A free viewer for the traces of the **ns-2** network simulator, on Windows and Linux: it plays the animation
traces (`.nam`) and shows the statistics of the packet traces (`.tr`). One executable, nothing to install, no
Tcl/Tk 8.4 or old `nam` build to compile.

**Made with [tkribbon](https://github.com/hanulso78/tkribbon-release)**, a ribbon and widget library for Tcl/Tk, and built with
[MyTcl](https://github.com/hanulso78/mytcl-release), a Tcl/Tk IDE.

![The animation of showcase.nam](docs/animation-light.png)

## Who it is for

Students, teachers and researchers who still run ns-2 (2.35) for courses, papers and theses, and who know the
two chores after every run: getting the original `nam` to build and start, and writing awk scripts to get the
throughput, delay and loss out of the `.tr` file. NAM Viewer does both from the files your scripts already write
with `$ns namtrace-all` and `$ns trace-all`.

It is an alternative to the original Network Animator when that one will not run:

- there is no ready-made `nam` for Windows, and building it needs Tcl/Tk 8.4 and otcl/tclcl of the ns-allinone
  package;
- on recent Ubuntu, Debian or Fedora the old `nam` binary does not start, or crashes when it opens a trace;
- ns-2 runs in WSL or on a server, where `nam` stops with `couldn't connect to display`: open the traces with the
  Windows program instead (WSL files are under `\\wsl$\` in Explorer).

NAM Viewer reads the same `.nam` files and needs nothing else. In the `finish` procedure of your script,
`exec nam out.nam &` can become `exec nam-viewer out.nam out.tr &`, or open the files after the run.

## Animation (.nam)

- The network as the script lays it out (link orientations) or, for wireless networks, as the nodes move in the
  world, with their transmission range.
- Packets on the links in the colors of their flows (`$ns color`), queues building up, drops falling off the
  links, links going down and up, radio broadcasts, annotations (`$ns trace-annotate`).
- Play, pause, step, seek, speed from 0.01 to 10 simulated seconds per second, zoom and pan, fit.
- A timeline of the traffic with the drops marked, and graphs of the throughput, delay, queues and drops of every
  flow under the network; a click on a graph goes to that time.
- Tooltips on packets and links (bandwidth, delay, the packet's flow and sequence number).

## Statistics (.tr)

- Wired traces, and both wireless formats (old, and new with `$ns use-newtrace`), found from the lines
  themselves.
- Key figures: duration, packets sent, received and dropped, throughput, end-to-end delay.
- Every flow: sent, received, dropped, loss, throughput, delay (average, min, max), jitter, bytes, with a trend
  line; the traffic of every link (wired) or node (wireless) and the reasons of the drops.
- Graphs over time of throughput, delay, bytes and drops, and the delay CDF, for the flows you tick.
- CSV files of the flows, links, nodes, drops, series over time and the delay of each packet, for a spreadsheet
  or a plotting tool, and the whole report as text.

![The statistics of showcase.tr](docs/statistics-dark.png)

The **Statistics** button opens the `.tr` file of the same run beside a `.nam`, and **Animation** goes the other
way. Light and dark themes are on the View tab.

| | |
|---|---|
| ![Animation, dark](docs/animation-dark.png) | ![Statistics, light](docs/statistics-light.png) |

On Linux (AlmaLinux 8, the same program from the tar.gz), a wireless network with the range of its nodes:

| | |
|---|---|
| ![Wireless network on Linux](docs/linux-wireless-dark.png) | ![Statistics on Linux](docs/linux-statistics-light.png) |

## Download and run

From the [latest release](https://github.com/hanulso78/nam-viewer/releases/latest):

| System | File |
|---|---|
| Windows 10/11, 64-bit | [nam-viewer-1.0-win-amd64.exe](https://github.com/hanulso78/nam-viewer/releases/download/v1.0/nam-viewer-1.0-win-amd64.exe): run it |
| Linux x86_64 | [nam-viewer-1.0-linux-x86_64.tar.gz](https://github.com/hanulso78/nam-viewer/releases/download/v1.0/nam-viewer-1.0-linux-x86_64.tar.gz): unpack, then `./nam-viewer` |

**Windows says "Windows protected your PC"?** The program is not signed with a code-signing certificate, so
Microsoft Defender SmartScreen warns about it the first time. Click **More info**, then **Run anyway**. If your
browser holds the download back, choose **Keep**. Another way: right-click the file, Properties, tick
**Unblock**, then run it.

Open traces with **Open** (Ctrl+O), by dropping them on the window, or from the command line:

    nam-viewer out.nam out.tr

Three example runs are built in (Start page or Home > Examples): a wired network of 12 nodes with TCP, CBR and
on/off flows and a failing link, a wireless network of 20 moving nodes with AODV, and the classic four-node
script. Their ns-2 scripts are in [examples](examples).

Keys: Space or F5 play/pause, Left/Right step, Home back to the start, Ctrl+W close the tab.

## Run from the sources

NAM Viewer is a Tcl/Tk program. It needs [tkribbon](https://github.com/hanulso78/tkribbon-release) (free for personal use; see its license), for example a
tkribbon tclkit of Tcl/Tk 8.6 or 9.0:

    tclkit-tkribbon namview.tcl ?file ...?

The viewer and the trace readers are Tcl packages in `lib/namviewer1.0` and can be used in your own programs:

```tcl
lappend auto_path lib
package require nstrace
set t [NsTrace::Load out.tr]
puts [NsTrace::Report $t]
NsTrace::Csv $t flows flows.csv
```

`examples/stats.tcl` shows the numbers of a packet trace with a few tkribbon widgets.

## Build

    tclkit-cli build.tcl ?win|linux|all?

wraps `namview.tcl` (as `main.tcl`), `lib`, `icons` and `examples` into a Tcl 9 tclkit with tkribbon and writes
`dist/<version>/nam-viewer-<version>-win-amd64.exe` and `dist/<version>/nam-viewer-<version>-linux-x86_64.tar.gz`, with
`dist/<version>/release-notes.md` from `release-notes/<version>.md` when there is one. See the top of
`build.tcl` for where it looks for the kits. `tools/mkicon.tcl` makes `icons/app.png` and `icons/app.ico` from
`icons/app.svg`.

## Made with tkribbon, built with MyTcl

The ribbon, backstage, start page, tabs, status bar, graphs, data grids and key-figure tiles are widgets of
**[tkribbon](https://github.com/hanulso78/tkribbon-release)**, a widget library for Tcl/Tk (and Python's tkinter) written in C. The program was written and
debugged in **[MyTcl](https://github.com/hanulso78/mytcl-release)**, a Tcl/Tk IDE.

Icons: Visual Studio Image Library (Microsoft).

## License

The sources are under the [MIT License](LICENSE). The ready-made executables contain a tkribbon runtime and may be
used and passed on free of charge by anyone, organizations included; tkribbon in other programs is under [its own
license](https://github.com/hanulso78/tkribbon-release).
