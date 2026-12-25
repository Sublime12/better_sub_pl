const std = @import("std");

const TestCase = struct {
    name: []const u8,
    file_path: []const u8,
    expected_stdout: []const u8,
};

const test_cases = [_]TestCase{
    .{
        .name = "helloworld put_char(65)",
        .file_path = "examples/helloworld.sub",
        .expected_stdout = "A",
    },
    .{
        .name = "if basic bool and int conditions",
        .file_path = "examples/if_basic.sub",
        .expected_stdout = "AB",
    },
    .{
        .name = "if elseif else branches",
        .file_path = "examples/if_elseif_else.sub",
        .expected_stdout = "ABCD",
    },
    .{
        .name = "nested if and scoped variables",
        .file_path = "examples/if_nested_and_vars.sub",
        .expected_stdout = "ABDC",
    },
    .{
        .name = "struct basic init, copy, and field access",
        .file_path = "examples/struct_basic.sub",
        .expected_stdout = "AA",
    },
    .{
        .name = "struct nested forward ref and chained fields",
        .file_path = "examples/struct_nested.sub",
        .expected_stdout = "ABCAED",
    },
    .{
        .name = "array byte hello world with put_char",
        .file_path = "examples/array_hello_world.sub",
        .expected_stdout = "Hello world",
    },
    .{
        .name = "array dynamic index, 2d copy, and struct combos",
        .file_path = "examples/array_complex.sub",
        .expected_stdout = "BCFGH",
    },
    .{
        .name = "while loops with break, continue, nesting, and scoped vars",
        .file_path = "examples/while_loop.sub",
        .expected_stdout = "ABCDEFGH",
    },
    .{
        .name = "reassignment of vars, struct fields, arrays, and dynamic elements",
        .file_path = "examples/reassignment.sub",
        .expected_stdout = "BCEFGKLNPQVXWQYQZABHoHo",
    },
    .{
        .name = "operators arithmetic, precedence, comparisons, unary, and short-circuit",
        .file_path = "examples/operators.sub",
        .expected_stdout = "ABCDEFGHIJKLMNOP",
    },
    .{
        .name = "function parameters, return values, structs, arrays, and nested calls",
        .file_path = "examples/functions.sub",
        .expected_stdout = "ABCDEFGHIJKLMNOEPQRSTU",
    },
    .{
        .name = "i64, u64, mutable pointers, deref, and slice buffer indexing",
        .file_path = "examples/pointers_and_64bit.sub",
        .expected_stdout = "ABCDEFGHIJKLMNO",
    },
};

pub fn main(init: std.process.Init) !void {
    const alloc = std.heap.page_allocator;
    const io = init.io;

    var failed: usize = 0;

    for (test_cases) |tc| {
        const compile_res = try std.process.run(alloc, io, .{
            .argv = &.{ "./zig-out/bin/sub2_lang", "--gen", tc.file_path },
        });
        defer alloc.free(compile_res.stdout);
        defer alloc.free(compile_res.stderr);

        if (compile_res.term != .exited or compile_res.term.exited != 0) {
            std.debug.print("[FAIL] {s}: compiler exited with {}\n{s}\n", .{
                tc.name,
                compile_res.term,
                compile_res.stderr,
            });
            failed += 1;
            continue;
        }

        const run_res = try std.process.run(alloc, io, .{
            .argv = &.{"./build/output"},
        });
        defer alloc.free(run_res.stdout);
        defer alloc.free(run_res.stderr);

        if (run_res.term != .exited or run_res.term.exited != 0) {
            std.debug.print("[FAIL] {s}: binary exited with {}\n", .{ tc.name, run_res.term });
            failed += 1;
            continue;
        }

        if (!std.mem.eql(u8, tc.expected_stdout, run_res.stdout)) {
            std.debug.print(
                "[FAIL] {s}: expected stdout \"{s}\", got \"{s}\"\n",
                .{ tc.name, tc.expected_stdout, run_res.stdout },
            );
            failed += 1;
            continue;
        }

        std.debug.print("[PASS] {s}\n", .{tc.name});
    }

    if (failed > 0) {
        std.process.exit(1);
    }
}
