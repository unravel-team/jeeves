// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const Command = @import("cli.zig").Command;

pub fn forCommand(command: Command) []const u8 {
    return switch (command) {
        .init => "Usage of init:\n  -source-root string\n    \tSource tree root (default ~/src)\n  -start-at-login\n    \tOffer to write and load a macOS LaunchAgent\n  -yes\n    \tConfirm --start-at-login without a prompt\n",
        .@"session-learning" => "Usage of session-learning extract:\n  -claude-live string\n    \tExplicit Claude live-session records\n  -claude-root string\n    \tExplicit Claude source root\n  -exclude-cwd value\n    \tExclude a job cwd and its descendants (repeatable)\n  -max-message-chars int\n    \tMaximum redacted characters per message (default 8000)\n  -out string\n    \tPrivate output directory\n  -pi-root string\n    \tExplicit Pi source root\n  -since string\n    \tInclusive RFC3339 start\n  -until string\n    \tExclusive RFC3339 end\n",
        .@"spring-clean" => "Usage of spring-clean:\n  -credential-budget duration\n    \tShared transcript scan time budget (default 10m0s)\n  -section string\n    \tCollect one section\n  -since duration\n    \tUsage window (Go duration, e.g. 2160h) (default 2160h0m0s)\n",
        .housekeeping => "Usage of housekeeping:\n",
        .@"local-changes" => "Usage of local-changes:\n  -commits\n    \tInclude individual commits\n  -json\n    \tPrint raw inventory\n",
        .tasks => "Usage of tasks:\n  -json\n    \tPrint raw JSON\n  -width int\n    \tInternal caller terminal width (0 detects stdout)\n",
        .status => "Usage of status:\n  -json\n    \tPrint raw JSON\n  -width int\n    \tInternal caller terminal width (0 detects stdout)\n",
        .start => "Usage of start:\n  -open-app\n    \tOpen configured Rex app\n",
        .events => "Usage of events:\n  -follow\n    \tFollow both event streams\n  -poll float\n    \tPoll interval in seconds (default 1)\n",
        .watch => "Usage of watch:\n  -checks int\n    \tNumber of checks (0 means unbounded)\n  -interval float\n    \tCheck interval in seconds (default 600)\n  -watchdog-interval float\n    \tActive-work watchdog interval (default 3600)\n",
        .skill => "Usage of skill setup:\n  -target string\n    \tExplicit agent skill directory\n",
        .intake => "Usage of intake:\n  -brief string\n    \tSelf-contained brief or - for stdin\n  -drive\n    \tLocal work through review\n  -drop\n    \tAsk the manager to stop tracking an initiative\n  -no-project\n    \tSuppress project inference\n  -project string\n    \tProject path on the execution host (not the Jeeves home)\n  -request-stdin\n    \tInternal structured intake transport\n  -title string\n    \tRequest title\n  -track\n    \tRecord without execution authority\n  -words string\n    \tOperator's verbatim request\n",
        .new => "Usage of new:\n  -caller-home-relative string\n    \tInternal caller cwd mapping\n  -no-project\n    \tSuppress project inference\n  -project string\n    \tProject path on the execution host (not the Jeeves home)\n",
        else => "",
    };
}
