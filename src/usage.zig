// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const Command = @import("cli.zig").Command;

pub fn forCommand(command: Command) []const u8 {
    return switch (command) {
        .init => "Usage: jeeves init [--source-root PATH] [--start-at-login [--yes]] [PATH]\n",
        .update => "Usage: jeeves update [--check | vMAJOR.MINOR.PATCH] [--json]\nAfter installation, show release notes if available. With --json, release_notes contains the notes or null.\n",
        .doctor => "Usage: jeeves [--home PATH] doctor\n",
        .start => "Usage: jeeves [--home PATH] start [--open-app]\n",
        .stop => "Usage: jeeves [--home PATH] stop\n",
        .restart => "Usage: jeeves [--home PATH] restart [--finish-pid PID --finish-start STAMP]\n",
        .status => "Usage: jeeves [--home PATH] status [--json] [--width N]\n",
        .tasks => "Usage: jeeves [--home PATH] tasks [--json] [--width N]\n",
        .watch => "Usage: jeeves [--home PATH] watch [--interval SECONDS] [--checks N] [--watchdog-interval SECONDS]\n",
        .events => "Usage: jeeves [--home PATH] events [--follow | --wait] [--poll SECONDS] [--no-projects]\n",
        .@"projects-watch" => "Usage: jeeves [--home PATH] projects-watch [--poll SECONDS] [--checks N]\n",
        .intercom => "Usage: jeeves [--home PATH] intercom <listen|list|send|ask|reply|broker> [--to PEER] [--id MSG_ID] [--text TEXT|-] [--no-wake] [--json]\n",
        .worker => "Usage: jeeves [--home PATH] worker <launch|list|stop> [options]\n  launch --name NAME --task ID --cwd PATH --brief PATH [--session NAME] [--title TEXT] [--read-only] [--prompt TEXT]\n  list [--json] [--width N]\n  stop NAME [--keep-tab]\n",
        .deputy => "Usage: jeeves [--home PATH] deputy NAME EPIC... [--projects FOLDER]...\n",
        .release => "Usage: jeeves [--home PATH] release NAME\n",
        .watchdog => "Usage: jeeves [--home PATH] watchdog\n",
        .intake => "Usage: jeeves [--home PATH] intake [--track|--drive|--drop] [--title TEXT] [--brief TEXT|-] [--words TEXT] [--project PATH|--no-project]\n",
        .new => "Usage: jeeves [--home PATH] new [TOPIC] [--project PATH|--no-project]\n",
        .note => "Usage: jeeves [--home PATH] note PROJECT [--decision] [--title TEXT] [--whats-new TEXT]\n",
        .projects => "Usage: jeeves [--home PATH] projects\n",
        .unread => "Usage: jeeves [--home PATH] unread [PROJECT] [--decisions] [--needs-you]\n",
        .housekeeping => "Usage: jeeves [--home PATH] housekeeping\n",
        .@"local-changes" => "Usage: jeeves [--home PATH] local-changes [--json] [--commits]\n",
        .plugin => "Usage: jeeves plugin {install SOURCE [--sha256 HEX] | upgrade ID SOURCE [--sha256 HEX] | list | info ID | link DIR | remove ID} [--json]\n       jeeves [--home PATH] plugin run ID VERB [ARG ...]\n       jeeves --home PATH plugin enable ID worker.request --workspace DIR --prompt NAME --coordinator NAME --persona NAME [--json]\n       jeeves --home PATH plugin enable ID watch.tick [--json]\n       jeeves --home PATH plugin disable ID {watch.tick|worker.request} [--json]\n       jeeves --home PATH plugin resolve ID RUN_KEY {launched|abandoned} [--json]\n",
        .skill => "Usage: jeeves skill show NAME (including jeeves-pi) | {show|setup|status|remove} ID/NAME | {setup|status|remove} [--project | --target PATH]\n",
        .prompt => "Usage: jeeves [--home PATH] prompt show worker-brief | ID/NAME\n",
        .help => "Usage: jeeves help\n",
        .version => "Usage: jeeves version\n",
    };
}
