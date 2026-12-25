const std = @import("std");

const lexer_pkg = @import("lexer.zig");
const parser_pkg = @import("parser.zig");
const loader_pkg = @import("loader.zig");
const sema_pkg = @import("sema.zig");
const codegen_pkg = @import("codegen.zig");
const types_pkg = @import("type.zig");
const ast_pkg = @import("ast.zig");

const Lexer = lexer_pkg.Lexer;
const Type = types_pkg.Type;
const FnInfo = types_pkg.FnInfo;
const LoaderErr = loader_pkg.LoaderErr;
const SemaErr = sema_pkg.SemaErr;
const SemaResult = sema_pkg.SemaResult;
const FnSignature = ast_pkg.FnSignature;

const load_program = loader_pkg.load_program;
const sema = sema_pkg.sema;
const gen = codegen_pkg.gen;

const assert = std.debug.assert;

const Options = struct {
    sema: bool,
    gen: bool,
    ast: bool,
    file_path: ?[]const u8,
};

pub fn main(init: std.process.Init) !void {
    const alloc = std.heap.page_allocator;

    const args = try init.minimal.args.toSlice(alloc);
    const io = init.io;

    const current_dir = std.Io.Dir.cwd();

    var options: Options = .{
        .sema = false,
        .gen = false,
        .ast = false,
        .file_path = null,
    };
    parse_args(args, &options);
    const file_path = options.file_path.?;

    const ast = load_program(alloc, io, file_path) catch |err| {
        switch (err) {
            LoaderErr.ImportFileNotFound => std.debug.print("import file not found\n", .{}),
            LoaderErr.ImportReadFailed => std.debug.print("failed to read imported file\n", .{}),
            LoaderErr.AbsoluteImportNotAllowed => std.debug.print("absolute import paths are not allowed\n", .{}),
            LoaderErr.InvalidStdImport => std.debug.print("invalid standard library import path\n", .{}),
            LoaderErr.OutOfMemory => return LoaderErr.OutOfMemory,
        }
        std.process.exit(1);
    };

    if (options.ast) {
        var ast_writer: std.Io.Writer.Allocating = .init(alloc);
        defer ast_writer.deinit();
        try ast.print(&ast_writer.writer);

        std.debug.print("ast: \n{s}\n=================\n", .{ast_writer.toArrayList().items});
    }

    var sema_result: ?SemaResult = null;

    if (options.sema) {
        sema_result = sema(alloc, ast) catch |err| {
            switch (err) {
                SemaErr.UndeclaredVar => std.debug.print("Call to undeclared var\n", .{}),
                SemaErr.CallUnknownFunction => std.debug.print("unknowns function\n", .{}),
                SemaErr.UnknownSyscall => std.debug.print("unknown syscall\n", .{}),
                SemaErr.UnknownType => std.debug.print("unknown type\n", .{}),
                SemaErr.DuplicateType => std.debug.print("duplicate type\n", .{}),
                SemaErr.DuplicateField => std.debug.print("duplicate field\n", .{}),
                SemaErr.UnknownField => std.debug.print("unknown field\n", .{}),
                SemaErr.MissingField => std.debug.print("missing field\n", .{}),
                SemaErr.NotAStruct => std.debug.print("not a struct\n", .{}),
                SemaErr.NotAnArray => std.debug.print("not an array\n", .{}),
                SemaErr.NotAPointer => std.debug.print("not a pointer\n", .{}),
                SemaErr.InvalidSlice => std.debug.print("invalid slice\n", .{}),
                SemaErr.ArrayLengthMismatch => std.debug.print("array length mismatch\n", .{}),
                SemaErr.IndexOutOfBounds => std.debug.print("index out of bounds\n", .{}),
                SemaErr.RecursiveStruct => std.debug.print("recursive struct\n", .{}),
                SemaErr.TypeMismatch => std.debug.print("type mismatch\n", .{}),
                SemaErr.BreakOutsideLoop => std.debug.print("break outside loop\n", .{}),
                SemaErr.ContinueOutsideLoop => std.debug.print("continue outside loop\n", .{}),
                SemaErr.InvalidAssignmentTarget => std.debug.print("invalid assignment target\n", .{}),
                SemaErr.InvalidAddressOfTarget => std.debug.print("invalid address-of target\n", .{}),
                SemaErr.AssignToImmutable => std.debug.print("cannot assign to immutable variable\n", .{}),
                SemaErr.ArgumentCountMismatch => std.debug.print("argument count mismatch\n", .{}),
                SemaErr.DuplicateFunction => std.debug.print("duplicate function\n", .{}),
                SemaErr.TypeArgCountMismatch => std.debug.print("generic type argument count mismatch\n", .{}),
                SemaErr.TypeInferenceFailed => std.debug.print("failed to infer generic type argument\n", .{}),
                SemaErr.OutOfMemory => return SemaErr.OutOfMemory,
            }
            std.process.exit(1);
        };
    }

    var assembly: std.Io.Writer.Allocating = .init(alloc);

    if (options.gen) {
        try gen(alloc, &assembly.writer, ast, sema_result.?);

        const program_text = assembly.toArrayList().items;
        std.debug.print("generated program: \n==========\n{s}\n", .{program_text});
        const BUILD_DIR = "build";
        const output_path = BUILD_DIR ++ "/output.s";
        current_dir.createDir(io, BUILD_DIR, .default_dir) catch |err| switch (err) {
            error.PathAlreadyExists => {},
            else => return err,
        };
        try current_dir.writeFile(io, .{
            .data = program_text,
            .sub_path = output_path,
            .flags = .{ .truncate = true },
        });

        var as_child = try std.process.spawn(
            io,
            .{ .argv = &.{ "as", output_path, "-o", BUILD_DIR ++ "/output.o" } },
        );
        _ = try as_child.wait(io);
        var ld_child = try std.process.spawn(
            io,
            .{ .argv = &.{ "ld", BUILD_DIR ++ "/output.o", "-o", BUILD_DIR ++ "/output" } },
        );
        _ = try ld_child.wait(io);
    }

    var w: std.Io.Writer.Allocating = .init(alloc);
    try ast.print(&w.writer);
}

fn parse_args(args: []const []const u8, options: *Options) void {
    var has_file_path = false;
    for (args, 0..) |arg, i| {
        if (i == 0) continue;

        if (std.mem.eql(u8, arg, "--sema")) {
            options.sema = true;
        } else if (std.mem.eql(u8, arg, "--gen")) {
            options.gen = true;
            // if --gen provided, do also the sema
            options.sema = true;
        } else if (std.mem.eql(u8, arg, "--ast")) {
            options.ast = true;
        } else if (std.mem.startsWith(u8, arg, "--")) {
            std.debug.print("unknowns arg: {s}\n", .{arg});
            std.process.exit(1);
        } else {
            if (has_file_path) {
                std.debug.print("provided file_path 2 times\n", .{});
                std.process.exit(1);
            }
            has_file_path = true;
            options.file_path = arg;
        }
    }

    if (!has_file_path) {
        std.debug.print("filepath not provided\n", .{});
        std.process.exit(1);
    }
}

test {
    std.testing.refAllDecls(@This());
    std.testing.refAllDecls(ast_pkg);
    std.testing.refAllDecls(lexer_pkg);
    std.testing.refAllDecls(loader_pkg);
    std.testing.refAllDecls(sema_pkg);
    std.testing.refAllDecls(codegen_pkg);
}
