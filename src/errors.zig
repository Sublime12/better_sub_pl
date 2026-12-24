const std = @import("std");
const builtin = @import("builtin");

const lexer_pkg = @import("lexer.zig");

const Cursor = lexer_pkg.Cursor;

const panic = std.debug.panic;

pub fn print_error_line(
    comptime fmt: []const u8,
    args: anytype,
    file_path: []const u8,
    content: []const u8,
    cursor: Cursor,
) void {
    if (builtin.is_test) return;
    if (content.len == 0) {
        std.debug.print("\n{s}: ", .{file_path});
        std.debug.print(fmt ++ "\n", args);
        return;
    }

    var begin: usize = @min(cursor.pos, content.len - 1);
    var end: usize = @min(cursor.pos, content.len);

    var nb_line: usize = 3;
    while (true) {
        if (begin == 0) break;
        if (content[begin] == '\n' and nb_line == 0) break;
        if (content[begin] == '\n') nb_line -= 1;
        begin -= 1;
    }
    while (begin > 0 and content[begin] != '\n') begin -= 1;

    while (end < content.len and content[end] != '\n') end += 1;

    const content_error = content[begin..end];

    const GREEN_TAG = "\x1b[32m";
    const RED_TAG = "\x1b[31m";
    const END_TAG = "\x1b[0m";
    std.debug.print(
        "\n" ++ GREEN_TAG ++ "{s}:{}:{}" ++ END_TAG ++ " ",
        .{
            file_path,
            cursor.row + 1,
            cursor.col,
        },
    );

    std.debug.print(fmt ++ "\n", args);
    std.debug.print("{s}\n", .{content_error});

    const pad = if (cursor.col > 0) cursor.col - 1 else 0;
    for (0..pad) |_| {
        std.debug.print(" ", .{});
    }
    std.debug.print(RED_TAG ++ "^" ++ END_TAG ++ "\n", .{});
}
