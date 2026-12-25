const std = @import("std");

const TestCase = struct {
    name: []const u8,
    file_path: []const u8,
    expected_stdout: []const u8,
    expected_stderr: []const u8 = "",
    expected_exit_code: u8 = 0,
    run_args: []const []const u8 = &.{},
};

const test_cases = [_]TestCase{
    .{
        .name = "helloworld #write syscall",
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
        .name = "array byte hello world with #write",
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
    .{
        .name = "slices []T, @slice, coercion, properties, and bounds-checked indexing",
        .file_path = "examples/slices.sub",
        .expected_stdout = "ABCDEFGHIJKLMNOPQRSTUV",
    },
    .{
        .name = "runtime bounds check fails on dynamic array index >= len",
        .file_path = "examples/bounds_array_oob.sub",
        .expected_stdout = "",
        .expected_stderr = "index out of bounds\n",
        .expected_exit_code = 1,
    },
    .{
        .name = "runtime as-cast check fails on negative i32 to u64 for indexing",
        .file_path = "examples/bounds_array_neg.sub",
        .expected_stdout = "",
        .expected_stderr = "invalid cast\n",
        .expected_exit_code = 1,
    },
    .{
        .name = "runtime bounds check fails on slice index >= len",
        .file_path = "examples/bounds_slice_oob.sub",
        .expected_stdout = "",
        .expected_stderr = "index out of bounds\n",
        .expected_exit_code = 1,
    },
    .{
        .name = "runtime bounds check fails on @slice range out of bounds",
        .file_path = "examples/bounds_slice_range.sub",
        .expected_stdout = "",
        .expected_stderr = "index out of bounds\n",
        .expected_exit_code = 1,
    },
    .{
        .name = "safe as-cast integer conversions and boundary values",
        .file_path = "examples/cast.sub",
        .expected_stdout = "ABCDGH",
    },
    .{
        .name = "runtime as-cast check fails on i32 overflow to u8",
        .file_path = "examples/cast_overflow_u8.sub",
        .expected_stdout = "",
        .expected_stderr = "invalid cast\n",
        .expected_exit_code = 1,
    },
    .{
        .name = "runtime as-cast check fails on i64 overflow to i32",
        .file_path = "examples/cast_overflow_i32.sub",
        .expected_stdout = "",
        .expected_stderr = "invalid cast\n",
        .expected_exit_code = 1,
    },
    .{
        .name = "runtime as-cast check fails on u64 overflow to i64",
        .file_path = "examples/cast_u64_to_i64_overflow.sub",
        .expected_stdout = "",
        .expected_stderr = "invalid cast\n",
        .expected_exit_code = 1,
    },
    .{
        .name = "linux syscalls #write, #mmap, #munmap, #open, #read, #close, #exit",
        .file_path = "examples/syscalls.sub",
        .expected_stdout = "SYS:MMAPfn main() ",
    },
    .{
        .name = "linux syscall #exit sets custom exit status",
        .file_path = "examples/syscall_exit_code.sub",
        .expected_stdout = "",
        .expected_exit_code = 42,
    },
    .{
        .name = "multi-file imports with relative, diamond, circular deduplication and fibonacci",
        .file_path = "examples/imports/main.sub",
        .expected_stdout = "fib(10)=55 fib(20)=6765",
    },
    .{
        .name = "stdlib import @std.sub with args()",
        .file_path = "examples/std_args.sub",
        .expected_stdout = "./build/output|hello|world|123",
        .run_args = &.{ "hello", "world", "123" },
    },
    .{
        .name = "runtime as-cast check fails on unaligned pointer cast",
        .file_path = "examples/cast_unaligned_ptr.sub",
        .expected_stdout = "",
        .expected_stderr = "invalid cast\n",
        .expected_exit_code = 1,
    },
    .{
        .name = "standard integer primitives i8, u8, i16, u16, i32, u32, i64, u64",
        .file_path = "examples/integer_primitives.sub",
        .expected_stdout = "ABCDEFGHIJ",
    },
    .{
        .name = "runtime as-cast check fails on i16 underflow to i8",
        .file_path = "examples/cast_overflow_i8.sub",
        .expected_stdout = "",
        .expected_stderr = "invalid cast\n",
        .expected_exit_code = 1,
    },
    .{
        .name = "runtime as-cast check fails on u32 overflow to u16",
        .file_path = "examples/cast_overflow_u16.sub",
        .expected_stdout = "",
        .expected_stderr = "invalid cast\n",
        .expected_exit_code = 1,
    },
    .{
        .name = "runtime as-cast check fails on u32 overflow to i32",
        .file_path = "examples/cast_u32_to_i32_overflow.sub",
        .expected_stdout = "",
        .expected_stderr = "invalid cast\n",
        .expected_exit_code = 1,
    },
    .{
        .name = "floating-point primitives f32 and f64 arithmetic, NaN comparisons, aggregates, and casts",
        .file_path = "examples/floats.sub",
        .expected_stdout = "ABCDEF",
    },
    .{
        .name = "runtime as-cast check fails on NaN to i32",
        .file_path = "examples/cast_nan_to_int.sub",
        .expected_stdout = "",
        .expected_stderr = "invalid cast\n",
        .expected_exit_code = 1,
    },
    .{
        .name = "runtime as-cast check fails on +inf to i64",
        .file_path = "examples/cast_inf_to_int.sub",
        .expected_stdout = "",
        .expected_stderr = "invalid cast\n",
        .expected_exit_code = 1,
    },
    .{
        .name = "runtime as-cast check fails on f64 256.0 overflow to u8",
        .file_path = "examples/cast_float_overflow_u8.sub",
        .expected_stdout = "",
        .expected_stderr = "invalid cast\n",
        .expected_exit_code = 1,
    },
    .{
        .name = "runtime as-cast check fails on negative f64 to u64",
        .file_path = "examples/cast_neg_float_to_u64.sub",
        .expected_stdout = "",
        .expected_stderr = "invalid cast\n",
        .expected_exit_code = 1,
    },
    .{
        .name = "generics structs, functions, type inference, recursion, and @size_of",
        .file_path = "examples/generics.sub",
        .expected_stdout = "ABCDEF",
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

        var argv: std.ArrayList([]const u8) = .empty;
        defer argv.deinit(alloc);
        try argv.append(alloc, "./build/output");
        try argv.appendSlice(alloc, tc.run_args);

        const run_res = try std.process.run(alloc, io, .{
            .argv = argv.items,
        });
        defer alloc.free(run_res.stdout);
        defer alloc.free(run_res.stderr);

        if (run_res.term != .exited or run_res.term.exited != tc.expected_exit_code) {
            std.debug.print(
                "[FAIL] {s}: expected exit code {}, got {}\n",
                .{ tc.name, tc.expected_exit_code, run_res.term },
            );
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

        if (!std.mem.eql(u8, tc.expected_stderr, run_res.stderr)) {
            std.debug.print(
                "[FAIL] {s}: expected stderr \"{s}\", got \"{s}\"\n",
                .{ tc.name, tc.expected_stderr, run_res.stderr },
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
