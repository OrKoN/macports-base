# -*- coding: utf-8; mode: tcl; tab-width: 4; indent-tabs-mode: nil; c-basic-offset: 4 -*- vim:fenc=utf-8:ft=tcl:et:sw=4:ts=4:sts=4

package require tcltest 2
namespace import tcltest::*

source [file dirname $argv0]/../library.tcl

set path [file dirname [file normalize $argv0]]
load_variables $path

# Rebuilds PortIndex inside ${test_root}/ports for the copied Portfile.
# Passes -f to avoid the 1-second $oldmtime >= $mtime skip in portindex.tcl.
proc reindex_local_ports {} {
    global portsrc test_tclsh top_srcdir test_root test_portfile

    file mtime $test_portfile [clock seconds]
    without_darwintrace_env {
        with_portsrc $portsrc {
            exec -ignorestderr ${test_tclsh} ${top_srcdir}/src/port/portindex.tcl -f ${test_root}/ports 2>@1
        }
    }
}

# Updates the version field in the local Portfile copy and reindexes.
proc set_port_version {ver} {
    global test_portfile

    set fd [open $test_portfile r]
    set content [read $fd]
    close $fd

    regsub -line {^version[ \t]+[0-9]+$} $content "version         $ver" updated
    if {$updated eq $content} {
        error "Failed to update version in $test_portfile to $ver"
    }

    set fd [open $test_portfile w]
    puts -nonewline $fd $updated
    close $fd

    reindex_local_ports
}

# Writes val to last_reclaim in the test prefix.
proc set_last_reclaim {val} {
    global test_root

    set reclaim_file ${test_root}/opt/local/var/macports/last_reclaim
    set fd [open $reclaim_file w]
    puts $fd $val
    close $fd
}

# Reads and trims last_reclaim from the test prefix.
proc get_last_reclaim {} {
    global test_root

    set reclaim_file ${test_root}/opt/local/var/macports/last_reclaim
    set fd [open $reclaim_file r]
    set content [string trim [read $fd]]
    close $fd
    return $content
}

# Runs port with the given arguments, replacing $output_file with its output.
# Returns 0 on success.
proc port_cmd {args} {
    global output_file portsrc test_tclsh top_srcdir

    set result [catch {
        without_darwintrace_env {
            with_portsrc $portsrc {
                exec -ignorestderr ${test_tclsh} ${top_srcdir}/src/port/port.tcl -N {*}$args > $output_file 2>@1
            }
        }
    }]
    return $result
}

# Returns the full contents of the last port command's output.
proc read_output {} {
    global output_file

    if {![file exists $output_file]} {
        return "<no output file>"
    }
    set fd [open $output_file r]
    set content [read $fd]
    close $fd
    return $content
}

# Returns 1 if a line of the last port command's output matches the
# glob pattern.
proc output_has {pattern} {
    set lines [split [read_output] \n]
    return [expr {[lsearch -glob $lines $pattern] != -1}]
}

# Creates a fresh test prefix with a local copy of Portfile (v1) installed.
# All generated files live inside ${test_root} so the source tree stays clean.
proc setup_installed_v1 {} {
    global path test_root test_portfile output_file

    set_dir
    file delete ${test_root}/ports/test
    file mkdir ${test_root}/ports/test/reclaim-reminder-outdated
    set test_portfile ${test_root}/ports/test/reclaim-reminder-outdated/Portfile
    file copy ${path}/Portfile $test_portfile
    set output_file ${test_root}/output

    reindex_local_ports
    if {[port_cmd install reclaim-reminder-outdated] != 0} {
        error "Failed to install reclaim-reminder-outdated v1 during setup"
    }
}

set reminder_pattern "*You haven't run 'sudo port reclaim' in two weeks*"

test reclaim_reminder_warns_when_up_to_date {
    When no installed ports are outdated and last_reclaim is stale,
    port displays the two-week reclaim reminder.
} -setup {
    setup_installed_v1
} -body {
    set_last_reclaim 0
    if {[port_cmd outdated] != 0} {
        return "FAIL: outdated command failed:\n[read_output]"
    }
    if {![output_has "*No installed ports are outdated*"]} {
        return "FAIL: expected no outdated ports:\n[read_output]"
    }
    if {![output_has $reminder_pattern]} {
        return "FAIL: expected reclaim reminder when up to date:\n[read_output]"
    }
    return "Reminder shown when up to date."
} -result "Reminder shown when up to date."

test reclaim_reminder_postponed_when_ports_outdated {
    Regression test for ticket #74094: when outdated ports exist and
    last_reclaim is stale, the two-week reclaim reminder should be postponed
    without resetting last_reclaim until after outdated ports are upgraded.
} -constraints knownBug -setup {
    setup_installed_v1
    set_port_version 2
} -body {
    set_last_reclaim 0
    if {[port_cmd outdated] != 0} {
        return "FAIL: outdated command failed:\n[read_output]"
    }
    if {![output_has "*reclaim-reminder-outdated*"]} {
        return "FAIL: reclaim-reminder-outdated not reported as outdated:\n[read_output]"
    }
    if {[output_has $reminder_pattern]} {
        return "FAIL: reclaim reminder triggered while outdated ports exist:\n[read_output]"
    }
    if {[get_last_reclaim] ne "0"} {
        return "FAIL: last_reclaim was reset while outdated ports exist (got '[get_last_reclaim]')"
    }
    return "Reminder postponed while outdated ports exist."
} -result "Reminder postponed while outdated ports exist."

test reclaim_reminder_resumes_after_upgrade_outdated {
    After upgrading outdated ports with a stale last_reclaim timestamp,
    the two-week reclaim reminder is displayed at the end of upgrade outdated.
} -setup {
    setup_installed_v1
    set_port_version 2
    set_last_reclaim 0
} -body {
    if {[port_cmd outdated] != 0} {
        return "FAIL: outdated command failed before upgrade:\n[read_output]"
    }
    if {![output_has "*reclaim-reminder-outdated*"]} {
        return "FAIL: reclaim-reminder-outdated not reported as outdated before upgrade:\n[read_output]"
    }
    if {[port_cmd upgrade outdated] != 0} {
        return "FAIL: upgrade outdated failed:\n[read_output]"
    }
    if {![output_has "*Activating reclaim-reminder-outdated @2_0*"]} {
        return "FAIL: reclaim-reminder-outdated was not upgraded to @2_0:\n[read_output]"
    }
    if {![output_has $reminder_pattern]} {
        return "FAIL: expected reclaim reminder after upgrade outdated:\n[read_output]"
    }
    if {[port_cmd outdated] != 0} {
        return "FAIL: outdated command failed after upgrade:\n[read_output]"
    }
    if {![output_has "*No installed ports are outdated*"]} {
        return "FAIL: ports still outdated after upgrade:\n[read_output]"
    }
    return "Reminder resumed after upgrade."
} -result "Reminder resumed after upgrade."

cleanup
cleanupTests
