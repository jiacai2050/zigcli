//! Run a command with bounded time.
//! https://github.com/coreutils/coreutils/blob/v9.6/src/timeout.c

const std = @import("std");
const builtin = @import("builtin");
const stdgo = @import("stdgo");
const util = @import("util.zig");

const assert = std.debug.assert;

pub fn main(init: std.process.Init) !void {
    const exit_code = try run(init);
    if (exit_code != 0) {
        std.process.exit(exit_code);
    }
}

fn waitChild(
    child: *std.process.Child,
    io: std.Io,
    reaped: *std.atomic.Value(bool),
) std.process.Child.WaitError!std.process.Child.Term {
    defer reaped.store(true, .release);
    return child.wait(io);
}

fn terminateChild(child: *std.process.Child, pid: std.process.Child.Id, io: std.Io) void {
    if (builtin.os.tag == .windows) {
        child.kill(io);
    } else {
        assert(pid > 0);
        // Send SIGKILL without calling waitpid; the `.done` task performs the sole wait().
        std.posix.kill(pid, .KILL) catch |err| switch (err) {
            error.ProcessNotFound => {},
            else => std.log.err("Failed to kill child pid {d}: {t}", .{ pid, err }),
        };
    }
}

fn run(init: std.process.Init) !u8 {
    var gpa_instance = util.Allocator.instance;
    defer gpa_instance.deinit();
    const gpa = gpa_instance.allocator();

    const args = try init.minimal.args.toSlice(gpa);
    defer gpa.free(args);

    if (args.len < 3) {
        std.debug.print(
            \\Usage:
            \\ {s} DURATION COMMAND [ARG]...
            \\Examples:
            \\ {s} 5 sleep 10
            \\ {s} 500ms sleep 1
            \\
        , .{ args[0], args[0], args[0] });
        return 1;
    }

    const timeout_duration = try util.parseDurationFlexible(args[1]);
    assert(@backingInt(timeout_duration) >= 0);
    const command_argv = args[2..];

    var child = try std.process.spawn(init.io, .{ .argv = command_argv });
    const pid = child.id orelse return 125;
    var reaped = std.atomic.Value(bool).init(false);

    const Event = union(enum) {
        done: std.process.Child.WaitError!std.process.Child.Term,
        timed_out: anyerror!void,
    };
    var event_buffer: [2]Event = undefined;
    var select = std.Io.Select(Event).init(init.io, &event_buffer);
    defer select.cancelDiscard();

    select.async(.done, waitChild, .{ &child, init.io, &reaped });
    select.async(.timed_out, stdgo.time.sleep, .{ init.io, timeout_duration });

    switch (try select.await()) {
        .done => |term_result| {
            const term = try term_result;
            return switch (term) {
                .exited => |status| status,
                else => blk: {
                    std.log.err("Child internal error, term:{any}", .{term});
                    break :blk 125;
                },
            };
        },
        .timed_out => {
            if (!reaped.load(.acquire)) {
                terminateChild(&child, pid, init.io);
            }
            return 124;
        },
    }
}
