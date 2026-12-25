const std = @import("std");

const lexer_pkg = @import("lexer.zig");
const parser_pkg = @import("parser.zig");
const ast_pkg = @import("ast.zig");
const errors_pkg = @import("errors.zig");

const Allocator = std.mem.Allocator;
const Lexer = lexer_pkg.Lexer;
const Ast = ast_pkg.Ast;
const ProgramDecl = ast_pkg.ProgramDecl;
const ImportDecl = ast_pkg.ImportDecl;

const parse = parser_pkg.parse;
const print_error_line = errors_pkg.print_error_line;

pub const MAX_SOURCE_FILE_SIZE: usize = 1024 * 1024;
pub const STD_DIRECTORY: []const u8 = "std";

pub const LoaderErr = error{
    OutOfMemory,
    ImportFileNotFound,
    ImportReadFailed,
    AbsoluteImportNotAllowed,
    InvalidStdImport,
};

pub fn load_program(alloc: Allocator, io: std.Io, root_file_path: []const u8) LoaderErr!Ast {
    var loaded_files: std.ArrayList([]const u8) = .empty;
    defer loaded_files.deinit(alloc);

    var merged_decls: std.ArrayList(ProgramDecl) = .empty;

    const normalized_root = try std.fs.path.resolve(alloc, &.{root_file_path});
    try load_file_recursive(alloc, io, normalized_root, null, &loaded_files, &merged_decls);

    return Ast.create(merged_decls);
}

fn is_file_already_loaded(loaded_files: []const []const u8, candidate_path: []const u8) bool {
    for (loaded_files) |loaded_path| {
        if (std.mem.eql(u8, loaded_path, candidate_path)) return true;
    }
    return false;
}

fn resolve_import_path(
    alloc: Allocator,
    base_directory: []const u8,
    import_decl: ImportDecl,
) LoaderErr![]const u8 {
    if (std.mem.startsWith(u8, import_decl.path, "@")) {
        const std_relative_path = import_decl.path[1..];
        if (std_relative_path.len == 0) {
            print_error_line(
                "empty standard library import path",
                .{},
                import_decl.file_path,
                import_decl.file_content,
                import_decl.cursor,
            );
            return LoaderErr.InvalidStdImport;
        }
        if (std.fs.path.isAbsolute(std_relative_path)) {
            print_error_line(
                "absolute import paths are not allowed: '{s}'",
                .{import_decl.path},
                import_decl.file_path,
                import_decl.file_content,
                import_decl.cursor,
            );
            return LoaderErr.AbsoluteImportNotAllowed;
        }
        const resolved_std = try std.fs.path.resolve(alloc, &.{ STD_DIRECTORY, std_relative_path });
        const std_prefix = STD_DIRECTORY ++ "/";
        if (!std.mem.startsWith(u8, resolved_std, std_prefix)) {
            print_error_line(
                "standard library import path escapes std directory: '{s}'",
                .{import_decl.path},
                import_decl.file_path,
                import_decl.file_content,
                import_decl.cursor,
            );
            return LoaderErr.InvalidStdImport;
        }
        return resolved_std;
    }

    if (std.fs.path.isAbsolute(import_decl.path)) {
        print_error_line(
            "absolute import paths are not allowed: '{s}'",
            .{import_decl.path},
            import_decl.file_path,
            import_decl.file_content,
            import_decl.cursor,
        );
        return LoaderErr.AbsoluteImportNotAllowed;
    }

    return try std.fs.path.resolve(alloc, &.{ base_directory, import_decl.path });
}

fn load_file_recursive(
    alloc: Allocator,
    io: std.Io,
    file_path: []const u8,
    origin_import: ?ImportDecl,
    loaded_files: *std.ArrayList([]const u8),
    merged_decls: *std.ArrayList(ProgramDecl),
) LoaderErr!void {
    if (is_file_already_loaded(loaded_files.items, file_path)) {
        return;
    }
    try loaded_files.append(alloc, file_path);

    const current_dir = std.Io.Dir.cwd();
    const content = current_dir.readFileAlloc(
        io,
        file_path,
        alloc,
        .limited(MAX_SOURCE_FILE_SIZE),
    ) catch |err| {
        if (origin_import) |import_decl| {
            print_error_line(
                "failed to import file '{s}' (resolved to '{s}')",
                .{ import_decl.path, file_path },
                import_decl.file_path,
                import_decl.file_content,
                import_decl.cursor,
            );
        }
        return switch (err) {
            error.FileNotFound => LoaderErr.ImportFileNotFound,
            else => LoaderErr.ImportReadFailed,
        };
    };

    var lexer = Lexer.init(content, file_path);
    const file_ast = try parse(&lexer, alloc);

    const base_directory = std.fs.path.dirname(file_path) orelse ".";

    for (file_ast.decls.items) |decl| {
        switch (decl) {
            .import_decl => |import_decl| {
                const resolved_target = try resolve_import_path(alloc, base_directory, import_decl);
                try load_file_recursive(
                    alloc,
                    io,
                    resolved_target,
                    import_decl,
                    loaded_files,
                    merged_decls,
                );
            },
            .struct_decl, .fn_decl => {
                try merged_decls.append(alloc, decl);
            },
        }
    }
}

test "loader resolves relative, diamond, and circular imports without duplicates" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const ast = try load_program(alloc, std.testing.io, "examples/imports/main.sub");

    var struct_count: usize = 0;
    var fn_count: usize = 0;
    for (ast.decls.items) |decl| {
        switch (decl) {
            .import_decl => try std.testing.expect(false),
            .struct_decl => struct_count += 1,
            .fn_decl => fn_count += 1,
        }
    }
    try std.testing.expectEqual(@as(usize, 1), struct_count);
    try std.testing.expect(fn_count >= 4);
}

test "loader reports ImportFileNotFound on missing file" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    try std.testing.expectError(
        LoaderErr.ImportFileNotFound,
        load_program(alloc, std.testing.io, "examples/imports/does_not_exist.sub"),
    );
}

test "loader resolves @std imports and rejects absolute or escaping import paths" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const resolved_std = try resolve_import_path(alloc, "examples", .{
        .path = "@std.sub",
        .cursor = .empty,
        .file_path = "test.sub",
        .file_content = "",
    });
    try std.testing.expectEqualStrings("std/std.sub", resolved_std);

    try std.testing.expectError(LoaderErr.AbsoluteImportNotAllowed, resolve_import_path(alloc, "examples", .{
        .path = "/etc/passwd",
        .cursor = .empty,
        .file_path = "test.sub",
        .file_content = "",
    }));

    try std.testing.expectError(LoaderErr.AbsoluteImportNotAllowed, resolve_import_path(alloc, "examples", .{
        .path = "@/etc/passwd",
        .cursor = .empty,
        .file_path = "test.sub",
        .file_content = "",
    }));

    try std.testing.expectError(LoaderErr.InvalidStdImport, resolve_import_path(alloc, "examples", .{
        .path = "@../examples/helloworld.sub",
        .cursor = .empty,
        .file_path = "test.sub",
        .file_content = "",
    }));

    try std.testing.expectError(LoaderErr.InvalidStdImport, resolve_import_path(alloc, "examples", .{
        .path = "@",
        .cursor = .empty,
        .file_path = "test.sub",
        .file_content = "",
    }));
}
