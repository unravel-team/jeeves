// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const Command = @import("cli.zig").Command;
const std = @import("std");
const Palette = @import("color.zig").Palette;

const decision_help =
    \\--task ID keeps only the rows for one Bead ID. A short ID such as 3qm.33 never matches 3qm.331.
    \\--open opens the Rex board from a script or an agent, where stdout is not a terminal.
    \\--background opens the board without taking focus.
    \\A filtered board gets its own tab. The same filter focuses that tab again.
    \\
;

// Help lists separate the command and description with two or more spaces.
// Command-specific usage also has inline flags inside optional groups.
pub fn write(out: *std.Io.Writer, color: Palette, help: []const u8) !void {
    if (!color.enabled) return out.writeAll(help);
    var lines = std.mem.splitScalar(u8, help, '\n');
    while (lines.next()) |line| {
        if (std.mem.endsWith(u8, line, ":")) {
            try color.write(out, .bold, line);
        } else if (std.mem.startsWith(u8, line, "  ") and line.len > 2 and line[2] != ' ' and std.mem.indexOf(u8, line[2..], "  ") != null) {
            const end = 2 + std.mem.indexOf(u8, line[2..], "  ").?;
            try out.writeAll("  ");
            try color.write(out, .cyan, line[2..end]);
            try out.writeAll(line[end..]);
        } else {
            var n: usize = 0;
            var command = false;
            while (n < line.len) {
                if (std.ascii.isAlphanumeric(line[n]) or line[n] == '-') {
                    const start = n;
                    while (n < line.len and (std.ascii.isAlphanumeric(line[n]) or line[n] == '-' or line[n] == '_')) n += 1;
                    const word = line[start..n];
                    if (start == 0 and std.mem.eql(u8, word, "Usage") and n < line.len and line[n] == ':') {
                        n += 1;
                        try color.write(out, .bold, "Usage:");
                    } else if (std.mem.startsWith(u8, word, "--") or std.mem.startsWith(u8, word, "JEEVES_")) {
                        try color.write(out, .cyan, word);
                    } else if ((command and std.meta.stringToEnum(Command, word) != null) or start == 2) {
                        try color.write(out, .cyan, word);
                        command = false;
                    } else {
                        if (std.mem.eql(u8, word, "jeeves")) command = true;
                        try out.writeAll(word);
                    }
                } else {
                    try out.writeByte(line[n]);
                    n += 1;
                }
            }
        }
        if (lines.index != null) try out.writeByte('\n');
    }
}

pub fn forCommand(command: Command) []const u8 {
    return switch (command) {
        .init => "Usage: jeeves init [--dry-run] [--source-root PATH] [--json | --start-at-login [--yes]] [PATH]\nCreate a home or refresh Rex files and reload the local cockpit. Save drafts first.\n",
        .update => "Usage: jeeves update [--check | vMAJOR.MINOR.PATCH] [--json]\nAfter installation, show release notes if available. With --json, release_notes contains the notes or null.\n",
        .doctor => "Usage: jeeves [--home PATH] doctor [--json]\n",
        .start => "Usage: jeeves [--home PATH] start [--open-app]\n",
        .stop => "Usage: jeeves [--home PATH] stop\n",
        .restart => "Usage: jeeves [--home PATH] restart\n",
        .activity => "Usage: jeeves [--home PATH] activity [--json]\n",
        .status => "Usage: jeeves [--home PATH] status [--plain | --json | --open | --background] [--width N]\n",
        .tasks => "Usage: jeeves [--home PATH] tasks [--project PROJECT] [--task ID] [--needs-you] [--plain | --json | --open | --background] [--width N]\n  tasks detail ID --json\n  tasks reply ID --if-revision HASH --stdin --json\n" ++ decision_help,
        .watch => "Usage: jeeves [--home PATH] watch [--interval SECONDS] [--checks N] [--watchdog-interval SECONDS]\n",
        .events => "Usage: jeeves [--home PATH] events [--follow | --wait] [--poll SECONDS] [--no-projects]\n",
        .intercom => "Usage: jeeves [--home PATH] intercom <list|send|ask|reply> [--to PEER] [--id MSG_ID] [--text TEXT|-] [--no-wake] [--json]\n",
        .worker => "Usage: jeeves [--home PATH] worker <launch|exec|attach|resume|park|list|stop> [options]\n  launch --name NAME --task ID --cwd PATH --brief PATH [--role worker|reviewer] [--add-dir PATH]... [--session NAME] [--title TEXT] [--read-only] [--prompt TEXT]\n  list [--json] [--width N]\n  resume NAME\n  park NAME\n  exec NAME --claim NONCE\n  attach [--id ID] [--path PATH] [--source assigned|environment|hook]\n  stop NAME [--keep-tab] [--expect-task ID] [--expect-generation N] [--expect-agent-session ID] [--expect-block ID] [--json]\n",
        .deputy => "Usage: jeeves [--home PATH] deputy NAME EPIC... [--projects FOLDER]...\n",
        .release => "Usage: jeeves [--home PATH] release NAME\n",
        .brief => "Usage: jeeves brief write --task ID [--attempt N] --stdin\n",
        .handoff => "Usage: jeeves handoff write --stdin\n",
        .home => "Usage: jeeves home commit [--message MSG] [PATHS...]\n",
        .guard => "Usage: jeeves guard report\n       jeeves guard --role manager|deputy|watchdog|worker|reviewer|interview --program claude|agy|pi [--read-only] [--enforce]\n",
        .watchdog => "Usage: jeeves [--home PATH] watchdog [stats | ack TASK REVISION CATEGORY --useful|--noise]\n",
        .intake => "Usage: jeeves [--home PATH] intake [--drop] [--title TEXT] [--brief TEXT|-] [--words TEXT] [--project PATH|--no-project]\n",
        .new => "Usage: jeeves [--home PATH] new [TOPIC] [--project PATH|--no-project]\n",
        .note => "Usage: jeeves [--home PATH] note PROJECT [--decision] [--title TEXT] [--whats-new TEXT] [--json | --open | --background]\nNote reads the entry text from stdin and prints the entry ID.\n--open also opens a Rex tab that shows only the new entry, ready for a reply. --background does that without taking focus.\nLater, unread PROJECT --entry ID --open opens the same tab.\n",
        .projects => "Usage: jeeves [--home PATH] projects [PROJECT] [--task ID] [--needs-you] [--plain | --json | --open | --background]\nWith --task or --needs-you, projects lists the matching unread entries, as unread --decisions does.\n" ++ decision_help,
        .report => "Usage: jeeves report PROJECT progress|decisions --json\n       jeeves report mark-read PROJECT KIND --entry ID --if-revision REV --json\n       jeeves report reply PROJECT KIND --entry ID --if-revision REV --stdin --json\n       jeeves report pending --json\n       jeeves report ack ID --json\n",
        .overview => "Usage: jeeves overview --json\n",
        .artifacts => "Usage: jeeves artifacts PROJECT [--worker NAME] --json\n",
        .artifact => "Usage: jeeves artifact PROJECT ID --if-revision REV [--offset N] --json\n",
        .read => "Usage: jeeves [--home PATH] read PROJECT [--decisions | --all] [--json]\n       jeeves read --closed [--dry-run] [--project PROJECT] [--decisions | --all] [--json]\nMark unread progress read. --decisions selects only decisions. --all selects both.\n",
        .unread => "Usage: jeeves [--home PATH] unread [PROJECT] [--decisions] [--needs-you] [--task ID] [--entry ID] [--plain | --json | --open | --background]\n--entry selects one unread progress entry or decision by the ID that note or unread --json prints. It needs no --decisions.\n" ++ decision_help,
        .housekeeping => "Usage: jeeves [--home PATH] housekeeping [--plain | --json | --open | --background]\n       jeeves housekeeping act --kind close-tab|kill-session|trash-workspace|forget-workspace --target ID --yes [--expect landed|forgotten] [--json]\n",
        .@"local-changes" => "Usage: jeeves [--home PATH] local-changes [--plain | --json | --open | --background] [--commits]\n       jeeves local-changes diff PATH --json\n",
        .plugin => "Usage: jeeves plugin {install SOURCE [--sha256 HEX] | update ID | uninstall ID | list [--available] | status [ID] | enable ID | disable ID} [--scope user|project|local] [--json]\n       jeeves plugin marketplace {add SOURCE | list | update MARKET | remove MARKET}\n       jeeves plugin {validate PATH | link DIR | gc | upgrade ID SOURCE [--sha256 HEX]}\n       jeeves [--home PATH] plugin run ID VERB [ARG ...]\n       jeeves --home PATH plugin schedule {enable|disable} ID [--json]\n       A manual check can launch a declared worker without enabling background checks.\n       jeeves --home PATH plugin resolve ID RUN_KEY {launched|abandoned} [--json]\n",
        .skill => "Usage: jeeves skill show NAME (including jeeves-pi) | {show|setup|status|remove} ID/NAME | {setup|status|remove} [--project | --target PATH]\n",
        .prompt => "Usage: jeeves [--home PATH] prompt show worker-brief | reviewer-brief | ID/NAME\n",
        .help => "Usage: jeeves help [agent|remote]\n",
        .version => "Usage: jeeves version\n",
    };
}
