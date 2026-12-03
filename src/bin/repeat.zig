//! Repeat a command until it succeeds.

const std = @import("std");
const stdgo = @import("stdgo");
const zigcli = @import("zigcli");
const structargs = zigcli.structargs;
const util = @import("util.zig");

pub fn main(init: std.process.Init) !void {
    var gpa = util.Allocator.instance;
    defer gpa.deinit();
    const allocator = gpa.allocator();

    const opt = try structargs.parse(allocator, init.io, init.minimal.args, struct {
        max: ?usize,
        interval: ?[]const u8 = null,
        version: bool = false,
        help: bool = false,

        pub const __shorts__ = .{
            .max = .m,
            .interval = .i,
            .version = .v,
            .help = .h,
        };

        pub const __messages__ = .{
            .max = "Max times to repeat",
            .interval = "Pause interval between repeats (e.g. 5, 500ms, 1m30s)",
            .version = "Print version",
            .help = "Print help information",
        };
    }, .{
        .argument_prompt = "command",
        .version_string = util.get_build_info(),
    });
    defer opt.deinit();

    const pause_duration: ?stdgo.time.Duration = if (opt.options.interval) |raw_interval|
        try util.parseDurationFlexible(raw_interval)
    else
        null;

    const argv = if (opt.positional_arguments.len == 0) {
        return error.NoCommand;
    } else opt.positional_arguments;

    var keep_running = true;
    var iteration: usize = 0;
    while (keep_running) {
        iteration += 1;
        if (opt.options.max) |max| {
            if (max != 0 and iteration >= max) {
                keep_running = false;
            }
        }
        if (try run(init.io, argv)) |exit_code| {
            if (exit_code == 0) keep_running = false;
        }

        if (keep_running) {
            if (pause_duration) |duration| {
                try stdgo.time.sleep(init.io, duration);
            }
        }
    }
}

fn run(io: std.Io, argv: []const []const u8) !?u8 {
    var child = try std.process.spawn(io, .{ .argv = argv });
    const term = try child.wait(io);
    return switch (term) {
        .exited => |code| code,
        else => null,
    };
}
