const std = @import("std");

const ast_pkg = @import("ast.zig");
const types_pkg = @import("type.zig");
const errors_pkg = @import("errors.zig");
const lexer_pkg = @import("lexer.zig");
const parser_pkg = @import("parser.zig");

const Allocator = std.mem.Allocator;

const Lexer = lexer_pkg.Lexer;
const Ast = ast_pkg.Ast;
const FnDecl = ast_pkg.FnDecl;
const StructDecl = ast_pkg.StructDecl;
const Arg = ast_pkg.Arg;
const FnInfoDecl = ast_pkg.FnSignDecl;
const Expr = ast_pkg.Expr;
const TypeExpr = ast_pkg.TypeExpr;
const BlockStmt = ast_pkg.BlockStmt;
const Type = types_pkg.Type;
const TypeId = types_pkg.TypeId;
const StructField = types_pkg.StructField;

const parse = parser_pkg.parse;
const print_error_line = errors_pkg.print_error_line;

pub const I32_TYPE_ID: TypeId = 0;
pub const U8_TYPE_ID: TypeId = 1;
pub const BOOL_TYPE_ID: TypeId = 2;

pub const SemaErr = error{
    OutOfMemory,
    CallUnknownFunction,
    UndeclaredVar,
    UnknownType,
    DuplicateType,
    DuplicateField,
    UnknownField,
    MissingField,
    NotAStruct,
    RecursiveStruct,
    TypeMismatch,
};

pub const SemaResult = struct {
    types: std.ArrayList(Type),
    fn_names: std.ArrayList(FnInfoDecl),

    pub fn init() SemaResult {
        return .{
            .types = .empty,
            .fn_names = .empty,
        };
    }

    pub fn lookup_type_by_name(self: SemaResult, name: []const u8) ?TypeId {
        for (self.types.items, 0..) |type_info, index| {
            if (std.mem.eql(u8, type_info.name, name)) return index;
        }
        return null;
    }

    pub fn resolve_type_expr(self: SemaResult, type_expr: TypeExpr) ?TypeId {
        return switch (type_expr.as) {
            .named => |name| self.lookup_type_by_name(name),
        };
    }

    pub fn get_type(self: SemaResult, id: TypeId) Type {
        return self.types.items[id];
    }
};

const VarInfo = struct {
    name: []const u8,
    type_id: TypeId,
};

const VisitState = enum {
    unvisited,
    visiting,
    resolved,
};

const PendingStruct = struct {
    type_id: TypeId,
    decl: StructDecl,
};

pub fn sema(
    alloc: Allocator,
    ast: *const Ast,
) SemaErr!SemaResult {
    var result = SemaResult.init();

    try register_common_types(alloc, &result.types);
    try register_common_fns(alloc, &result.fn_names);

    var pending_structs: std.ArrayList(PendingStruct) = .empty;
    defer pending_structs.deinit(alloc);

    // Pass 1: register struct names and function signatures
    for (ast.decls.items) |decl| {
        switch (decl) {
            .struct_decl => |struct_decl| {
                if (result.lookup_type_by_name(struct_decl.name) != null) {
                    print_error_line(
                        "duplicate type declaration: {s}",
                        .{struct_decl.name},
                        struct_decl.file_path,
                        struct_decl.file_content,
                        struct_decl.cursor,
                    );
                    return SemaErr.DuplicateType;
                }
                const type_id = result.types.items.len;
                try result.types.append(alloc, .{
                    .name = struct_decl.name,
                    .size = 0,
                    .alignment = 1,
                    .kind = .{ .struct_ = .{
                        .name = struct_decl.name,
                        .fields = .empty,
                    } },
                });
                try pending_structs.append(alloc, .{
                    .type_id = type_id,
                    .decl = struct_decl,
                });
            },
            .fn_decl => |fn_decl| {
                try result.fn_names.append(alloc, fn_decl.fn_sign);
            },
        }
    }

    // Pass 2: resolve struct fields and compute layouts
    const states = try alloc.alloc(VisitState, pending_structs.items.len);
    defer alloc.free(states);
    @memset(states, .unvisited);

    for (0..pending_structs.items.len) |i| {
        try resolve_struct(alloc, i, pending_structs.items, states, &result);
    }

    // Pass 3: validate function signatures and bodies
    for (ast.decls.items) |decl| {
        switch (decl) {
            .struct_decl => {},
            .fn_decl => |fn_decl| try sema_fn_decl(alloc, fn_decl, &result),
        }
    }

    return result;
}

fn find_pending_struct(pending: []const PendingStruct, type_id: TypeId) ?usize {
    for (pending, 0..) |pending_struct, index| {
        if (pending_struct.type_id == type_id) return index;
    }
    return null;
}

fn resolve_struct(
    alloc: Allocator,
    index: usize,
    pending: []const PendingStruct,
    states: []VisitState,
    result: *SemaResult,
) SemaErr!void {
    switch (states[index]) {
        .resolved => return,
        .visiting => {
            const decl = pending[index].decl;
            print_error_line(
                "recursive struct type: {s}",
                .{decl.name},
                decl.file_path,
                decl.file_content,
                decl.cursor,
            );
            return SemaErr.RecursiveStruct;
        },
        .unvisited => {},
    }

    states[index] = .visiting;

    const entry = pending[index];
    var fields: std.ArrayList(StructField) = .empty;
    var current_offset: usize = 0;
    var max_alignment: usize = 1;

    for (entry.decl.fields.items) |field_decl| {
        for (fields.items) |existing| {
            if (std.mem.eql(u8, existing.name, field_decl.name)) {
                print_error_line(
                    "duplicate field '{s}' in struct '{s}'",
                    .{ field_decl.name, entry.decl.name },
                    field_decl.file_path,
                    field_decl.file_content,
                    field_decl.cursor,
                );
                return SemaErr.DuplicateField;
            }
        }

        const field_type_id = result.resolve_type_expr(field_decl.type_) orelse {
            print_error_line(
                "unknown type: {s}",
                .{field_decl.type_.as.named},
                field_decl.type_.file_path,
                field_decl.type_.file_content,
                field_decl.type_.cursor,
            );
            return SemaErr.UnknownType;
        };

        if (find_pending_struct(pending, field_type_id)) |dependency_index| {
            try resolve_struct(alloc, dependency_index, pending, states, result);
        }

        const field_type = result.get_type(field_type_id);
        const aligned_offset = std.mem.alignForward(usize, current_offset, field_type.alignment);
        max_alignment = @max(max_alignment, field_type.alignment);
        current_offset = aligned_offset + field_type.size;

        try fields.append(alloc, .{
            .name = field_decl.name,
            .type_id = field_type_id,
            .offset = aligned_offset,
        });
    }

    const total_size = std.mem.alignForward(usize, current_offset, max_alignment);
    result.types.items[entry.type_id] = .{
        .name = entry.decl.name,
        .size = total_size,
        .alignment = max_alignment,
        .kind = .{ .struct_ = .{
            .name = entry.decl.name,
            .fields = fields,
        } },
    };

    states[index] = .resolved;
}

fn sema_fn_decl(
    alloc: Allocator,
    fn_decl: FnDecl,
    result: *const SemaResult,
) SemaErr!void {
    var decl_vars: std.ArrayList(VarInfo) = .empty;
    defer decl_vars.deinit(alloc);

    for (fn_decl.fn_sign.args.items) |arg| {
        const arg_type_id = result.resolve_type_expr(arg.type_) orelse {
            print_error_line(
                "unknown type: {s}",
                .{arg.type_.as.named},
                arg.type_.file_path,
                arg.type_.file_content,
                arg.type_.cursor,
            );
            return SemaErr.UnknownType;
        };
        try decl_vars.append(alloc, .{
            .name = arg.name,
            .type_id = arg_type_id,
        });
    }

    if (fn_decl.fn_sign.return_type) |return_type| {
        if (result.resolve_type_expr(return_type) == null) {
            print_error_line(
                "unknown return type: {s}",
                .{return_type.as.named},
                return_type.file_path,
                return_type.file_content,
                return_type.cursor,
            );
            return SemaErr.UnknownType;
        }
    }

    try sema_block(alloc, fn_decl.body, &decl_vars, result);
}

fn sema_block(
    alloc: Allocator,
    block: BlockStmt,
    decl_vars: *std.ArrayList(VarInfo),
    result: *const SemaResult,
) SemaErr!void {
    const length = decl_vars.items.len;
    defer decl_vars.items.len = length;

    for (block.stmts.items) |stmt| {
        switch (stmt) {
            .declare_and_assign => |assign| {
                const declared_type_id = result.resolve_type_expr(assign.type_) orelse {
                    print_error_line(
                        "unknown type: {s}",
                        .{assign.type_.as.named},
                        assign.type_.file_path,
                        assign.type_.file_content,
                        assign.type_.cursor,
                    );
                    return SemaErr.UnknownType;
                };

                const rhs_type_id = try sema_expr(alloc, assign.value, decl_vars, result);
                if (!is_assignable(declared_type_id, rhs_type_id, assign.value, result)) {
                    print_error_line(
                        "type mismatch in declaration of '{s}' (expected {s})",
                        .{ assign.var_, result.get_type(declared_type_id).name },
                        assign.value.file_path,
                        assign.value.file_content,
                        assign.value.cursor,
                    );
                    return SemaErr.TypeMismatch;
                }

                try decl_vars.append(alloc, .{
                    .name = assign.var_,
                    .type_id = declared_type_id,
                });
            },
            .assign => unreachable,
            .no_assign => |no_assign| {
                _ = try sema_expr(alloc, no_assign.rvalue, decl_vars, result);
            },
            .if_ => |if_| {
                try check_condition_expr(alloc, if_.if_eval, decl_vars, result);
                try sema_block(alloc, if_.if_body, decl_vars, result);

                for (if_.elseif_evals.items, if_.elseif_thens.items) |eval, then_block| {
                    try check_condition_expr(alloc, eval, decl_vars, result);
                    try sema_block(alloc, then_block, decl_vars, result);
                }

                if (if_.else_then) |else_block| {
                    try sema_block(alloc, else_block, decl_vars, result);
                }
            },
        }
    }
}

fn check_condition_expr(
    alloc: Allocator,
    expr: Expr,
    decl_vars: *std.ArrayList(VarInfo),
    result: *const SemaResult,
) SemaErr!void {
    const condition_type_id = try sema_expr(alloc, expr, decl_vars, result);
    if (condition_type_id) |type_id| {
        if (result.get_type(type_id).kind == .struct_) {
            print_error_line(
                "cannot use struct type '{s}' as condition",
                .{result.get_type(type_id).name},
                expr.file_path,
                expr.file_content,
                expr.cursor,
            );
            return SemaErr.TypeMismatch;
        }
    }
}

fn is_assignable(
    target_type_id: TypeId,
    value_type_id: ?TypeId,
    value_expr: Expr,
    result: *const SemaResult,
) bool {
    const target_type = result.get_type(target_type_id);
    if (value_expr.as == .arith) {
        return switch (target_type.kind) {
            .primitive => |primitive| primitive == .i32 or primitive == .u8,
            .struct_ => false,
        };
    }
    if (value_type_id) |resolved_value_type_id| {
        return resolved_value_type_id == target_type_id;
    }
    return true;
}

fn sema_expr(
    alloc: Allocator,
    expr: Expr,
    decl_vars: *std.ArrayList(VarInfo),
    result: *const SemaResult,
) SemaErr!?TypeId {
    switch (expr.as) {
        .fn_call => |fn_call| {
            const fn_sign = find_fn(result.fn_names.items, fn_call.name) orelse {
                print_error_line(
                    "call to undefined function: {s}",
                    .{fn_call.name},
                    expr.file_path,
                    expr.file_content,
                    expr.cursor,
                );
                return SemaErr.CallUnknownFunction;
            };
            for (fn_call.args.items) |arg| {
                _ = try sema_expr(alloc, arg, decl_vars, result);
            }
            if (fn_sign.return_type) |return_type| {
                return result.resolve_type_expr(return_type);
            }
            return null;
        },
        .var_ => |var_| {
            const var_info = lookup_var(decl_vars.items, var_) orelse {
                print_error_line(
                    "use of undeclared var: {s}",
                    .{var_},
                    expr.file_path,
                    expr.file_content,
                    expr.cursor,
                );
                return SemaErr.UndeclaredVar;
            };
            return var_info.type_id;
        },
        .arith => return I32_TYPE_ID,
        .bool_ => return BOOL_TYPE_ID,
        .str => return null,
        .struct_init => |struct_init| {
            const type_id = result.lookup_type_by_name(struct_init.type_name) orelse {
                print_error_line(
                    "unknown struct type: {s}",
                    .{struct_init.type_name},
                    expr.file_path,
                    expr.file_content,
                    expr.cursor,
                );
                return SemaErr.UnknownType;
            };
            const type_info = result.get_type(type_id);
            const struct_type = switch (type_info.kind) {
                .struct_ => |struct_info| struct_info,
                else => {
                    print_error_line(
                        "type '{s}' is not a struct",
                        .{struct_init.type_name},
                        expr.file_path,
                        expr.file_content,
                        expr.cursor,
                    );
                    return SemaErr.NotAStruct;
                },
            };

            const seen = try alloc.alloc(bool, struct_type.fields.items.len);
            defer alloc.free(seen);
            @memset(seen, false);

            for (struct_init.fields.items) |field_init| {
                var found_index: ?usize = null;
                for (struct_type.fields.items, 0..) |struct_field, index| {
                    if (std.mem.eql(u8, struct_field.name, field_init.name)) {
                        found_index = index;
                        break;
                    }
                }
                const field_index = found_index orelse {
                    print_error_line(
                        "unknown field '{s}' on struct '{s}'",
                        .{ field_init.name, struct_init.type_name },
                        field_init.file_path,
                        field_init.file_content,
                        field_init.cursor,
                    );
                    return SemaErr.UnknownField;
                };
                if (seen[field_index]) {
                    print_error_line(
                        "duplicate field '{s}' in initialization of '{s}'",
                        .{ field_init.name, struct_init.type_name },
                        field_init.file_path,
                        field_init.file_content,
                        field_init.cursor,
                    );
                    return SemaErr.DuplicateField;
                }
                seen[field_index] = true;

                const value_type_id = try sema_expr(alloc, field_init.value, decl_vars, result);
                const expected_type_id = struct_type.fields.items[field_index].type_id;
                if (!is_assignable(expected_type_id, value_type_id, field_init.value, result)) {
                    print_error_line(
                        "type mismatch for field '{s}' of struct '{s}' (expected {s})",
                        .{ field_init.name, struct_init.type_name, result.get_type(expected_type_id).name },
                        field_init.value.file_path,
                        field_init.value.file_content,
                        field_init.value.cursor,
                    );
                    return SemaErr.TypeMismatch;
                }
            }

            for (struct_type.fields.items, 0..) |struct_field, index| {
                if (!seen[index]) {
                    print_error_line(
                        "missing field '{s}' in initialization of struct '{s}'",
                        .{ struct_field.name, struct_init.type_name },
                        expr.file_path,
                        expr.file_content,
                        expr.cursor,
                    );
                    return SemaErr.MissingField;
                }
            }

            return type_id;
        },
        .field_access => |field_access| {
            const object_type_id = (try sema_expr(alloc, field_access.object.*, decl_vars, result)) orelse {
                print_error_line(
                    "cannot access field '{s}' on non-struct value",
                    .{field_access.field},
                    expr.file_path,
                    expr.file_content,
                    expr.cursor,
                );
                return SemaErr.NotAStruct;
            };
            const object_type = result.get_type(object_type_id);
            const struct_type = switch (object_type.kind) {
                .struct_ => |struct_info| struct_info,
                else => {
                    print_error_line(
                        "cannot access field '{s}' on non-struct type '{s}'",
                        .{ field_access.field, object_type.name },
                        expr.file_path,
                        expr.file_content,
                        expr.cursor,
                    );
                    return SemaErr.NotAStruct;
                },
            };
            const field = struct_type.get_field(field_access.field) orelse {
                print_error_line(
                    "struct '{s}' has no field '{s}'",
                    .{ object_type.name, field_access.field },
                    expr.file_path,
                    expr.file_content,
                    expr.cursor,
                );
                return SemaErr.UnknownField;
            };
            return field.type_id;
        },
    }
}

fn register_common_types(alloc: Allocator, types: *std.ArrayList(Type)) !void {
    try types.append(alloc, .{
        .name = "i32",
        .size = 4,
        .alignment = 4,
        .kind = .{ .primitive = .i32 },
    });
    try types.append(alloc, .{
        .name = "u8",
        .size = 1,
        .alignment = 1,
        .kind = .{ .primitive = .u8 },
    });
    try types.append(alloc, .{
        .name = "bool",
        .size = 1,
        .alignment = 1,
        .kind = .{ .primitive = .bool },
    });
}

fn register_common_fns(alloc: Allocator, fn_names: *std.ArrayList(FnInfoDecl)) !void {
    var args: std.ArrayList(Arg) = .empty;
    try args.append(alloc, .{ .name = "c", .type_ = TypeExpr.create_builtin("u8") });

    try fn_names.append(alloc, .{
        .name = "put_char",
        .args = args,
        .return_type = null,
    });
}

fn find_fn(args: []FnInfoDecl, needle: []const u8) ?FnInfoDecl {
    for (args) |arg| {
        if (std.mem.eql(u8, arg.name, needle)) return arg;
    }
    return null;
}

fn lookup_var(vars: []const VarInfo, needle: []const u8) ?VarInfo {
    var i: usize = vars.len;
    while (i > 0) {
        i -= 1;
        if (std.mem.eql(u8, vars[i].name, needle)) return vars[i];
    }
    return null;
}

fn test_run_sema(alloc: Allocator, source: []const u8) SemaErr!SemaResult {
    var l = Lexer.init(source, "test.sub");
    const ast = try parse(&l, alloc);
    return sema(alloc, &ast);
}

test "sema struct layout alignment and forward reference" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const result = try test_run_sema(alloc,
        \\struct Outer {
        \\    tag: u8,
        \\    inner: Inner,
        \\}
        \\struct Inner {
        \\    a: u8,
        \\    b: i32,
        \\    c: bool,
        \\}
        \\fn main() {}
    );

    const inner_id = result.lookup_type_by_name("Inner").?;
    const inner = result.get_type(inner_id);
    try std.testing.expectEqual(@as(usize, 4), inner.alignment);
    try std.testing.expectEqual(@as(usize, 12), inner.size);
    try std.testing.expectEqual(@as(usize, 0), inner.kind.struct_.get_field("a").?.offset);
    try std.testing.expectEqual(@as(usize, 4), inner.kind.struct_.get_field("b").?.offset);
    try std.testing.expectEqual(@as(usize, 8), inner.kind.struct_.get_field("c").?.offset);

    const outer_id = result.lookup_type_by_name("Outer").?;
    const outer = result.get_type(outer_id);
    try std.testing.expectEqual(@as(usize, 4), outer.alignment);
    try std.testing.expectEqual(@as(usize, 16), outer.size);
    try std.testing.expectEqual(@as(usize, 0), outer.kind.struct_.get_field("tag").?.offset);
    try std.testing.expectEqual(@as(usize, 4), outer.kind.struct_.get_field("inner").?.offset);
}

test "sema rejects invalid struct definitions and uses" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    try std.testing.expectError(SemaErr.RecursiveStruct, test_run_sema(alloc,
        \\struct A { b: B }
        \\struct B { a: A }
        \\fn main() {}
    ));

    try std.testing.expectError(SemaErr.DuplicateType, test_run_sema(alloc,
        \\struct Foo { x: i32 }
        \\struct Foo { y: u8 }
        \\fn main() {}
    ));

    try std.testing.expectError(SemaErr.DuplicateField, test_run_sema(alloc,
        \\struct Foo { x: i32, x: u8 }
        \\fn main() {}
    ));

    try std.testing.expectError(SemaErr.UnknownType, test_run_sema(alloc,
        \\fn main() {
        \\    var x: DoesNotExist = 1;
        \\}
    ));

    try std.testing.expectError(SemaErr.MissingField, test_run_sema(alloc,
        \\struct Point { x: i32, y: i32 }
        \\fn main() {
        \\    var p: Point = @Point{ .x = 1 };
        \\}
    ));

    try std.testing.expectError(SemaErr.UnknownField, test_run_sema(alloc,
        \\struct Point { x: i32 }
        \\fn main() {
        \\    var p: Point = @Point{ .x = 1 };
        \\    put_char(p.z);
        \\}
    ));

    try std.testing.expectError(SemaErr.NotAStruct, test_run_sema(alloc,
        \\fn main() {
        \\    var x: i32 = 1;
        \\    put_char(x.foo);
        \\}
    ));

    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\struct A { x: i32 }
        \\struct B { x: i32 }
        \\fn main() {
        \\    var a: A = @B{ .x = 1 };
        \\}
    ));

    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\struct A { x: i32 }
        \\fn main() {
        \\    var a: A = @A{ .x = 1 };
        \\    if a {
        \\        put_char(65);
        \\    }
        \\}
    ));
}
