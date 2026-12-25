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
const FnSignature = ast_pkg.FnSignature;
const SourceLocation = ast_pkg.SourceLocation;
const Expr = ast_pkg.Expr;
const TypeExpr = ast_pkg.TypeExpr;
const BlockStmt = ast_pkg.BlockStmt;
const Stmt = ast_pkg.Stmt;
const Arg = ast_pkg.Arg;
const ElseIfBranch = ast_pkg.ElseIfBranch;
const StructFieldInit = ast_pkg.StructFieldInit;
const StructInitExpr = ast_pkg.StructInitExpr;
const Type = types_pkg.Type;
const TypeId = types_pkg.TypeId;
const StructField = types_pkg.StructField;

const parse = parser_pkg.parse;
const print_error_line = errors_pkg.print_error_line;

pub const I32_TYPE_ID: TypeId = 0;
pub const U8_TYPE_ID: TypeId = 1;
pub const BOOL_TYPE_ID: TypeId = 2;
pub const I64_TYPE_ID: TypeId = 3;
pub const U64_TYPE_ID: TypeId = 4;
pub const I8_TYPE_ID: TypeId = 5;
pub const U16_TYPE_ID: TypeId = 6;
pub const I16_TYPE_ID: TypeId = 7;
pub const U32_TYPE_ID: TypeId = 8;
pub const F32_TYPE_ID: TypeId = 9;
pub const F64_TYPE_ID: TypeId = 10;

pub const SyscallType = enum {
    i32,
    i64,
    u64,
    u8_ptr,
};

pub const SyscallSpec = struct {
    name: []const u8,
    number: u64,
    param_types: []const SyscallType,
    return_type: ?SyscallType,
};

pub const SYSCALL_SPECS = [_]SyscallSpec{
    .{
        .name = "read",
        .number = 0,
        .param_types = &.{ .i32, .u8_ptr, .u64 },
        .return_type = .i64,
    },
    .{
        .name = "write",
        .number = 1,
        .param_types = &.{ .i32, .u8_ptr, .u64 },
        .return_type = .i64,
    },
    .{
        .name = "open",
        .number = 2,
        .param_types = &.{ .u8_ptr, .i32, .i32 },
        .return_type = .i32,
    },
    .{
        .name = "close",
        .number = 3,
        .param_types = &.{.i32},
        .return_type = .i32,
    },
    .{
        .name = "mmap",
        .number = 9,
        .param_types = &.{ .u64, .u64, .i32, .i32, .i32, .i64 },
        .return_type = .u8_ptr,
    },
    .{
        .name = "munmap",
        .number = 11,
        .param_types = &.{ .u8_ptr, .u64 },
        .return_type = .i32,
    },
    .{
        .name = "exit",
        .number = 60,
        .param_types = &.{.i32},
        .return_type = null,
    },
};

pub fn lookup_syscall(name: []const u8) ?SyscallSpec {
    for (SYSCALL_SPECS) |spec| {
        if (std.mem.eql(u8, spec.name, name)) return spec;
    }
    return null;
}

pub fn lookup_syscall_type(sema_result: SemaResult, syscall_type: SyscallType) TypeId {
    return switch (syscall_type) {
        .i32 => I32_TYPE_ID,
        .i64 => I64_TYPE_ID,
        .u64 => U64_TYPE_ID,
        .u8_ptr => sema_result.lookup_pointer_type(U8_TYPE_ID) orelse
            std.debug.panic("*u8 type not registered in sema", .{}),
    };
}

fn resolve_syscall_type(result: *SemaResult, alloc: Allocator, syscall_type: SyscallType) SemaErr!TypeId {
    return switch (syscall_type) {
        .i32 => I32_TYPE_ID,
        .i64 => I64_TYPE_ID,
        .u64 => U64_TYPE_ID,
        .u8_ptr => try result.intern_pointer_type(alloc, U8_TYPE_ID),
    };
}

pub const SemaErr = error{
    OutOfMemory,
    CallUnknownFunction,
    UnknownSyscall,
    UndeclaredVar,
    UnknownType,
    DuplicateType,
    DuplicateField,
    UnknownField,
    MissingField,
    NotAStruct,
    NotAnArray,
    NotAPointer,
    InvalidSlice,
    ArrayLengthMismatch,
    IndexOutOfBounds,
    RecursiveStruct,
    TypeMismatch,
    BreakOutsideLoop,
    ContinueOutsideLoop,
    InvalidAssignmentTarget,
    InvalidAddressOfTarget,
    AssignToImmutable,
    ArgumentCountMismatch,
    DuplicateFunction,
    TypeArgCountMismatch,
    TypeInferenceFailed,
};

pub const GenericTypeTemplate = struct {
    decl: StructDecl,
    location: SourceLocation,
};

pub const GenericFnTemplate = struct {
    decl: FnDecl,
    location: SourceLocation,
};

pub const TypeInstantiation = struct {
    template_name: []const u8,
    type_arg_ids: []const TypeId,
    type_id: TypeId,
    state: VisitState,
};

pub const FnInstantiation = struct {
    template_name: []const u8,
    type_arg_ids: []const TypeId,
    mangled_name: []const u8,
};

pub const ResolvedFnCall = struct {
    enclosing_fn_name: []const u8,
    location: SourceLocation,
    target_name: []const u8,
};

pub const SemaResult = struct {
    types: std.ArrayList(Type),
    fn_names: std.ArrayList(FnSignature),
    generic_types: std.ArrayList(GenericTypeTemplate),
    generic_fns: std.ArrayList(GenericFnTemplate),
    type_instantiations: std.ArrayList(TypeInstantiation),
    fn_instantiations: std.ArrayList(FnInstantiation),
    monomorphized_fns: std.ArrayList(FnDecl),
    resolved_fn_calls: std.ArrayList(ResolvedFnCall),

    pub fn init() SemaResult {
        return .{
            .types = .empty,
            .fn_names = .empty,
            .generic_types = .empty,
            .generic_fns = .empty,
            .type_instantiations = .empty,
            .fn_instantiations = .empty,
            .monomorphized_fns = .empty,
            .resolved_fn_calls = .empty,
        };
    }

    pub fn lookup_generic_type(self: SemaResult, name: []const u8) ?GenericTypeTemplate {
        for (self.generic_types.items) |template| {
            if (std.mem.eql(u8, template.decl.name, name)) return template;
        }
        return null;
    }

    pub fn lookup_generic_fn(self: SemaResult, name: []const u8) ?GenericFnTemplate {
        for (self.generic_fns.items) |template| {
            if (std.mem.eql(u8, template.decl.signature.name, name)) return template;
        }
        return null;
    }

    pub fn lookup_type_instantiation_index(
        self: SemaResult,
        template_name: []const u8,
        type_arg_ids: []const TypeId,
    ) ?usize {
        for (self.type_instantiations.items, 0..) |instantiation, index| {
            if (std.mem.eql(u8, instantiation.template_name, template_name) and
                std.mem.eql(TypeId, instantiation.type_arg_ids, type_arg_ids))
            {
                return index;
            }
        }
        return null;
    }

    pub fn lookup_type_instantiation_by_type_id(self: SemaResult, type_id: TypeId) ?TypeInstantiation {
        for (self.type_instantiations.items) |instantiation| {
            if (instantiation.type_id == type_id) return instantiation;
        }
        return null;
    }

    pub fn lookup_fn_instantiation(
        self: SemaResult,
        template_name: []const u8,
        type_arg_ids: []const TypeId,
    ) ?[]const u8 {
        for (self.fn_instantiations.items) |instantiation| {
            if (std.mem.eql(u8, instantiation.template_name, template_name) and
                std.mem.eql(TypeId, instantiation.type_arg_ids, type_arg_ids))
            {
                return instantiation.mangled_name;
            }
        }
        return null;
    }

    pub fn record_resolved_fn_call(
        self: *SemaResult,
        alloc: Allocator,
        enclosing_fn_name: []const u8,
        location: SourceLocation,
        target_name: []const u8,
    ) SemaErr!void {
        for (self.resolved_fn_calls.items) |*entry| {
            if (std.mem.eql(u8, entry.enclosing_fn_name, enclosing_fn_name) and
                entry.location.cursor.pos == location.cursor.pos and
                std.mem.eql(u8, entry.location.file_path, location.file_path))
            {
                entry.target_name = target_name;
                return;
            }
        }
        try self.resolved_fn_calls.append(alloc, .{
            .enclosing_fn_name = enclosing_fn_name,
            .location = location,
            .target_name = target_name,
        });
    }

    pub fn resolve_fn_call_name(
        self: SemaResult,
        enclosing_fn_name: []const u8,
        location: SourceLocation,
        fallback_name: []const u8,
    ) []const u8 {
        for (self.resolved_fn_calls.items) |entry| {
            if (std.mem.eql(u8, entry.enclosing_fn_name, enclosing_fn_name) and
                entry.location.cursor.pos == location.cursor.pos and
                std.mem.eql(u8, entry.location.file_path, location.file_path))
            {
                return entry.target_name;
            }
        }
        return fallback_name;
    }

    pub fn lookup_generic_type_id(self: SemaResult, name: []const u8, type_args: []const TypeExpr) ?TypeId {
        var arg_ids_buffer: [32]TypeId = undefined;
        if (type_args.len > arg_ids_buffer.len) return null;
        for (type_args, 0..) |type_arg, index| {
            arg_ids_buffer[index] = self.resolve_type_expr(type_arg) orelse return null;
        }
        const instantiation_index = self.lookup_type_instantiation_index(
            name,
            arg_ids_buffer[0..type_args.len],
        ) orelse return null;
        return self.type_instantiations.items[instantiation_index].type_id;
    }

    pub fn resolve_struct_init_type_id(self: SemaResult, struct_init: StructInitExpr) ?TypeId {
        if (struct_init.type_args.items.len == 0) {
            return self.lookup_type_by_name(struct_init.type_name);
        }
        return self.lookup_generic_type_id(struct_init.type_name, struct_init.type_args.items);
    }

    pub fn lookup_type_by_name(self: SemaResult, name: []const u8) ?TypeId {
        for (self.types.items, 0..) |type_info, index| {
            if (std.mem.eql(u8, type_info.name, name)) return index;
        }
        return null;
    }

    pub fn lookup_array_type(self: SemaResult, element_type_id: TypeId, length: usize) ?TypeId {
        for (self.types.items, 0..) |type_info, index| {
            switch (type_info.kind) {
                .array => |array_type| {
                    if (array_type.element_type_id == element_type_id and array_type.length == length) {
                        return index;
                    }
                },
                else => {},
            }
        }
        return null;
    }

    pub fn lookup_slice_type(self: SemaResult, element_type_id: TypeId) ?TypeId {
        for (self.types.items, 0..) |type_info, index| {
            switch (type_info.kind) {
                .slice => |slice_type| {
                    if (slice_type.element_type_id == element_type_id) {
                        return index;
                    }
                },
                else => {},
            }
        }
        return null;
    }

    pub fn intern_slice_type(self: *SemaResult, alloc: Allocator, element_type_id: TypeId) SemaErr!TypeId {
        _ = try self.intern_pointer_type(alloc, element_type_id);
        if (self.lookup_slice_type(element_type_id)) |existing_id| {
            return existing_id;
        }
        const element_type = self.get_type(element_type_id);
        const slice_name = try std.fmt.allocPrint(alloc, "[]{s}", .{element_type.name});
        const type_id = self.types.items.len;
        try self.types.append(alloc, .{
            .name = slice_name,
            .size = 16,
            .alignment = 8,
            .kind = .{ .slice = .{
                .element_type_id = element_type_id,
            } },
        });
        return type_id;
    }

    pub fn lookup_pointer_type(self: SemaResult, pointee_type_id: TypeId) ?TypeId {
        for (self.types.items, 0..) |type_info, index| {
            switch (type_info.kind) {
                .pointer => |pointer_type| {
                    if (pointer_type.pointee_type_id == pointee_type_id) {
                        return index;
                    }
                },
                else => {},
            }
        }
        return null;
    }

    pub fn intern_pointer_type(self: *SemaResult, alloc: Allocator, pointee_type_id: TypeId) SemaErr!TypeId {
        if (self.lookup_pointer_type(pointee_type_id)) |existing_id| {
            return existing_id;
        }
        const pointee_type = self.get_type(pointee_type_id);
        const pointer_name = try std.fmt.allocPrint(alloc, "*{s}", .{pointee_type.name});
        const type_id = self.types.items.len;
        try self.types.append(alloc, .{
            .name = pointer_name,
            .size = 8,
            .alignment = 8,
            .kind = .{ .pointer = .{
                .pointee_type_id = pointee_type_id,
            } },
        });
        return type_id;
    }

    pub fn resolve_type_expr(self: SemaResult, type_expr: TypeExpr) ?TypeId {
        return switch (type_expr.kind) {
            .named => |name| self.lookup_type_by_name(name),
            .array => |array_type| {
                const element_type_id = self.resolve_type_expr(array_type.element_type.*) orelse return null;
                return self.lookup_array_type(element_type_id, array_type.length);
            },
            .slice => |slice_type| {
                const element_type_id = self.resolve_type_expr(slice_type.element_type.*) orelse return null;
                return self.lookup_slice_type(element_type_id);
            },
            .pointer => |pointer_type| {
                const pointee_type_id = self.resolve_type_expr(pointer_type.pointee_type.*) orelse return null;
                return self.lookup_pointer_type(pointee_type_id);
            },
            .generic_instance => |generic_type| self.lookup_generic_type_id(
                generic_type.name,
                generic_type.type_args.items,
            ),
        };
    }

    pub fn resolve_or_create_type(self: *SemaResult, alloc: Allocator, type_expr: TypeExpr) SemaErr!TypeId {
        return self.resolve_or_create_type_inner(alloc, type_expr, true);
    }

    pub fn resolve_or_create_type_inner(
        self: *SemaResult,
        alloc: Allocator,
        type_expr: TypeExpr,
        resolve_type_bodies: bool,
    ) SemaErr!TypeId {
        switch (type_expr.kind) {
            .named => |name| {
                if (self.lookup_type_by_name(name)) |existing_id| {
                    return existing_id;
                }
                if (self.lookup_generic_type(name) != null) {
                    print_error_line("generic type '{s}' requires type arguments", .{name}, type_expr.location);
                    return SemaErr.TypeArgCountMismatch;
                }
                print_error_line("unknown type: {s}", .{name}, type_expr.location);
                return SemaErr.UnknownType;
            },
            .array => |array_type| {
                const element_type_id = try self.resolve_or_create_type_inner(
                    alloc,
                    array_type.element_type.*,
                    resolve_type_bodies,
                );
                if (self.lookup_array_type(element_type_id, array_type.length)) |existing_id| {
                    return existing_id;
                }
                const element_type = self.get_type(element_type_id);
                const array_name = try std.fmt.allocPrint(alloc, "[{}]{s}", .{ array_type.length, element_type.name });
                const type_id = self.types.items.len;
                try self.types.append(alloc, .{
                    .name = array_name,
                    .size = element_type.size * array_type.length,
                    .alignment = element_type.alignment,
                    .kind = .{ .array = .{
                        .element_type_id = element_type_id,
                        .length = array_type.length,
                    } },
                });
                return type_id;
            },
            .slice => |slice_type| {
                const element_type_id = try self.resolve_or_create_type_inner(
                    alloc,
                    slice_type.element_type.*,
                    false,
                );
                return self.intern_slice_type(alloc, element_type_id);
            },
            .pointer => |pointer_type| {
                const pointee_type_id = try self.resolve_or_create_type_inner(
                    alloc,
                    pointer_type.pointee_type.*,
                    false,
                );
                return self.intern_pointer_type(alloc, pointee_type_id);
            },
            .generic_instance => |generic_type| {
                return instantiate_generic_type(
                    alloc,
                    self,
                    generic_type.name,
                    generic_type.type_args.items,
                    type_expr.location,
                    resolve_type_bodies,
                );
            },
        }
    }

    pub fn get_type(self: SemaResult, id: TypeId) Type {
        return self.types.items[id];
    }

    pub fn lookup_fn_by_name(self: SemaResult, name: []const u8) ?FnSignature {
        for (self.fn_names.items) |signature| {
            if (std.mem.eql(u8, signature.name, name)) return signature;
        }
        return null;
    }
};

const VarInfo = struct {
    name: []const u8,
    type_id: TypeId,
    is_mutable: bool,
};

const VisitState = enum {
    unvisited,
    visiting,
    resolved,
};

const PendingStruct = struct {
    type_id: TypeId,
    decl: StructDecl,
    location: SourceLocation,
};

pub fn sema(
    alloc: Allocator,
    ast: Ast,
) SemaErr!SemaResult {
    var result = SemaResult.init();

    try register_common_types(alloc, &result.types);

    var pending_structs: std.ArrayList(PendingStruct) = .empty;
    defer pending_structs.deinit(alloc);

    // Pass 1: register struct names, generic templates, and function signatures
    for (ast.decls.items) |decl| {
        switch (decl.kind) {
            .import_decl => {},
            .struct_decl => |struct_decl| {
                if (result.lookup_type_by_name(struct_decl.name) != null or
                    result.lookup_generic_type(struct_decl.name) != null)
                {
                    print_error_line("duplicate type declaration: {s}", .{struct_decl.name}, decl.location);
                    return SemaErr.DuplicateType;
                }
                if (struct_decl.type_params.items.len > 0) {
                    try validate_unique_type_params(struct_decl.type_params.items, decl.location);
                    try result.generic_types.append(alloc, .{
                        .decl = struct_decl,
                        .location = decl.location,
                    });
                } else {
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
                        .location = decl.location,
                    });
                }
            },
            .fn_decl => |fn_decl| {
                if (result.lookup_fn_by_name(fn_decl.signature.name) != null or
                    result.lookup_generic_fn(fn_decl.signature.name) != null)
                {
                    print_error_line(
                        "duplicate function declaration: {s}",
                        .{fn_decl.signature.name},
                        fn_decl.signature.location,
                    );
                    return SemaErr.DuplicateFunction;
                }
                if (fn_decl.signature.type_params.items.len > 0) {
                    try validate_unique_type_params(fn_decl.signature.type_params.items, fn_decl.signature.location);
                    try result.generic_fns.append(alloc, .{
                        .decl = fn_decl,
                        .location = decl.location,
                    });
                } else {
                    try result.fn_names.append(alloc, fn_decl.signature);
                }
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
    try finish_all_type_instantiations(alloc, &result);

    // Pass 3: validate non-generic function signatures and bodies (monomorphizing generics on demand)
    for (ast.decls.items) |decl| {
        switch (decl.kind) {
            .import_decl, .struct_decl => {},
            .fn_decl => |fn_decl| {
                if (fn_decl.signature.type_params.items.len == 0) {
                    try sema_fn_decl(alloc, fn_decl, &result);
                }
            },
        }
    }

    try finish_all_type_instantiations(alloc, &result);

    return result;
}

fn validate_unique_type_params(type_params: []const []const u8, location: SourceLocation) SemaErr!void {
    for (type_params, 0..) |param_name, index| {
        for (type_params[0..index]) |previous_name| {
            if (std.mem.eql(u8, param_name, previous_name)) {
                print_error_line("duplicate generic type parameter: '{s}'", .{param_name}, location);
                return SemaErr.DuplicateType;
            }
        }
    }
}

fn mangle_type_name(alloc: Allocator, result: *const SemaResult, type_id: TypeId) SemaErr![]const u8 {
    const type_info = result.get_type(type_id);
    return switch (type_info.kind) {
        .primitive => |primitive_kind| switch (primitive_kind) {
            .i8 => "i8",
            .u8 => "u8",
            .i16 => "i16",
            .u16 => "u16",
            .i32 => "i32",
            .u32 => "u32",
            .i64 => "i64",
            .u64 => "u64",
            .f32 => "f32",
            .f64 => "f64",
            .bool => "bool",
        },
        .struct_ => |struct_info| struct_info.name,
        .pointer => |pointer_type| try std.fmt.allocPrint(
            alloc,
            "ptr_{s}",
            .{try mangle_type_name(alloc, result, pointer_type.pointee_type_id)},
        ),
        .slice => |slice_type| try std.fmt.allocPrint(
            alloc,
            "slice_{s}",
            .{try mangle_type_name(alloc, result, slice_type.element_type_id)},
        ),
        .array => |array_type| try std.fmt.allocPrint(
            alloc,
            "arr{}_{s}",
            .{ array_type.length, try mangle_type_name(alloc, result, array_type.element_type_id) },
        ),
    };
}

fn mangle_generic_name(
    alloc: Allocator,
    result: *const SemaResult,
    base_name: []const u8,
    type_arg_ids: []const TypeId,
) SemaErr![]const u8 {
    var buffer: std.ArrayList(u8) = .empty;
    try buffer.appendSlice(alloc, base_name);
    try buffer.appendSlice(alloc, "__L_");
    for (type_arg_ids, 0..) |arg_type_id, index| {
        if (index > 0) {
            try buffer.appendSlice(alloc, "__");
        }
        const mangled_arg = try mangle_type_name(alloc, result, arg_type_id);
        try buffer.appendSlice(alloc, mangled_arg);
    }
    try buffer.appendSlice(alloc, "_R");
    return buffer.items;
}

const TypeSubstitution = struct {
    param_name: []const u8,
    replacement: TypeExpr,
};

fn type_id_to_type_expr(
    alloc: Allocator,
    result: *const SemaResult,
    type_id: TypeId,
    location: SourceLocation,
) SemaErr!TypeExpr {
    const type_info = result.get_type(type_id);
    return switch (type_info.kind) {
        .primitive, .struct_ => TypeExpr.create_named(type_info.name, location),
        .pointer => |pointer_type| {
            const pointee = try alloc.create(TypeExpr);
            pointee.* = try type_id_to_type_expr(alloc, result, pointer_type.pointee_type_id, location);
            return TypeExpr.create_pointer(pointee, location);
        },
        .slice => |slice_type| {
            const element = try alloc.create(TypeExpr);
            element.* = try type_id_to_type_expr(alloc, result, slice_type.element_type_id, location);
            return TypeExpr.create_slice(element, location);
        },
        .array => |array_type| {
            const element = try alloc.create(TypeExpr);
            element.* = try type_id_to_type_expr(alloc, result, array_type.element_type_id, location);
            return TypeExpr.create_array(element, array_type.length, location);
        },
    };
}

fn substitute_type_expr(
    alloc: Allocator,
    type_expr: TypeExpr,
    substitutions: []const TypeSubstitution,
) SemaErr!TypeExpr {
    return switch (type_expr.kind) {
        .named => |name| {
            for (substitutions) |substitution| {
                if (std.mem.eql(u8, substitution.param_name, name)) {
                    return substitution.replacement;
                }
            }
            return type_expr;
        },
        .pointer => |pointer_type| {
            const pointee = try alloc.create(TypeExpr);
            pointee.* = try substitute_type_expr(alloc, pointer_type.pointee_type.*, substitutions);
            return TypeExpr.create_pointer(pointee, type_expr.location);
        },
        .slice => |slice_type| {
            const element = try alloc.create(TypeExpr);
            element.* = try substitute_type_expr(alloc, slice_type.element_type.*, substitutions);
            return TypeExpr.create_slice(element, type_expr.location);
        },
        .array => |array_type| {
            const element = try alloc.create(TypeExpr);
            element.* = try substitute_type_expr(alloc, array_type.element_type.*, substitutions);
            return TypeExpr.create_array(element, array_type.length, type_expr.location);
        },
        .generic_instance => |generic_type| {
            var new_type_args: std.ArrayList(TypeExpr) = .empty;
            for (generic_type.type_args.items) |type_arg| {
                try new_type_args.append(alloc, try substitute_type_expr(alloc, type_arg, substitutions));
            }
            return TypeExpr.create_generic(generic_type.name, new_type_args, type_expr.location);
        },
    };
}

fn clone_expr(
    alloc: Allocator,
    expr: Expr,
    substitutions: []const TypeSubstitution,
) SemaErr!Expr {
    return switch (expr.kind) {
        .int_literal, .float_literal, .bool_literal, .string_literal, .c_string_literal, .identifier => expr,
        .unary => |unary| {
            const operand = try alloc.create(Expr);
            operand.* = try clone_expr(alloc, unary.operand.*, substitutions);
            return Expr.create_unary(unary.operator, operand, expr.location);
        },
        .binary => |binary| {
            const left = try alloc.create(Expr);
            left.* = try clone_expr(alloc, binary.left.*, substitutions);
            const right = try alloc.create(Expr);
            right.* = try clone_expr(alloc, binary.right.*, substitutions);
            return Expr.create_binary(binary.operator, left, right, expr.location);
        },
        .fn_call => |fn_call| {
            var new_type_args: std.ArrayList(TypeExpr) = .empty;
            for (fn_call.type_args.items) |type_arg| {
                try new_type_args.append(alloc, try substitute_type_expr(alloc, type_arg, substitutions));
            }
            var new_args: std.ArrayList(Expr) = .empty;
            for (fn_call.args.items) |arg_expr| {
                try new_args.append(alloc, try clone_expr(alloc, arg_expr, substitutions));
            }
            return Expr.create_fn_call(fn_call.name, new_type_args, new_args, expr.location);
        },
        .syscall => |syscall_expr| {
            var new_args: std.ArrayList(Expr) = .empty;
            for (syscall_expr.args.items) |arg_expr| {
                try new_args.append(alloc, try clone_expr(alloc, arg_expr, substitutions));
            }
            return Expr.create_syscall(syscall_expr.name, new_args, expr.location);
        },
        .struct_init => |struct_init| {
            var new_type_args: std.ArrayList(TypeExpr) = .empty;
            for (struct_init.type_args.items) |type_arg| {
                try new_type_args.append(alloc, try substitute_type_expr(alloc, type_arg, substitutions));
            }
            var new_fields: std.ArrayList(StructFieldInit) = .empty;
            for (struct_init.fields.items) |field_init| {
                try new_fields.append(alloc, .{
                    .name = field_init.name,
                    .value = try clone_expr(alloc, field_init.value, substitutions),
                    .location = field_init.location,
                });
            }
            return Expr.create_struct_init(struct_init.type_name, new_type_args, new_fields, expr.location);
        },
        .field_access => |field_access| {
            const object = try alloc.create(Expr);
            object.* = try clone_expr(alloc, field_access.object.*, substitutions);
            return Expr.create_field_access(object, field_access.field, expr.location);
        },
        .array_init => |array_init| {
            var new_elements: std.ArrayList(Expr) = .empty;
            for (array_init.elements.items) |element| {
                try new_elements.append(alloc, try clone_expr(alloc, element, substitutions));
            }
            return Expr.create_array_init(new_elements, expr.location);
        },
        .index_access => |index_access| {
            const object = try alloc.create(Expr);
            object.* = try clone_expr(alloc, index_access.object.*, substitutions);
            const index_expr = try alloc.create(Expr);
            index_expr.* = try clone_expr(alloc, index_access.index.*, substitutions);
            return Expr.create_index_access(object, index_expr, expr.location);
        },
        .slice_expr => |slice_expr| {
            const object = try alloc.create(Expr);
            object.* = try clone_expr(alloc, slice_expr.object.*, substitutions);
            const start = try alloc.create(Expr);
            start.* = try clone_expr(alloc, slice_expr.start.*, substitutions);
            const end = try alloc.create(Expr);
            end.* = try clone_expr(alloc, slice_expr.end.*, substitutions);
            return Expr.create_slice_expr(object, start, end, expr.location);
        },
        .cast => |cast_expr| {
            const operand = try alloc.create(Expr);
            operand.* = try clone_expr(alloc, cast_expr.operand.*, substitutions);
            const target_type = try substitute_type_expr(alloc, cast_expr.target_type, substitutions);
            return Expr.create_cast(target_type, operand, expr.location);
        },
        .size_of => |size_of_expr| {
            const target_type = try substitute_type_expr(alloc, size_of_expr.target_type, substitutions);
            return Expr.create_size_of(target_type, expr.location);
        },
        .address_of => |address_of| {
            const operand = try alloc.create(Expr);
            operand.* = try clone_expr(alloc, address_of.operand.*, substitutions);
            return Expr.create_address_of(operand, expr.location);
        },
        .deref => |deref| {
            const operand = try alloc.create(Expr);
            operand.* = try clone_expr(alloc, deref.operand.*, substitutions);
            return Expr.create_deref(operand, expr.location);
        },
    };
}

fn clone_stmt(
    alloc: Allocator,
    stmt: Stmt,
    substitutions: []const TypeSubstitution,
) SemaErr!Stmt {
    return switch (stmt.kind) {
        .var_decl => |var_decl| {
            const new_type = try substitute_type_expr(alloc, var_decl.type_, substitutions);
            const new_value: ?Expr = if (var_decl.value) |value_expr|
                try clone_expr(alloc, value_expr, substitutions)
            else
                null;
            return Stmt.create_var_decl(var_decl.name, new_type, new_value, stmt.location);
        },
        .assign => |assign| {
            const new_lvalue = try clone_expr(alloc, assign.lvalue, substitutions);
            const new_rvalue = try clone_expr(alloc, assign.rvalue, substitutions);
            return Stmt.create_assign(new_lvalue, new_rvalue, stmt.location);
        },
        .expr_stmt => |expr| Stmt.create_expr(try clone_expr(alloc, expr, substitutions), stmt.location),
        .if_ => |if_stmt| {
            const new_condition = try clone_expr(alloc, if_stmt.condition, substitutions);
            const new_then_body = try clone_block_stmt(alloc, if_stmt.then_body, substitutions);
            var new_branches: std.ArrayList(ElseIfBranch) = .empty;
            for (if_stmt.else_if_branches.items) |branch| {
                try new_branches.append(alloc, .{
                    .condition = try clone_expr(alloc, branch.condition, substitutions),
                    .body = try clone_block_stmt(alloc, branch.body, substitutions),
                });
            }
            const new_else_body: ?BlockStmt = if (if_stmt.else_body) |else_body|
                try clone_block_stmt(alloc, else_body, substitutions)
            else
                null;
            return Stmt.create_if(new_condition, new_then_body, new_branches, new_else_body, stmt.location);
        },
        .while_ => |while_stmt| {
            const new_condition = try clone_expr(alloc, while_stmt.condition, substitutions);
            const new_body = try clone_block_stmt(alloc, while_stmt.body, substitutions);
            return Stmt.create_while(new_condition, new_body, stmt.location);
        },
        .break_ => Stmt.create_break(stmt.location),
        .continue_ => Stmt.create_continue(stmt.location),
        .return_ => |maybe_value| {
            const new_value: ?Expr = if (maybe_value) |value_expr|
                try clone_expr(alloc, value_expr, substitutions)
            else
                null;
            return Stmt.create_return(new_value, stmt.location);
        },
    };
}

fn clone_block_stmt(
    alloc: Allocator,
    block: BlockStmt,
    substitutions: []const TypeSubstitution,
) SemaErr!BlockStmt {
    var new_stmts: std.ArrayList(Stmt) = .empty;
    for (block.stmts.items) |stmt| {
        try new_stmts.append(alloc, try clone_stmt(alloc, stmt, substitutions));
    }
    return .{ .stmts = new_stmts };
}

fn clone_fn_decl(
    alloc: Allocator,
    template_decl: FnDecl,
    mangled_name: []const u8,
    substitutions: []const TypeSubstitution,
) SemaErr!FnDecl {
    var new_args: std.ArrayList(Arg) = .empty;
    for (template_decl.signature.args.items) |arg| {
        try new_args.append(alloc, .{
            .name = arg.name,
            .type_ = try substitute_type_expr(alloc, arg.type_, substitutions),
        });
    }
    const new_return_type: ?TypeExpr = if (template_decl.signature.return_type) |return_type|
        try substitute_type_expr(alloc, return_type, substitutions)
    else
        null;
    const new_body = try clone_block_stmt(alloc, template_decl.body, substitutions);
    return .{
        .signature = .{
            .name = mangled_name,
            .type_params = .empty,
            .args = new_args,
            .return_type = new_return_type,
            .location = template_decl.signature.location,
        },
        .body = new_body,
    };
}

fn instantiate_generic_type(
    alloc: Allocator,
    result: *SemaResult,
    name: []const u8,
    type_args: []const TypeExpr,
    location: SourceLocation,
    resolve_body: bool,
) SemaErr!TypeId {
    const template = result.lookup_generic_type(name) orelse {
        if (result.lookup_type_by_name(name) != null) {
            print_error_line("type '{s}' is not generic", .{name}, location);
            return SemaErr.TypeArgCountMismatch;
        }
        print_error_line("unknown generic type: {s}", .{name}, location);
        return SemaErr.UnknownType;
    };

    if (type_args.len != template.decl.type_params.items.len) {
        print_error_line(
            "generic type '{s}' expects {} type arguments, found {}",
            .{ name, template.decl.type_params.items.len, type_args.len },
            location,
        );
        return SemaErr.TypeArgCountMismatch;
    }

    const arg_type_ids = try alloc.alloc(TypeId, type_args.len);
    for (type_args, 0..) |type_arg, index| {
        arg_type_ids[index] = try result.resolve_or_create_type_inner(alloc, type_arg, resolve_body);
    }

    if (result.lookup_type_instantiation_index(name, arg_type_ids)) |existing_index| {
        const existing = result.type_instantiations.items[existing_index];
        if (resolve_body) {
            try finish_type_instantiation(alloc, result, existing_index);
        }
        return existing.type_id;
    }

    const mangled_name = try mangle_generic_name(alloc, result, name, arg_type_ids);
    const type_id = result.types.items.len;
    try result.types.append(alloc, .{
        .name = mangled_name,
        .size = 0,
        .alignment = 1,
        .kind = .{ .struct_ = .{
            .name = mangled_name,
            .fields = .empty,
        } },
    });

    const instantiation_index = result.type_instantiations.items.len;
    try result.type_instantiations.append(alloc, .{
        .template_name = name,
        .type_arg_ids = arg_type_ids,
        .type_id = type_id,
        .state = .unvisited,
    });

    if (resolve_body) {
        try finish_type_instantiation(alloc, result, instantiation_index);
    }

    return type_id;
}

fn finish_type_instantiation(
    alloc: Allocator,
    result: *SemaResult,
    instantiation_index: usize,
) SemaErr!void {
    const entry = result.type_instantiations.items[instantiation_index];
    switch (entry.state) {
        .resolved => return,
        .visiting => {
            const template = result.lookup_generic_type(entry.template_name).?;
            print_error_line("recursive struct type: {s}", .{result.get_type(entry.type_id).name}, template.location);
            return SemaErr.RecursiveStruct;
        },
        .unvisited => {},
    }

    result.type_instantiations.items[instantiation_index].state = .visiting;

    const template = result.lookup_generic_type(entry.template_name).?;
    const substitutions = try alloc.alloc(TypeSubstitution, template.decl.type_params.items.len);
    for (template.decl.type_params.items, entry.type_arg_ids, 0..) |param_name, arg_type_id, index| {
        substitutions[index] = .{
            .param_name = param_name,
            .replacement = try type_id_to_type_expr(alloc, result, arg_type_id, template.location),
        };
    }

    var fields: std.ArrayList(StructField) = .empty;
    var current_offset: usize = 0;
    var max_alignment: usize = 1;

    for (template.decl.fields.items) |field_decl| {
        for (fields.items) |existing| {
            if (std.mem.eql(u8, existing.name, field_decl.name)) {
                print_error_line(
                    "duplicate field '{s}' in struct '{s}'",
                    .{ field_decl.name, template.decl.name },
                    field_decl.location,
                );
                return SemaErr.DuplicateField;
            }
        }

        const substituted_field_type = try substitute_type_expr(alloc, field_decl.type_, substitutions);
        const field_type_id = try result.resolve_or_create_type_inner(alloc, substituted_field_type, true);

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

    const mangled_name = result.get_type(entry.type_id).name;
    const total_size = std.mem.alignForward(usize, current_offset, max_alignment);
    result.types.items[entry.type_id] = .{
        .name = mangled_name,
        .size = total_size,
        .alignment = max_alignment,
        .kind = .{ .struct_ = .{
            .name = mangled_name,
            .fields = fields,
        } },
    };

    result.type_instantiations.items[instantiation_index].state = .resolved;
}

fn finish_all_type_instantiations(alloc: Allocator, result: *SemaResult) SemaErr!void {
    var index: usize = 0;
    while (index < result.type_instantiations.items.len) : (index += 1) {
        if (result.type_instantiations.items[index].state == .unvisited) {
            try finish_type_instantiation(alloc, result, index);
        }
    }
}

fn instantiate_generic_fn(
    alloc: Allocator,
    result: *SemaResult,
    template: GenericFnTemplate,
    type_arg_ids: []const TypeId,
) SemaErr![]const u8 {
    if (result.lookup_fn_instantiation(template.decl.signature.name, type_arg_ids)) |existing_name| {
        return existing_name;
    }

    const mangled_name = try mangle_generic_name(alloc, result, template.decl.signature.name, type_arg_ids);
    const substitutions = try alloc.alloc(TypeSubstitution, template.decl.signature.type_params.items.len);
    for (template.decl.signature.type_params.items, type_arg_ids, 0..) |param_name, arg_type_id, index| {
        substitutions[index] = .{
            .param_name = param_name,
            .replacement = try type_id_to_type_expr(alloc, result, arg_type_id, template.location),
        };
    }

    const specialized_fn = try clone_fn_decl(alloc, template.decl, mangled_name, substitutions);

    // Register signature and instantiation before checking body so recursive generic calls hit cache
    try result.fn_instantiations.append(alloc, .{
        .template_name = template.decl.signature.name,
        .type_arg_ids = type_arg_ids,
        .mangled_name = mangled_name,
    });
    try result.fn_names.append(alloc, specialized_fn.signature);

    try sema_fn_decl(alloc, specialized_fn, result);
    try result.monomorphized_fns.append(alloc, specialized_fn);

    return mangled_name;
}

fn match_type_expr_for_inference(
    param_type: TypeExpr,
    arg_type_id: TypeId,
    type_params: []const []const u8,
    inferred: []?TypeId,
    result: *const SemaResult,
    location: SourceLocation,
) SemaErr!void {
    switch (param_type.kind) {
        .named => |name| {
            for (type_params, 0..) |param_name, index| {
                if (std.mem.eql(u8, param_name, name)) {
                    if (inferred[index]) |existing_type_id| {
                        if (existing_type_id != arg_type_id) {
                            print_error_line(
                                "conflicting inferred types for generic parameter '{s}': '{s}' vs '{s}'",
                                .{
                                    param_name,
                                    result.get_type(existing_type_id).name,
                                    result.get_type(arg_type_id).name,
                                },
                                location,
                            );
                            return SemaErr.TypeMismatch;
                        }
                    } else {
                        inferred[index] = arg_type_id;
                    }
                    return;
                }
            }
        },
        .pointer => |pointer_type| {
            const arg_type = result.get_type(arg_type_id);
            if (arg_type.kind == .pointer) {
                try match_type_expr_for_inference(
                    pointer_type.pointee_type.*,
                    arg_type.kind.pointer.pointee_type_id,
                    type_params,
                    inferred,
                    result,
                    location,
                );
            }
        },
        .slice => |slice_type| {
            const arg_type = result.get_type(arg_type_id);
            if (arg_type.kind == .slice) {
                try match_type_expr_for_inference(
                    slice_type.element_type.*,
                    arg_type.kind.slice.element_type_id,
                    type_params,
                    inferred,
                    result,
                    location,
                );
            } else if (arg_type.kind == .array) {
                try match_type_expr_for_inference(
                    slice_type.element_type.*,
                    arg_type.kind.array.element_type_id,
                    type_params,
                    inferred,
                    result,
                    location,
                );
            }
        },
        .array => |array_type| {
            const arg_type = result.get_type(arg_type_id);
            if (arg_type.kind == .array and arg_type.kind.array.length == array_type.length) {
                try match_type_expr_for_inference(
                    array_type.element_type.*,
                    arg_type.kind.array.element_type_id,
                    type_params,
                    inferred,
                    result,
                    location,
                );
            }
        },
        .generic_instance => |generic_type| {
            if (result.lookup_type_instantiation_by_type_id(arg_type_id)) |instantiation| {
                if (std.mem.eql(u8, instantiation.template_name, generic_type.name) and
                    instantiation.type_arg_ids.len == generic_type.type_args.items.len)
                {
                    for (generic_type.type_args.items, instantiation.type_arg_ids) |inner_param_type, inner_arg_id| {
                        try match_type_expr_for_inference(
                            inner_param_type,
                            inner_arg_id,
                            type_params,
                            inferred,
                            result,
                            location,
                        );
                    }
                }
            }
        },
    }
}

fn infer_generic_fn_type_args(
    alloc: Allocator,
    template: GenericFnTemplate,
    call_args: []const Expr,
    decl_vars: *std.ArrayList(VarInfo),
    current_fn_name: []const u8,
    result: *SemaResult,
    location: SourceLocation,
) SemaErr![]TypeId {
    const type_params = template.decl.signature.type_params.items;
    const inferred = try alloc.alloc(?TypeId, type_params.len);
    defer alloc.free(inferred);
    @memset(inferred, null);

    const arg_types = try alloc.alloc(?TypeId, call_args.len);
    defer alloc.free(arg_types);

    // Evaluate argument expressions once (resolving any nested generic calls)
    for (call_args, 0..) |arg_expr, index| {
        arg_types[index] = try sema_expr(alloc, arg_expr, decl_vars, current_fn_name, result);
    }

    // Pass 1: infer from concrete typed arguments first (skipping untyped numeric literals)
    for (call_args, template.decl.signature.args.items, arg_types) |arg_expr, parameter, maybe_arg_type_id| {
        if (is_untyped_int(arg_expr) or is_untyped_float(arg_expr)) continue;
        if (maybe_arg_type_id) |arg_type_id| {
            try match_type_expr_for_inference(
                parameter.type_,
                arg_type_id,
                type_params,
                inferred,
                result,
                arg_expr.location,
            );
        } else if (arg_expr.kind == .string_literal) {
            const byte_slice_id = try result.intern_slice_type(alloc, U8_TYPE_ID);
            try match_type_expr_for_inference(
                parameter.type_,
                byte_slice_id,
                type_params,
                inferred,
                result,
                arg_expr.location,
            );
        }
    }

    // Pass 2: fill any still-unbound parameters from untyped numeric literals
    for (call_args, template.decl.signature.args.items, arg_types) |arg_expr, parameter, maybe_arg_type_id| {
        if (!is_untyped_int(arg_expr) and !is_untyped_float(arg_expr)) continue;
        if (maybe_arg_type_id) |arg_type_id| {
            const param_name_opt: ?[]const u8 = if (parameter.type_.kind == .named) parameter.type_.kind.named else null;
            if (param_name_opt) |param_name| {
                for (type_params, 0..) |type_param, param_index| {
                    if (std.mem.eql(u8, type_param, param_name) and inferred[param_index] != null) {
                        break;
                    }
                } else {
                    try match_type_expr_for_inference(
                        parameter.type_,
                        arg_type_id,
                        type_params,
                        inferred,
                        result,
                        arg_expr.location,
                    );
                }
            } else {
                try match_type_expr_for_inference(
                    parameter.type_,
                    arg_type_id,
                    type_params,
                    inferred,
                    result,
                    arg_expr.location,
                );
            }
        }
    }

    const resolved_ids = try alloc.alloc(TypeId, type_params.len);
    for (inferred, 0..) |maybe_type_id, index| {
        resolved_ids[index] = maybe_type_id orelse {
            print_error_line(
                "cannot infer generic type argument '{s}' in call to '{s}'",
                .{ type_params[index], template.decl.signature.name },
                location,
            );
            return SemaErr.TypeInferenceFailed;
        };
    }
    return resolved_ids;
}

fn find_pending_struct(pending: []const PendingStruct, type_id: TypeId) ?usize {
    for (pending, 0..) |pending_struct, index| {
        if (pending_struct.type_id == type_id) return index;
    }
    return null;
}

fn resolve_type_dependencies(
    alloc: Allocator,
    type_expr: TypeExpr,
    pending: []const PendingStruct,
    states: []VisitState,
    result: *SemaResult,
) SemaErr!void {
    switch (type_expr.kind) {
        .named => |name| {
            if (result.lookup_type_by_name(name)) |type_id| {
                if (find_pending_struct(pending, type_id)) |dependency_index| {
                    try resolve_struct(alloc, dependency_index, pending, states, result);
                }
            }
        },
        .array => |array_type| {
            try resolve_type_dependencies(alloc, array_type.element_type.*, pending, states, result);
        },
        .generic_instance => |generic_type| {
            for (generic_type.type_args.items) |type_arg| {
                try resolve_type_dependencies(alloc, type_arg, pending, states, result);
            }
        },
        .slice, .pointer => {},
    }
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
            const entry = pending[index];
            print_error_line("recursive struct type: {s}", .{entry.decl.name}, entry.location);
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
                    field_decl.location,
                );
                return SemaErr.DuplicateField;
            }
        }

        try resolve_type_dependencies(alloc, field_decl.type_, pending, states, result);
        const field_type_id = try result.resolve_or_create_type(alloc, field_decl.type_);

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
    result: *SemaResult,
) SemaErr!void {
    var decl_vars: std.ArrayList(VarInfo) = .empty;
    defer decl_vars.deinit(alloc);

    for (fn_decl.signature.args.items) |arg| {
        const arg_type_id = try result.resolve_or_create_type(alloc, arg.type_);
        try decl_vars.append(alloc, .{
            .name = arg.name,
            .type_id = arg_type_id,
            .is_mutable = false,
        });
    }

    const expected_return_type_id: ?TypeId = if (fn_decl.signature.return_type) |return_type|
        try result.resolve_or_create_type(alloc, return_type)
    else
        null;

    try sema_block(
        alloc,
        fn_decl.body,
        &decl_vars,
        fn_decl.signature.name,
        expected_return_type_id,
        result,
        0,
    );
}

fn sema_block(
    alloc: Allocator,
    block: BlockStmt,
    decl_vars: *std.ArrayList(VarInfo),
    current_fn_name: []const u8,
    expected_return_type_id: ?TypeId,
    result: *SemaResult,
    loop_depth: usize,
) SemaErr!void {
    const length = decl_vars.items.len;
    defer decl_vars.items.len = length;

    for (block.stmts.items) |stmt| {
        switch (stmt.kind) {
            .var_decl => |var_decl| {
                const declared_type_id = try result.resolve_or_create_type(alloc, var_decl.type_);
                if (var_decl.value) |value_expr| {
                    try validate_value_for_type(alloc, declared_type_id, value_expr, decl_vars, current_fn_name, result);
                }

                try decl_vars.append(alloc, .{
                    .name = var_decl.name,
                    .type_id = declared_type_id,
                    .is_mutable = true,
                });
            },
            .assign => |assign| {
                if (!try is_valid_lvalue(alloc, assign.lvalue, decl_vars, current_fn_name, result)) {
                    print_error_line("invalid assignment target", .{}, assign.lvalue.location);
                    return SemaErr.InvalidAssignmentTarget;
                }
                const target_type_id = (try sema_expr(alloc, assign.lvalue, decl_vars, current_fn_name, result)) orelse {
                    print_error_line("invalid assignment target", .{}, assign.lvalue.location);
                    return SemaErr.InvalidAssignmentTarget;
                };
                if (!try is_lvalue_mutable(alloc, assign.lvalue, decl_vars, current_fn_name, result)) {
                    print_error_line("cannot assign to immutable parameter", .{}, assign.lvalue.location);
                    return SemaErr.AssignToImmutable;
                }
                try validate_value_for_type(alloc, target_type_id, assign.rvalue, decl_vars, current_fn_name, result);
            },
            .expr_stmt => |expr| {
                _ = try sema_expr(alloc, expr, decl_vars, current_fn_name, result);
            },
            .if_ => |if_| {
                try check_condition_expr(alloc, if_.condition, decl_vars, current_fn_name, result);
                try sema_block(
                    alloc,
                    if_.then_body,
                    decl_vars,
                    current_fn_name,
                    expected_return_type_id,
                    result,
                    loop_depth,
                );

                for (if_.else_if_branches.items) |branch| {
                    try check_condition_expr(alloc, branch.condition, decl_vars, current_fn_name, result);
                    try sema_block(
                        alloc,
                        branch.body,
                        decl_vars,
                        current_fn_name,
                        expected_return_type_id,
                        result,
                        loop_depth,
                    );
                }

                if (if_.else_body) |else_block| {
                    try sema_block(
                        alloc,
                        else_block,
                        decl_vars,
                        current_fn_name,
                        expected_return_type_id,
                        result,
                        loop_depth,
                    );
                }
            },
            .while_ => |while_stmt| {
                try check_condition_expr(alloc, while_stmt.condition, decl_vars, current_fn_name, result);
                try sema_block(
                    alloc,
                    while_stmt.body,
                    decl_vars,
                    current_fn_name,
                    expected_return_type_id,
                    result,
                    loop_depth + 1,
                );
            },
            .break_ => {
                if (loop_depth == 0) {
                    print_error_line("break statement outside of loop", .{}, stmt.location);
                    return SemaErr.BreakOutsideLoop;
                }
            },
            .continue_ => {
                if (loop_depth == 0) {
                    print_error_line("continue statement outside of loop", .{}, stmt.location);
                    return SemaErr.ContinueOutsideLoop;
                }
            },
            .return_ => |maybe_value| {
                if (expected_return_type_id) |expected_type_id| {
                    if (maybe_value) |value| {
                        try validate_value_for_type(alloc, expected_type_id, value, decl_vars, current_fn_name, result);
                    } else {
                        const expected_type = result.get_type(expected_type_id);
                        print_error_line(
                            "missing return value (expected {s})",
                            .{expected_type.name},
                            stmt.location,
                        );
                        return SemaErr.TypeMismatch;
                    }
                } else {
                    if (maybe_value) |value| {
                        print_error_line("void function cannot return a value", .{}, value.location);
                        return SemaErr.TypeMismatch;
                    }
                }
            },
        }
    }
}

fn validate_value_for_type(
    alloc: Allocator,
    target_type_id: TypeId,
    value_expr: Expr,
    decl_vars: *std.ArrayList(VarInfo),
    current_fn_name: []const u8,
    result: *SemaResult,
) SemaErr!void {
    const target_type = result.get_type(target_type_id);

    switch (value_expr.kind) {
        .array_init => |array_init| {
            switch (target_type.kind) {
                .array => |array_type| {
                    if (array_init.elements.items.len != array_type.length) {
                        print_error_line(
                            "array length mismatch: expected {}, found {}",
                            .{ array_type.length, array_init.elements.items.len },
                            value_expr.location,
                        );
                        return SemaErr.ArrayLengthMismatch;
                    }

                    for (array_init.elements.items) |element| {
                        try validate_value_for_type(alloc, array_type.element_type_id, element, decl_vars, current_fn_name, result);
                    }
                    return;
                },
                .slice => |slice_type| {
                    for (array_init.elements.items) |element| {
                        try validate_value_for_type(alloc, slice_type.element_type_id, element, decl_vars, current_fn_name, result);
                    }
                    return;
                },
                else => {
                    print_error_line(
                        "cannot initialize non-array type '{s}' with array literal",
                        .{target_type.name},
                        value_expr.location,
                    );
                    return SemaErr.TypeMismatch;
                },
            }
        },
        .string_literal => |string_bytes| {
            switch (target_type.kind) {
                .array => |array_type| {
                    if (array_type.element_type_id != U8_TYPE_ID) {
                        print_error_line(
                            "string literal can only initialize u8 array, expected '{s}'",
                            .{target_type.name},
                            value_expr.location,
                        );
                        return SemaErr.TypeMismatch;
                    }
                    if (string_bytes.len != array_type.length) {
                        print_error_line(
                            "string length mismatch: expected {}, found {}",
                            .{ array_type.length, string_bytes.len },
                            value_expr.location,
                        );
                        return SemaErr.ArrayLengthMismatch;
                    }
                },
                .slice => |slice_type| {
                    if (slice_type.element_type_id != U8_TYPE_ID) {
                        print_error_line(
                            "string literal can only initialize []u8 slice, expected '{s}'",
                            .{target_type.name},
                            value_expr.location,
                        );
                        return SemaErr.TypeMismatch;
                    }
                },
                .struct_, .pointer => {
                    print_error_line(
                        "cannot initialize type '{s}' with string literal",
                        .{target_type.name},
                        value_expr.location,
                    );
                    return SemaErr.TypeMismatch;
                },
                .primitive => {},
            }
            return;
        },
        else => {},
    }

    if (is_untyped_float(value_expr)) {
        _ = try sema_expr(alloc, value_expr, decl_vars, current_fn_name, result);
        if (!is_float_type(target_type_id)) {
            print_error_line("type mismatch (expected {s})", .{target_type.name}, value_expr.location);
            return SemaErr.TypeMismatch;
        }
        return;
    }

    if (is_untyped_int(value_expr)) {
        _ = try sema_expr(alloc, value_expr, decl_vars, current_fn_name, result);
        if (!is_integer_type(target_type_id)) {
            print_error_line("type mismatch (expected {s})", .{target_type.name}, value_expr.location);
            return SemaErr.TypeMismatch;
        }
        if (try_eval_constant_int(value_expr)) |constant_value| {
            if (!fits_in_integer_type(constant_value, target_type_id)) {
                print_error_line(
                    "integer literal {} does not fit in type '{s}'",
                    .{ constant_value, target_type.name },
                    value_expr.location,
                );
                return SemaErr.TypeMismatch;
            }
        }
        return;
    }

    const value_type_id = try sema_expr(alloc, value_expr, decl_vars, current_fn_name, result);
    if (target_type.kind == .slice) {
        if (value_type_id) |resolved_value_type_id| {
            const value_type = result.get_type(resolved_value_type_id);
            if (value_type.kind == .array and
                value_type.kind.array.element_type_id == target_type.kind.slice.element_type_id)
            {
                if (try is_valid_lvalue(alloc, value_expr, decl_vars, current_fn_name, result) and
                    !try is_lvalue_mutable(alloc, value_expr, decl_vars, current_fn_name, result))
                {
                    print_error_line(
                        "cannot coerce immutable array parameter to mutable slice",
                        .{},
                        value_expr.location,
                    );
                    return SemaErr.AssignToImmutable;
                }
                return;
            }
        }
    }
    if (!is_assignable(target_type_id, value_type_id, value_expr)) {
        print_error_line("type mismatch (expected {s})", .{target_type.name}, value_expr.location);
        return SemaErr.TypeMismatch;
    }
}

pub fn is_signed_integer_type(type_id: ?TypeId) bool {
    const resolved_type_id = type_id orelse return false;
    return resolved_type_id == I8_TYPE_ID or
        resolved_type_id == I16_TYPE_ID or
        resolved_type_id == I32_TYPE_ID or
        resolved_type_id == I64_TYPE_ID;
}

pub fn is_unsigned_integer_type(type_id: ?TypeId) bool {
    const resolved_type_id = type_id orelse return false;
    return resolved_type_id == U8_TYPE_ID or
        resolved_type_id == U16_TYPE_ID or
        resolved_type_id == U32_TYPE_ID or
        resolved_type_id == U64_TYPE_ID;
}

pub fn is_integer_type(type_id: ?TypeId) bool {
    return is_signed_integer_type(type_id) or is_unsigned_integer_type(type_id);
}

pub fn is_float_type(type_id: ?TypeId) bool {
    const resolved_type_id = type_id orelse return false;
    return resolved_type_id == F32_TYPE_ID or resolved_type_id == F64_TYPE_ID;
}

pub fn integer_bit_width(type_id: TypeId) u8 {
    return switch (type_id) {
        I8_TYPE_ID, U8_TYPE_ID => 8,
        I16_TYPE_ID, U16_TYPE_ID => 16,
        I32_TYPE_ID, U32_TYPE_ID => 32,
        I64_TYPE_ID, U64_TYPE_ID => 64,
        else => std.debug.panic("integer_bit_width called on non-integer type id {}", .{type_id}),
    };
}

pub fn is_untyped_int(expr: Expr) bool {
    return switch (expr.kind) {
        .int_literal => true,
        .unary => |unary| unary.operator == .negate and is_untyped_int(unary.operand.*),
        .binary => |binary| switch (binary.operator) {
            .add, .subtract, .multiply, .divide, .modulo => is_untyped_int(binary.left.*) and is_untyped_int(binary.right.*),
            else => false,
        },
        else => false,
    };
}

pub fn is_untyped_float(expr: Expr) bool {
    return switch (expr.kind) {
        .float_literal => true,
        .unary => |unary| unary.operator == .negate and is_untyped_float(unary.operand.*),
        .binary => |binary| switch (binary.operator) {
            .add, .subtract, .multiply, .divide => is_untyped_float(binary.left.*) and is_untyped_float(binary.right.*),
            else => false,
        },
        else => false,
    };
}

fn fits_in_integer_type(value: i128, type_id: TypeId) bool {
    return switch (type_id) {
        I8_TYPE_ID => value >= std.math.minInt(i8) and value <= std.math.maxInt(i8),
        U8_TYPE_ID => value >= 0 and value <= std.math.maxInt(u8),
        I16_TYPE_ID => value >= std.math.minInt(i16) and value <= std.math.maxInt(i16),
        U16_TYPE_ID => value >= 0 and value <= std.math.maxInt(u16),
        I32_TYPE_ID => value >= std.math.minInt(i32) and value <= std.math.maxInt(i32),
        U32_TYPE_ID => value >= 0 and value <= std.math.maxInt(u32),
        I64_TYPE_ID => value >= std.math.minInt(i64) and value <= std.math.maxInt(i64),
        U64_TYPE_ID => value >= 0 and value <= std.math.maxInt(u64),
        else => false,
    };
}

fn resolve_strict_integer_pair(
    left_expr: Expr,
    left_type_id: ?TypeId,
    right_expr: Expr,
    right_type_id: ?TypeId,
    operator_expr: Expr,
    result: *const SemaResult,
) SemaErr!TypeId {
    const left_untyped = is_untyped_int(left_expr);
    const right_untyped = is_untyped_int(right_expr);

    if (left_untyped and right_untyped) {
        if (left_type_id == U64_TYPE_ID or right_type_id == U64_TYPE_ID) return U64_TYPE_ID;
        if (left_type_id == I64_TYPE_ID or right_type_id == I64_TYPE_ID) return I64_TYPE_ID;
        return I32_TYPE_ID;
    }

    if (!left_untyped and right_untyped) {
        if (!is_integer_type(left_type_id)) {
            print_error_line("integer operator requires matching integer operands", .{}, operator_expr.location);
            return SemaErr.TypeMismatch;
        }
        const resolved_left = left_type_id.?;
        if (try_eval_constant_int(right_expr)) |constant_value| {
            if (!fits_in_integer_type(constant_value, resolved_left)) {
                print_error_line(
                    "integer literal {} does not fit in type '{s}'",
                    .{ constant_value, result.get_type(resolved_left).name },
                    right_expr.location,
                );
                return SemaErr.TypeMismatch;
            }
        }
        return resolved_left;
    }

    if (left_untyped and !right_untyped) {
        if (!is_integer_type(right_type_id)) {
            print_error_line("integer operator requires matching integer operands", .{}, operator_expr.location);
            return SemaErr.TypeMismatch;
        }
        const resolved_right = right_type_id.?;
        if (try_eval_constant_int(left_expr)) |constant_value| {
            if (!fits_in_integer_type(constant_value, resolved_right)) {
                print_error_line(
                    "integer literal {} does not fit in type '{s}'",
                    .{ constant_value, result.get_type(resolved_right).name },
                    left_expr.location,
                );
                return SemaErr.TypeMismatch;
            }
        }
        return resolved_right;
    }

    if (!is_integer_type(left_type_id) or !is_integer_type(right_type_id) or left_type_id.? != right_type_id.?) {
        print_error_line(
            "integer operator requires identical operand types (use 'as' for explicit conversion)",
            .{},
            operator_expr.location,
        );
        return SemaErr.TypeMismatch;
    }
    return left_type_id.?;
}

fn resolve_strict_float_pair(
    left_expr: Expr,
    left_type_id: ?TypeId,
    right_expr: Expr,
    right_type_id: ?TypeId,
    operator_expr: Expr,
) SemaErr!TypeId {
    const left_untyped = is_untyped_float(left_expr);
    const right_untyped = is_untyped_float(right_expr);

    if (left_untyped and right_untyped) {
        return F64_TYPE_ID;
    }

    if (!left_untyped and right_untyped) {
        if (!is_float_type(left_type_id)) {
            print_error_line("float operator requires matching float operands", .{}, operator_expr.location);
            return SemaErr.TypeMismatch;
        }
        return left_type_id.?;
    }

    if (left_untyped and !right_untyped) {
        if (!is_float_type(right_type_id)) {
            print_error_line("float operator requires matching float operands", .{}, operator_expr.location);
            return SemaErr.TypeMismatch;
        }
        return right_type_id.?;
    }

    if (!is_float_type(left_type_id) or !is_float_type(right_type_id) or left_type_id.? != right_type_id.?) {
        print_error_line(
            "float operator requires identical operand types (use 'as' for explicit conversion)",
            .{},
            operator_expr.location,
        );
        return SemaErr.TypeMismatch;
    }
    return left_type_id.?;
}

fn check_condition_expr(
    alloc: Allocator,
    expr: Expr,
    decl_vars: *std.ArrayList(VarInfo),
    current_fn_name: []const u8,
    result: *SemaResult,
) SemaErr!void {
    const condition_type_id = try sema_expr(alloc, expr, decl_vars, current_fn_name, result);
    if (condition_type_id) |type_id| {
        const condition_type = result.get_type(type_id);
        if (is_float_type(type_id)) {
            print_error_line("cannot use float type '{s}' as condition", .{condition_type.name}, expr.location);
            return SemaErr.TypeMismatch;
        }
        switch (condition_type.kind) {
            .struct_, .array, .slice, .pointer => {
                print_error_line("cannot use type '{s}' as condition", .{condition_type.name}, expr.location);
                return SemaErr.TypeMismatch;
            },
            .primitive => {},
        }
    } else if (expr.kind == .fn_call or expr.kind == .syscall) {
        print_error_line("cannot use void call as condition", .{}, expr.location);
        return SemaErr.TypeMismatch;
    }
}

fn is_valid_lvalue(
    alloc: Allocator,
    expr: Expr,
    decl_vars: *std.ArrayList(VarInfo),
    current_fn_name: []const u8,
    result: *SemaResult,
) SemaErr!bool {
    return switch (expr.kind) {
        .identifier, .deref => true,
        .field_access => |field_access| {
            if (!try is_valid_lvalue(alloc, field_access.object.*, decl_vars, current_fn_name, result)) {
                return false;
            }
            const object_type_id = (try sema_expr(alloc, field_access.object.*, decl_vars, current_fn_name, result)) orelse return false;
            return result.get_type(object_type_id).kind == .struct_;
        },
        .index_access => |index_access| {
            switch (index_access.object.kind) {
                .string_literal, .c_string_literal, .array_init, .int_literal, .float_literal, .bool_literal, .unary, .binary, .struct_init, .size_of, .address_of => return false,
                else => {},
            }
            if (try is_valid_lvalue(alloc, index_access.object.*, decl_vars, current_fn_name, result)) {
                return true;
            }
            const object_type_id = try sema_expr(alloc, index_access.object.*, decl_vars, current_fn_name, result);
            if (object_type_id) |resolved_id| {
                const kind = result.get_type(resolved_id).kind;
                return kind == .pointer or kind == .slice;
            }
            return false;
        },
        .int_literal, .float_literal, .bool_literal, .unary, .binary, .string_literal, .c_string_literal, .fn_call, .syscall, .struct_init, .array_init, .slice_expr, .cast, .size_of, .address_of => false,
    };
}

fn is_lvalue_mutable(
    alloc: Allocator,
    expr: Expr,
    decl_vars: *std.ArrayList(VarInfo),
    current_fn_name: []const u8,
    result: *SemaResult,
) SemaErr!bool {
    return switch (expr.kind) {
        .identifier => |name| {
            const var_info = lookup_var(decl_vars.items, name) orelse return true;
            return var_info.is_mutable;
        },
        .deref => true,
        .field_access => |field_access| is_lvalue_mutable(alloc, field_access.object.*, decl_vars, current_fn_name, result),
        .index_access => |index_access| {
            const object_type_id = try sema_expr(alloc, index_access.object.*, decl_vars, current_fn_name, result);
            if (object_type_id) |resolved_id| {
                const kind = result.get_type(resolved_id).kind;
                if (kind == .pointer or kind == .slice) {
                    return true;
                }
            }
            return is_lvalue_mutable(alloc, index_access.object.*, decl_vars, current_fn_name, result);
        },
        else => false,
    };
}

fn try_eval_constant_int(expr: Expr) ?i128 {
    return switch (expr.kind) {
        .int_literal => |value| value,
        .unary => |unary| if (unary.operator == .negate) blk: {
            const inner = try_eval_constant_int(unary.operand.*) orelse break :blk null;
            break :blk std.math.negate(inner) catch null;
        } else null,
        .binary => |binary| blk: {
            const left = try_eval_constant_int(binary.left.*) orelse break :blk null;
            const right = try_eval_constant_int(binary.right.*) orelse break :blk null;
            break :blk switch (binary.operator) {
                .add => std.math.add(i128, left, right) catch null,
                .subtract => std.math.sub(i128, left, right) catch null,
                .multiply => std.math.mul(i128, left, right) catch null,
                .divide => if (right == 0) null else std.math.divTrunc(i128, left, right) catch null,
                .modulo => if (right == 0) null else std.math.rem(i128, left, right) catch null,
                else => null,
            };
        },
        else => null,
    };
}

fn is_assignable(
    target_type_id: TypeId,
    value_type_id: ?TypeId,
    value_expr: Expr,
) bool {
    if (value_type_id) |resolved_value_type_id| {
        return resolved_value_type_id == target_type_id;
    }
    if (value_expr.kind == .fn_call or value_expr.kind == .syscall) {
        return false;
    }
    return true;
}

fn sema_expr(
    alloc: Allocator,
    expr: Expr,
    decl_vars: *std.ArrayList(VarInfo),
    current_fn_name: []const u8,
    result: *SemaResult,
) SemaErr!?TypeId {
    switch (expr.kind) {
        .fn_call => |fn_call| {
            var target_fn_name = fn_call.name;
            if (result.lookup_generic_fn(fn_call.name)) |template| {
                if (fn_call.args.items.len != template.decl.signature.args.items.len) {
                    print_error_line(
                        "function '{s}' expects {} arguments, found {}",
                        .{ fn_call.name, template.decl.signature.args.items.len, fn_call.args.items.len },
                        expr.location,
                    );
                    return SemaErr.ArgumentCountMismatch;
                }
                const type_arg_ids: []TypeId = if (fn_call.type_args.items.len > 0) blk: {
                    if (fn_call.type_args.items.len != template.decl.signature.type_params.items.len) {
                        print_error_line(
                            "generic function '{s}' expects {} type arguments, found {}",
                            .{ fn_call.name, template.decl.signature.type_params.items.len, fn_call.type_args.items.len },
                            expr.location,
                        );
                        return SemaErr.TypeArgCountMismatch;
                    }
                    const explicit_ids = try alloc.alloc(TypeId, fn_call.type_args.items.len);
                    for (fn_call.type_args.items, 0..) |type_arg, index| {
                        explicit_ids[index] = try result.resolve_or_create_type(alloc, type_arg);
                    }
                    break :blk explicit_ids;
                } else try infer_generic_fn_type_args(
                    alloc,
                    template,
                    fn_call.args.items,
                    decl_vars,
                    current_fn_name,
                    result,
                    expr.location,
                );

                const mangled_name = try instantiate_generic_fn(alloc, result, template, type_arg_ids);
                try result.record_resolved_fn_call(alloc, current_fn_name, expr.location, mangled_name);
                target_fn_name = mangled_name;
            } else if (fn_call.type_args.items.len > 0) {
                if (result.lookup_fn_by_name(fn_call.name) != null) {
                    print_error_line("function '{s}' is not generic", .{fn_call.name}, expr.location);
                    return SemaErr.TypeArgCountMismatch;
                }
                print_error_line("call to undefined function: {s}", .{fn_call.name}, expr.location);
                return SemaErr.CallUnknownFunction;
            }

            const signature = result.lookup_fn_by_name(target_fn_name) orelse {
                print_error_line("call to undefined function: {s}", .{target_fn_name}, expr.location);
                return SemaErr.CallUnknownFunction;
            };
            if (fn_call.args.items.len != signature.args.items.len) {
                print_error_line(
                    "function '{s}' expects {} arguments, found {}",
                    .{ target_fn_name, signature.args.items.len, fn_call.args.items.len },
                    expr.location,
                );
                return SemaErr.ArgumentCountMismatch;
            }
            for (fn_call.args.items, signature.args.items) |argument_expr, parameter| {
                const expected_parameter_type_id = try result.resolve_or_create_type(alloc, parameter.type_);
                try validate_value_for_type(alloc, expected_parameter_type_id, argument_expr, decl_vars, current_fn_name, result);
            }
            if (signature.return_type) |return_type| {
                return try result.resolve_or_create_type(alloc, return_type);
            }
            return null;
        },
        .syscall => |syscall_expr| {
            const spec = lookup_syscall(syscall_expr.name) orelse {
                print_error_line("unknown syscall: #{s}", .{syscall_expr.name}, expr.location);
                return SemaErr.UnknownSyscall;
            };
            if (syscall_expr.args.items.len != spec.param_types.len) {
                print_error_line(
                    "syscall '#{s}' expects {} arguments, found {}",
                    .{ syscall_expr.name, spec.param_types.len, syscall_expr.args.items.len },
                    expr.location,
                );
                return SemaErr.ArgumentCountMismatch;
            }
            for (syscall_expr.args.items, spec.param_types) |argument_expr, parameter_type| {
                const expected_type_id = try resolve_syscall_type(result, alloc, parameter_type);
                try validate_value_for_type(alloc, expected_type_id, argument_expr, decl_vars, current_fn_name, result);
            }
            if (spec.return_type) |return_type| {
                return try resolve_syscall_type(result, alloc, return_type);
            }
            return null;
        },
        .identifier => |name| {
            const var_info = lookup_var(decl_vars.items, name) orelse {
                print_error_line("use of undeclared var: {s}", .{name}, expr.location);
                return SemaErr.UndeclaredVar;
            };
            return var_info.type_id;
        },
        .int_literal => |value| {
            if (value > std.math.maxInt(i64)) {
                return U64_TYPE_ID;
            }
            if (value > std.math.maxInt(i32) or value < std.math.minInt(i32)) {
                return I64_TYPE_ID;
            }
            return I32_TYPE_ID;
        },
        .float_literal => return F64_TYPE_ID,
        .bool_literal => return BOOL_TYPE_ID,
        .unary => |unary| {
            const operand_type_id = try sema_expr(alloc, unary.operand.*, decl_vars, current_fn_name, result);
            switch (unary.operator) {
                .negate => {
                    if (is_untyped_float(unary.operand.*)) {
                        return F64_TYPE_ID;
                    }
                    if (is_float_type(operand_type_id)) {
                        return operand_type_id.?;
                    }
                    if (is_untyped_int(unary.operand.*)) {
                        if (try_eval_constant_int(expr)) |constant_value| {
                            if (constant_value > std.math.maxInt(i32) or constant_value < std.math.minInt(i32)) {
                                return I64_TYPE_ID;
                            }
                        }
                        return I32_TYPE_ID;
                    }
                    if (!is_signed_integer_type(operand_type_id)) {
                        print_error_line(
                            "unary '-' requires a signed integer or float operand (i8, i16, i32, i64, f32, or f64)",
                            .{},
                            expr.location,
                        );
                        return SemaErr.TypeMismatch;
                    }
                    return operand_type_id.?;
                },
                .not_ => {
                    if (operand_type_id != BOOL_TYPE_ID) {
                        print_error_line("unary '!' requires a bool operand", .{}, expr.location);
                        return SemaErr.TypeMismatch;
                    }
                    return BOOL_TYPE_ID;
                },
            }
        },
        .binary => |binary| {
            const left_type_id = try sema_expr(alloc, binary.left.*, decl_vars, current_fn_name, result);
            const right_type_id = try sema_expr(alloc, binary.right.*, decl_vars, current_fn_name, result);
            switch (binary.operator) {
                .add, .subtract, .multiply, .divide => {
                    if (is_float_type(left_type_id) or is_float_type(right_type_id)) {
                        return try resolve_strict_float_pair(
                            binary.left.*,
                            left_type_id,
                            binary.right.*,
                            right_type_id,
                            expr,
                        );
                    }
                    return try resolve_strict_integer_pair(
                        binary.left.*,
                        left_type_id,
                        binary.right.*,
                        right_type_id,
                        expr,
                        result,
                    );
                },
                .modulo => {
                    return try resolve_strict_integer_pair(
                        binary.left.*,
                        left_type_id,
                        binary.right.*,
                        right_type_id,
                        expr,
                        result,
                    );
                },
                .less, .less_equal, .greater, .greater_equal => {
                    if (is_float_type(left_type_id) or is_float_type(right_type_id)) {
                        _ = try resolve_strict_float_pair(
                            binary.left.*,
                            left_type_id,
                            binary.right.*,
                            right_type_id,
                            expr,
                        );
                        return BOOL_TYPE_ID;
                    }
                    _ = try resolve_strict_integer_pair(
                        binary.left.*,
                        left_type_id,
                        binary.right.*,
                        right_type_id,
                        expr,
                        result,
                    );
                    return BOOL_TYPE_ID;
                },
                .equal, .not_equal => {
                    if (is_float_type(left_type_id) or is_float_type(right_type_id)) {
                        _ = try resolve_strict_float_pair(
                            binary.left.*,
                            left_type_id,
                            binary.right.*,
                            right_type_id,
                            expr,
                        );
                        return BOOL_TYPE_ID;
                    }
                    if (is_integer_type(left_type_id) and is_integer_type(right_type_id)) {
                        _ = try resolve_strict_integer_pair(
                            binary.left.*,
                            left_type_id,
                            binary.right.*,
                            right_type_id,
                            expr,
                            result,
                        );
                        return BOOL_TYPE_ID;
                    }
                    const both_booleans = left_type_id == BOOL_TYPE_ID and right_type_id == BOOL_TYPE_ID;
                    const both_same_pointer = if (left_type_id) |left_id|
                        (right_type_id != null and left_id == right_type_id.? and result.get_type(left_id).kind == .pointer)
                    else
                        false;
                    if (!both_booleans and !both_same_pointer) {
                        print_error_line(
                            "equality comparison requires identical compatible operand types",
                            .{},
                            expr.location,
                        );
                        return SemaErr.TypeMismatch;
                    }
                    return BOOL_TYPE_ID;
                },
                .and_, .or_ => {
                    if (left_type_id != BOOL_TYPE_ID or right_type_id != BOOL_TYPE_ID) {
                        print_error_line("logical operator requires bool operands", .{}, expr.location);
                        return SemaErr.TypeMismatch;
                    }
                    return BOOL_TYPE_ID;
                },
            }
        },
        .string_literal => return null,
        .c_string_literal => return try result.intern_pointer_type(alloc, U8_TYPE_ID),
        .array_init => |array_init| {
            for (array_init.elements.items) |element| {
                _ = try sema_expr(alloc, element, decl_vars, current_fn_name, result);
            }
            return null;
        },
        .struct_init => |struct_init| {
            const type_id: TypeId = if (struct_init.type_args.items.len > 0)
                try instantiate_generic_type(
                    alloc,
                    result,
                    struct_init.type_name,
                    struct_init.type_args.items,
                    expr.location,
                    true,
                )
            else if (result.lookup_generic_type(struct_init.type_name) != null) {
                print_error_line("generic type '{s}' requires type arguments", .{struct_init.type_name}, expr.location);
                return SemaErr.TypeArgCountMismatch;
            } else result.lookup_type_by_name(struct_init.type_name) orelse {
                print_error_line("unknown struct type: {s}", .{struct_init.type_name}, expr.location);
                return SemaErr.UnknownType;
            };
            const type_info = result.get_type(type_id);
            const struct_type = switch (type_info.kind) {
                .struct_ => |struct_info| struct_info,
                else => {
                    print_error_line("type '{s}' is not a struct", .{type_info.name}, expr.location);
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
                        .{ field_init.name, type_info.name },
                        field_init.location,
                    );
                    return SemaErr.UnknownField;
                };
                if (seen[field_index]) {
                    print_error_line(
                        "duplicate field '{s}' in initialization of '{s}'",
                        .{ field_init.name, type_info.name },
                        field_init.location,
                    );
                    return SemaErr.DuplicateField;
                }
                seen[field_index] = true;

                const expected_type_id = struct_type.fields.items[field_index].type_id;
                try validate_value_for_type(alloc, expected_type_id, field_init.value, decl_vars, current_fn_name, result);
            }

            for (struct_type.fields.items, 0..) |struct_field, index| {
                if (!seen[index]) {
                    print_error_line(
                        "missing field '{s}' in initialization of struct '{s}'",
                        .{ struct_field.name, type_info.name },
                        expr.location,
                    );
                    return SemaErr.MissingField;
                }
            }

            return type_id;
        },
        .field_access => |field_access| {
            const object_type_id = (try sema_expr(alloc, field_access.object.*, decl_vars, current_fn_name, result)) orelse {
                print_error_line(
                    "cannot access field '{s}' on non-struct value",
                    .{field_access.field},
                    expr.location,
                );
                return SemaErr.NotAStruct;
            };
            const object_type = result.get_type(object_type_id);
            switch (object_type.kind) {
                .struct_ => |struct_type| {
                    const field = struct_type.get_field(field_access.field) orelse {
                        print_error_line(
                            "struct '{s}' has no field '{s}'",
                            .{ object_type.name, field_access.field },
                            expr.location,
                        );
                        return SemaErr.UnknownField;
                    };
                    return field.type_id;
                },
                .slice => |slice_type| {
                    if (std.mem.eql(u8, field_access.field, "ptr")) {
                        return try result.intern_pointer_type(alloc, slice_type.element_type_id);
                    }
                    if (std.mem.eql(u8, field_access.field, "len")) {
                        return U64_TYPE_ID;
                    }
                    print_error_line(
                        "slice type '{s}' has no property '{s}'",
                        .{ object_type.name, field_access.field },
                        expr.location,
                    );
                    return SemaErr.UnknownField;
                },
                .array => {
                    if (std.mem.eql(u8, field_access.field, "len")) {
                        return U64_TYPE_ID;
                    }
                    print_error_line(
                        "array type '{s}' has no property '{s}'",
                        .{ object_type.name, field_access.field },
                        expr.location,
                    );
                    return SemaErr.UnknownField;
                },
                else => {
                    print_error_line(
                        "cannot access field '{s}' on non-struct type '{s}'",
                        .{ field_access.field, object_type.name },
                        expr.location,
                    );
                    return SemaErr.NotAStruct;
                },
            }
        },
        .index_access => |index_access| {
            const object_type_id = (try sema_expr(alloc, index_access.object.*, decl_vars, current_fn_name, result)) orelse {
                print_error_line("cannot index into non-array value", .{}, expr.location);
                return SemaErr.NotAnArray;
            };
            const object_type = result.get_type(object_type_id);

            switch (object_type.kind) {
                .array => |array_type| {
                    if (is_untyped_int(index_access.index.*)) {
                        if (try_eval_constant_int(index_access.index.*)) |constant_index| {
                            if (constant_index < 0 or constant_index >= array_type.length) {
                                print_error_line(
                                    "array index {} out of bounds for length {}",
                                    .{ constant_index, array_type.length },
                                    index_access.index.location,
                                );
                                return SemaErr.IndexOutOfBounds;
                            }
                        }
                    }
                    try validate_value_for_type(alloc, U64_TYPE_ID, index_access.index.*, decl_vars, current_fn_name, result);
                    return array_type.element_type_id;
                },
                .slice => |slice_type| {
                    if (is_untyped_int(index_access.index.*)) {
                        if (try_eval_constant_int(index_access.index.*)) |constant_index| {
                            if (constant_index < 0) {
                                print_error_line(
                                    "slice index {} cannot be negative",
                                    .{constant_index},
                                    index_access.index.location,
                                );
                                return SemaErr.IndexOutOfBounds;
                            }
                        }
                    }
                    try validate_value_for_type(alloc, U64_TYPE_ID, index_access.index.*, decl_vars, current_fn_name, result);
                    return slice_type.element_type_id;
                },
                .pointer => |pointer_type| {
                    try validate_value_for_type(alloc, U64_TYPE_ID, index_access.index.*, decl_vars, current_fn_name, result);
                    return pointer_type.pointee_type_id;
                },
                else => {
                    print_error_line("cannot index into non-array type '{s}'", .{object_type.name}, expr.location);
                    return SemaErr.NotAnArray;
                },
            }
        },
        .slice_expr => |slice_expr| {
            const object_type_id = (try sema_expr(alloc, slice_expr.object.*, decl_vars, current_fn_name, result)) orelse {
                print_error_line("cannot slice untyped expression", .{}, expr.location);
                return SemaErr.InvalidSlice;
            };
            const object_type = result.get_type(object_type_id);

            const maybe_start = if (is_untyped_int(slice_expr.start.*)) try_eval_constant_int(slice_expr.start.*) else null;
            const maybe_end = if (is_untyped_int(slice_expr.end.*)) try_eval_constant_int(slice_expr.end.*) else null;

            if (maybe_start) |constant_start| {
                if (constant_start < 0) {
                    print_error_line("slice start index {} cannot be negative", .{constant_start}, expr.location);
                    return SemaErr.IndexOutOfBounds;
                }
            }
            if (maybe_end) |constant_end| {
                if (constant_end < 0) {
                    print_error_line("slice end index {} cannot be negative", .{constant_end}, expr.location);
                    return SemaErr.IndexOutOfBounds;
                }
            }
            if (maybe_start != null and maybe_end != null and maybe_start.? > maybe_end.?) {
                print_error_line(
                    "slice start index {} exceeds end index {}",
                    .{ maybe_start.?, maybe_end.? },
                    expr.location,
                );
                return SemaErr.IndexOutOfBounds;
            }

            try validate_value_for_type(alloc, U64_TYPE_ID, slice_expr.start.*, decl_vars, current_fn_name, result);
            try validate_value_for_type(alloc, U64_TYPE_ID, slice_expr.end.*, decl_vars, current_fn_name, result);

            switch (object_type.kind) {
                .array => |array_type| {
                    if (try is_valid_lvalue(alloc, slice_expr.object.*, decl_vars, current_fn_name, result) and
                        !try is_lvalue_mutable(alloc, slice_expr.object.*, decl_vars, current_fn_name, result))
                    {
                        print_error_line(
                            "cannot slice immutable array parameter into mutable slice",
                            .{},
                            expr.location,
                        );
                        return SemaErr.AssignToImmutable;
                    }

                    if (maybe_end) |constant_end| {
                        if (constant_end > array_type.length) {
                            print_error_line(
                                "slice end index {} out of bounds for length {}",
                                .{ constant_end, array_type.length },
                                expr.location,
                            );
                            return SemaErr.IndexOutOfBounds;
                        }
                    }

                    return try result.intern_slice_type(alloc, array_type.element_type_id);
                },
                .slice => {
                    return object_type_id;
                },
                .pointer => |pointer_type| {
                    return try result.intern_slice_type(alloc, pointer_type.pointee_type_id);
                },
                else => {
                    print_error_line("cannot slice value of type '{s}'", .{object_type.name}, expr.location);
                    return SemaErr.InvalidSlice;
                },
            }
        },
        .cast => |cast_expr| {
            const destination_type_id = try result.resolve_or_create_type(alloc, cast_expr.target_type);
            const destination_type = result.get_type(destination_type_id);
            const operand_type_id = try sema_expr(alloc, cast_expr.operand.*, decl_vars, current_fn_name, result);

            const both_numeric = (is_integer_type(destination_type_id) or is_float_type(destination_type_id)) and
                (is_integer_type(operand_type_id) or is_float_type(operand_type_id));
            const both_pointers = destination_type.kind == .pointer and
                operand_type_id != null and
                result.get_type(operand_type_id.?).kind == .pointer;

            if (!both_numeric and !both_pointers) {
                print_error_line(
                    "'as' cast requires either two numeric types or two pointer types (target '{s}')",
                    .{destination_type.name},
                    cast_expr.target_type.location,
                );
                return SemaErr.TypeMismatch;
            }
            return destination_type_id;
        },
        .size_of => |size_of_expr| {
            _ = try result.resolve_or_create_type(alloc, size_of_expr.target_type);
            return U64_TYPE_ID;
        },
        .address_of => |address_of| {
            if (!try is_valid_lvalue(alloc, address_of.operand.*, decl_vars, current_fn_name, result)) {
                print_error_line("cannot take address of non-lvalue expression", .{}, expr.location);
                return SemaErr.InvalidAddressOfTarget;
            }
            const operand_type_id = (try sema_expr(alloc, address_of.operand.*, decl_vars, current_fn_name, result)) orelse {
                print_error_line("cannot take address of untyped expression", .{}, expr.location);
                return SemaErr.InvalidAddressOfTarget;
            };
            if (!try is_lvalue_mutable(alloc, address_of.operand.*, decl_vars, current_fn_name, result)) {
                print_error_line("cannot take mutable pointer to immutable parameter", .{}, expr.location);
                return SemaErr.AssignToImmutable;
            }
            return try result.intern_pointer_type(alloc, operand_type_id);
        },
        .deref => |deref| {
            const operand_type_id = (try sema_expr(alloc, deref.operand.*, decl_vars, current_fn_name, result)) orelse {
                print_error_line("cannot dereference non-pointer value", .{}, expr.location);
                return SemaErr.NotAPointer;
            };
            const operand_type = result.get_type(operand_type_id);
            const pointer_type = switch (operand_type.kind) {
                .pointer => |pointer_info| pointer_info,
                else => {
                    print_error_line("cannot dereference non-pointer type '{s}'", .{operand_type.name}, expr.location);
                    return SemaErr.NotAPointer;
                },
            };
            return pointer_type.pointee_type_id;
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
    try types.append(alloc, .{
        .name = "i64",
        .size = 8,
        .alignment = 8,
        .kind = .{ .primitive = .i64 },
    });
    try types.append(alloc, .{
        .name = "u64",
        .size = 8,
        .alignment = 8,
        .kind = .{ .primitive = .u64 },
    });
    try types.append(alloc, .{
        .name = "i8",
        .size = 1,
        .alignment = 1,
        .kind = .{ .primitive = .i8 },
    });
    try types.append(alloc, .{
        .name = "u16",
        .size = 2,
        .alignment = 2,
        .kind = .{ .primitive = .u16 },
    });
    try types.append(alloc, .{
        .name = "i16",
        .size = 2,
        .alignment = 2,
        .kind = .{ .primitive = .i16 },
    });
    try types.append(alloc, .{
        .name = "u32",
        .size = 4,
        .alignment = 4,
        .kind = .{ .primitive = .u32 },
    });
    try types.append(alloc, .{
        .name = "f32",
        .size = 4,
        .alignment = 4,
        .kind = .{ .primitive = .f32 },
    });
    try types.append(alloc, .{
        .name = "f64",
        .size = 8,
        .alignment = 8,
        .kind = .{ .primitive = .f64 },
    });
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
    return sema(alloc, ast);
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
        \\    var z: i32 = p.z;
        \\}
    ));

    try std.testing.expectError(SemaErr.NotAStruct, test_run_sema(alloc,
        \\fn main() {
        \\    var x: i32 = 1;
        \\    var f: i32 = x.foo;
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
        \\        #exit(0);
        \\    }
        \\}
    ));
}

test "sema array types, struct fields, and validation errors" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const result = try test_run_sema(alloc,
        \\struct Buffer {
        \\    data: [5]u8,
        \\    count: i32,
        \\}
        \\fn main() {
        \\    var buf: Buffer = @Buffer{ .data = "Hello", .count = 5 };
        \\    var first: u8 = buf.data[0];
        \\    #write(1, &first, 1);
        \\}
    );

    const buffer_id = result.lookup_type_by_name("Buffer").?;
    const buffer_type = result.get_type(buffer_id);
    try std.testing.expectEqual(@as(usize, 4), buffer_type.alignment);
    try std.testing.expectEqual(@as(usize, 12), buffer_type.size);
    try std.testing.expectEqual(@as(usize, 0), buffer_type.kind.struct_.get_field("data").?.offset);
    try std.testing.expectEqual(@as(usize, 8), buffer_type.kind.struct_.get_field("count").?.offset);

    try std.testing.expectError(SemaErr.RecursiveStruct, test_run_sema(alloc,
        \\struct Bad { items: [2]Bad }
        \\fn main() {}
    ));

    try std.testing.expectError(SemaErr.ArrayLengthMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var a: [3]u8 = [1, 2];
        \\}
    ));

    try std.testing.expectError(SemaErr.ArrayLengthMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var s: [5]u8 = "hi";
        \\}
    ));

    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var a: [2]i32 = "hi";
        \\}
    ));

    try std.testing.expectError(SemaErr.NotAnArray, test_run_sema(alloc,
        \\fn main() {
        \\    var x: i32 = 1;
        \\    var elem: i32 = x[0];
        \\}
    ));

    try std.testing.expectError(SemaErr.IndexOutOfBounds, test_run_sema(alloc,
        \\fn main() {
        \\    var a: [2]u8 = [65, 66];
        \\    var elem: u8 = a[2];
        \\}
    ));

    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var a: [2]u8 = [65, 66];
        \\    var flag: bool = true;
        \\    var elem: u8 = a[flag];
        \\}
    ));

    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var a: [2]u8 = [65, 66];
        \\    if a {
        \\        #exit(0);
        \\    }
        \\}
    ));
}

test "sema while loop, break, and continue" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    _ = try test_run_sema(alloc,
        \\fn main() {
        \\    var flag: bool = true;
        \\    var count: i32 = 1;
        \\    var byte_value: u8 = 1;
        \\    while flag {
        \\        var scoped: u8 = 65;
        \\        while count {
        \\            if byte_value {
        \\                continue;
        \\            } else {
        \\                break;
        \\            }
        \\        }
        \\        #write(1, &scoped, 1);
        \\        break;
        \\    }
        \\}
    );

    try std.testing.expectError(SemaErr.UndeclaredVar, test_run_sema(alloc,
        \\fn main() {
        \\    while true {
        \\        var scoped: u8 = 65;
        \\        break;
        \\    }
        \\    var out: u8 = scoped;
        \\}
    ));

    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\struct Box { value: i32 }
        \\fn main() {
        \\    var box: Box = @Box{ .value = 1 };
        \\    while box {
        \\        break;
        \\    }
        \\}
    ));

    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var values: [2]u8 = [65, 66];
        \\    while values {
        \\        break;
        \\    }
        \\}
    ));

    try std.testing.expectError(SemaErr.BreakOutsideLoop, test_run_sema(alloc,
        \\fn main() {
        \\    break;
        \\}
    ));

    try std.testing.expectError(SemaErr.ContinueOutsideLoop, test_run_sema(alloc,
        \\fn main() {
        \\    continue;
        \\}
    ));

    try std.testing.expectError(SemaErr.BreakOutsideLoop, test_run_sema(alloc,
        \\fn main() {
        \\    if true {
        \\        break;
        \\    }
        \\}
    ));

    try std.testing.expectError(SemaErr.ContinueOutsideLoop, test_run_sema(alloc,
        \\fn main() {
        \\    while false {
        \\        break;
        \\    }
        \\    continue;
        \\}
    ));
}

test "sema valid reassignments" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    _ = try test_run_sema(alloc,
        \\struct Inner {
        \\    value: i32,
        \\    letter: u8,
        \\}
        \\struct Outer {
        \\    inner: Inner,
        \\    items: [2]Inner,
        \\}
        \\fn main() {
        \\    var count: u64 = 1;
        \\    count = 2;
        \\
        \\    var flag: bool = false;
        \\    flag = true;
        \\
        \\    var letter: u8 = 65;
        \\    letter = 66;
        \\
        \\    var inner: Inner = @Inner{ .value = 1, .letter = 65 };
        \\    inner.value = 10;
        \\    inner.letter = letter;
        \\    inner = @Inner{ .value = 20, .letter = 67 };
        \\
        \\    var other: Inner = inner;
        \\    inner = other;
        \\
        \\    var outer: Outer = @Outer{
        \\        .inner = inner,
        \\        .items = [inner, other],
        \\    };
        \\    outer.inner.value = 30;
        \\    outer.items[0] = inner;
        \\    outer.items[count].letter = 68;
        \\    outer.items = [other, inner];
        \\
        \\    var text: [3]u8 = "abc";
        \\    text = "xyz";
        \\    text[0] = 65;
        \\    text[count] = text[0];
        \\}
    );
}

test "sema rejects invalid reassignments" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    try std.testing.expectError(SemaErr.InvalidAssignmentTarget, test_run_sema(alloc,
        \\fn main() {
        \\    1 = 2;
        \\}
    ));

    try std.testing.expectError(SemaErr.InvalidAssignmentTarget, test_run_sema(alloc,
        \\fn main() {
        \\    true = false;
        \\}
    ));

    try std.testing.expectError(SemaErr.InvalidAssignmentTarget, test_run_sema(alloc,
        \\fn helper(c: u8) {}
        \\fn main() {
        \\    helper(65) = 1;
        \\}
    ));

    try std.testing.expectError(SemaErr.InvalidAssignmentTarget, test_run_sema(alloc,
        \\struct Point { x: i32 }
        \\fn main() {
        \\    var p: Point = @Point{ .x = 1 };
        \\    @Point{ .x = 1 } = p;
        \\}
    ));

    try std.testing.expectError(SemaErr.InvalidAssignmentTarget, test_run_sema(alloc,
        \\struct Point { x: i32 }
        \\fn main() {
        \\    @Point{ .x = 1 }.x = 2;
        \\}
    ));

    try std.testing.expectError(SemaErr.InvalidAssignmentTarget, test_run_sema(alloc,
        \\fn main() {
        \\    [1, 2][0] = 3;
        \\}
    ));

    try std.testing.expectError(SemaErr.InvalidAssignmentTarget, test_run_sema(alloc,
        \\fn main() {
        \\    "ab"[0] = 65;
        \\}
    ));

    try std.testing.expectError(SemaErr.UndeclaredVar, test_run_sema(alloc,
        \\fn main() {
        \\    missing = 1;
        \\}
    ));

    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var x: i32 = 1;
        \\    x = true;
        \\}
    ));

    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\struct A { x: i32 }
        \\struct B { x: i32 }
        \\fn main() {
        \\    var a: A = @A{ .x = 1 };
        \\    a = @B{ .x = 2 };
        \\}
    ));

    try std.testing.expectError(SemaErr.IndexOutOfBounds, test_run_sema(alloc,
        \\fn main() {
        \\    var bytes: [2]u8 = [65, 66];
        \\    bytes[2] = 67;
        \\}
    ));

    try std.testing.expectError(SemaErr.ArrayLengthMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var bytes: [3]u8 = "abc";
        \\    bytes = "xy";
        \\}
    ));

    try std.testing.expectError(SemaErr.UnknownField, test_run_sema(alloc,
        \\struct Point { x: i32 }
        \\fn main() {
        \\    var p: Point = @Point{ .x = 1 };
        \\    p.y = 2;
        \\}
    ));
}

test "sema operators and expressions validation" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    _ = try test_run_sema(alloc,
        \\fn main() {
        \\    var ch: u8 = 60 + 5;
        \\    var total: i32 = (ch as i32 + 10) * 2 - 4 / 2 + 7 % 3;
        \\    var negated: i32 = -total;
        \\    var check: bool = negated < total and ch == 65 and ch != 66 and !false and not (1 >= 2);
        \\    var same_bool: bool = (check == true) or (check != false);
        \\    var letters: [3]u8 = [65, 66, 67];
        \\    var offset: u64 = 1;
        \\    offset = offset + 1;
        \\    letters[offset] = letters[offset] + 1;
        \\    if same_bool {
        \\        var out1: u8 = 60 + 5;
        \\        var out2: u8 = letters[offset - 1];
        \\        #write(1, &out1, 1);
        \\        #write(1, &out2, 1);
        \\    }
        \\}
    );

    try std.testing.expectError(SemaErr.InvalidAssignmentTarget, test_run_sema(alloc,
        \\fn main() {
        \\    var x: i32 = 1;
        \\    x + 1 = 2;
        \\}
    ));

    try std.testing.expectError(SemaErr.InvalidAssignmentTarget, test_run_sema(alloc,
        \\fn main() {
        \\    var x: i32 = 1;
        \\    -x = 2;
        \\}
    ));

    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var x: i32 = -true;
        \\}
    ));

    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var x: bool = !1;
        \\}
    ));

    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var x: bool = not 1;
        \\}
    ));

    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var x: i32 = 1 + true;
        \\}
    ));

    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var x: bool = true < false;
        \\}
    ));

    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var x: bool = 1 == true;
        \\}
    ));

    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\struct Pair { a: i32 }
        \\fn main() {
        \\    var p1: Pair = @Pair{ .a = 1 };
        \\    var p2: Pair = @Pair{ .a = 1 };
        \\    var eq: bool = p1 == p2;
        \\}
    ));

    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var x: bool = 1 and true;
        \\}
    ));

    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var x: bool = true or 0;
        \\}
    ));

    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var x: bool = 1 + 2;
        \\}
    ));

    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var x: i32 = 1 < 2;
        \\}
    ));

    try std.testing.expectError(SemaErr.IndexOutOfBounds, test_run_sema(alloc,
        \\fn main() {
        \\    var a: [2]u8 = [65, 66];
        \\    var elem: u8 = a[-1];
        \\}
    ));
}

test "sema validates function calls, returns, and duplicate declarations" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Valid functions with const-ref parameters, local mutable copies, and early returns (including inside while loops)
    _ = try test_run_sema(alloc,
        \\struct Box { letter: u8 }
        \\fn pick(flag: bool, a: u8, b: u8) u8 {
        \\    while flag {
        \\        var chosen: u8 = a;
        \\        chosen = b;
        \\        return chosen;
        \\    }
        \\    return b;
        \\}
        \\fn maybe_print(box: Box, bytes: [2]u8) {
        \\    if false {
        \\        return;
        \\    }
        \\    var box_copy: Box = box;
        \\    box_copy.letter = 67;
        \\    var a: u8 = box.letter;
        \\    var b: u8 = box_copy.letter;
        \\    var c: u8 = bytes[0];
        \\    #write(1, &a, 1);
        \\    #write(1, &b, 1);
        \\    #write(1, &c, 1);
        \\}
        \\fn main() {
        \\    var ch: u8 = pick(true, 65, 66);
        \\    ch = pick(false, 65, 66);
        \\    maybe_print(@Box{ .letter = ch }, "Hi");
        \\}
    );

    // Direct reassignment to function parameter is rejected
    try std.testing.expectError(SemaErr.AssignToImmutable, test_run_sema(alloc,
        \\fn mutate(value: i32) {
        \\    value = 42;
        \\}
        \\fn main() {}
    ));

    // Mutating a field of a struct parameter is rejected
    try std.testing.expectError(SemaErr.AssignToImmutable, test_run_sema(alloc,
        \\struct Box { letter: u8 }
        \\fn mutate_box(box: Box) {
        \\    box.letter = 66;
        \\}
        \\fn main() {}
    ));

    // Mutating an element of an array parameter is rejected
    try std.testing.expectError(SemaErr.AssignToImmutable, test_run_sema(alloc,
        \\fn mutate_array(bytes: [2]u8) {
        \\    bytes[0] = 66;
        \\}
        \\fn main() {}
    ));

    // Duplicate function name
    try std.testing.expectError(SemaErr.DuplicateFunction, test_run_sema(alloc,
        \\fn helper() {}
        \\fn helper() {}
        \\fn main() {}
    ));

    // put_char is no longer a builtin function
    try std.testing.expectError(SemaErr.CallUnknownFunction, test_run_sema(alloc,
        \\fn main() {
        \\    put_char(65);
        \\}
    ));

    // Too few arguments
    try std.testing.expectError(SemaErr.ArgumentCountMismatch, test_run_sema(alloc,
        \\fn pair(a: u8, b: u8) {}
        \\fn main() {
        \\    pair(65);
        \\}
    ));

    // Too many arguments
    try std.testing.expectError(SemaErr.ArgumentCountMismatch, test_run_sema(alloc,
        \\fn single(a: u8) {}
        \\fn main() {
        \\    single(65, 66);
        \\}
    ));

    // Argument type mismatch
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn take_bool(flag: bool) {}
        \\fn main() {
        \\    var number: i32 = 1;
        \\    take_bool(number);
        \\}
    ));

    // Returning a value from a void function
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    return 42;
        \\}
    ));

    // Empty return from a non-void function
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn get_value() i32 {
        \\    return;
        \\}
        \\fn main() {}
    ));

    // Wrong return type
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn get_flag() bool {
        \\    return 1;
        \\}
        \\fn main() {}
    ));

    // Wrong return type inside nested if block
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn get_byte() u8 {
        \\    if true {
        \\        return true;
        \\    }
        \\    return 65;
        \\}
        \\fn main() {}
    ));

    // Wrong return type inside while loop
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn get_byte_in_loop() u8 {
        \\    while true {
        \\        return true;
        \\    }
        \\    return 65;
        \\}
        \\fn main() {}
    ));

    // Assigning void function call to variable
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn do_nothing() {}
        \\fn main() {
        \\    var value: i32 = do_nothing();
        \\}
    ));
}

test "sema i64, u64, mutable pointers, and immutability rules" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Valid i64, u64, pointers, deref, pointer indexing, self-referential struct, mutating pointee via immutable pointer param
    const result = try test_run_sema(alloc,
        \\struct Node {
        \\    value: i64,
        \\    next: *Node,
        \\}
        \\struct Box {
        \\    value: i64,
        \\}
        \\fn mutate_through_pointer(pointer: *i32, buffer: *u8, box_pointer: *Box) *u8 {
        \\    pointer.* = pointer.* + 1;
        \\    buffer[0] = 65;
        \\    box_pointer.*.value = 5000000000;
        \\    return &buffer[1];
        \\}
        \\fn main() {
        \\    var x: i32 = 1;
        \\    var bytes: [2]u8 = "AB";
        \\    var count: u64 = 10000000000;
        \\    var box: Box = @Box{ .value = count as i64 };
        \\    var slot: *u8 = mutate_through_pointer(&x, &bytes[0], &box);
        \\    slot.* = 66;
        \\}
    );

    const node_id = result.lookup_type_by_name("Node").?;
    const node_type = result.get_type(node_id);
    try std.testing.expectEqual(@as(usize, 8), node_type.alignment);
    try std.testing.expectEqual(@as(usize, 16), node_type.size);

    // Reassigning a pointer parameter binding itself is forbidden
    try std.testing.expectError(SemaErr.AssignToImmutable, test_run_sema(alloc,
        \\fn bad(left: *i32, right: *i32) {
        \\    left = right;
        \\}
        \\fn main() {}
    ));

    // Taking a mutable pointer to an immutable const-ref parameter is forbidden
    try std.testing.expectError(SemaErr.AssignToImmutable, test_run_sema(alloc,
        \\fn bad(value: i32) {
        \\    var pointer: *i32 = &value;
        \\}
        \\fn main() {}
    ));

    // Taking address of non-lvalue is forbidden
    try std.testing.expectError(SemaErr.InvalidAddressOfTarget, test_run_sema(alloc,
        \\fn main() {
        \\    var pointer: *i32 = &42;
        \\}
    ));

    // Dereferencing a non-pointer is forbidden
    try std.testing.expectError(SemaErr.NotAPointer, test_run_sema(alloc,
        \\fn main() {
        \\    var value: i32 = 1;
        \\    var other: i32 = value.*;
        \\}
    ));

    // Pointer type mismatch is forbidden
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var byte_value: u8 = 65;
        \\    var pointer: *i32 = &byte_value;
        \\}
    ));

    // Using pointer directly as condition is forbidden
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var value: i32 = 1;
        \\    var pointer: *i32 = &value;
        \\    if pointer {
        \\        #exit(0);
        \\    }
        \\}
    ));
}

test "sema slice types, slicing, coercion, properties, and validation errors" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Valid slice types, recursive struct with []Node, @slice on arrays/slices/pointers, coercion, mutating elements through slice param
    const result = try test_run_sema(alloc,
        \\struct TreeNode {
        \\    value: i32,
        \\    children: []TreeNode,
        \\}
        \\fn fill_slice(items: []u8) []u8 {
        \\    items[0] = 65;
        \\    var count: u64 = items.len;
        \\    var pointer: *u8 = items.ptr;
        \\    return @slice(pointer, 0, count);
        \\}
        \\fn main() {
        \\    var bytes: [5]u8 = "Hello";
        \\    var array_len: u64 = bytes.len;
        \\    var full: []u8 = bytes;
        \\    var sub: []u8 = @slice(bytes, 1, 4);
        \\    var tail: []u8 = @slice(sub, 1, sub.len);
        \\    var head: []u8 = @slice(tail, 0, 1);
        \\    var literal: []u8 = "World";
        \\    var numbers: []i32 = [1, 2, 3];
        \\    var result_slice: []u8 = fill_slice(bytes);
        \\    result_slice[0] = literal[0];
        \\    #write(1, head.ptr, head.len);
        \\    if array_len == 5 and numbers.len == 3 {
        \\        #write(1, full.ptr, full.len);
        \\    }
        \\}
    );

    const tree_id = result.lookup_type_by_name("TreeNode").?;
    const tree_type = result.get_type(tree_id);
    try std.testing.expectEqual(@as(usize, 8), tree_type.alignment);
    try std.testing.expectEqual(@as(usize, 24), tree_type.size);

    // Reassigning slice parameter binding itself is forbidden
    try std.testing.expectError(SemaErr.AssignToImmutable, test_run_sema(alloc,
        \\fn bad(a: []u8, b: []u8) {
        \\    a = b;
        \\}
        \\fn main() {}
    ));

    // Coercing or slicing an immutable array parameter is forbidden
    try std.testing.expectError(SemaErr.AssignToImmutable, test_run_sema(alloc,
        \\fn bad(arr: [3]u8) {
        \\    var s: []u8 = arr;
        \\}
        \\fn main() {}
    ));

    try std.testing.expectError(SemaErr.AssignToImmutable, test_run_sema(alloc,
        \\fn bad(arr: [3]u8) {
        \\    var s: []u8 = @slice(arr, 0, 2);
        \\}
        \\fn main() {}
    ));

    // Assigning to slice .len or .ptr or array .len is forbidden
    try std.testing.expectError(SemaErr.InvalidAssignmentTarget, test_run_sema(alloc,
        \\fn main() {
        \\    var s: []u8 = "hi";
        \\    s.len = 1;
        \\}
    ));

    try std.testing.expectError(SemaErr.InvalidAssignmentTarget, test_run_sema(alloc,
        \\fn main() {
        \\    var s: []u8 = "hi";
        \\    s.ptr = s.ptr;
        \\}
    ));

    try std.testing.expectError(SemaErr.InvalidAssignmentTarget, test_run_sema(alloc,
        \\fn main() {
        \\    var arr: [2]u8 = "hi";
        \\    arr.len = 1;
        \\}
    ));

    // Slicing a non-sliceable type is forbidden
    try std.testing.expectError(SemaErr.InvalidSlice, test_run_sema(alloc,
        \\fn main() {
        \\    var x: i32 = 42;
        \\    var s: []i32 = @slice(x, 0, 1);
        \\}
    ));

    // Constant slice bounds out of range are rejected at compile time
    try std.testing.expectError(SemaErr.IndexOutOfBounds, test_run_sema(alloc,
        \\fn main() {
        \\    var arr: [3]u8 = "abc";
        \\    var s: []u8 = @slice(arr, 0, 4);
        \\}
    ));

    try std.testing.expectError(SemaErr.IndexOutOfBounds, test_run_sema(alloc,
        \\fn main() {
        \\    var arr: [3]u8 = "abc";
        \\    var s: []u8 = @slice(arr, 2, 1);
        \\}
    ));

    try std.testing.expectError(SemaErr.IndexOutOfBounds, test_run_sema(alloc,
        \\fn main() {
        \\    var s: []u8 = "abc";
        \\    var elem: u8 = s[-1];
        \\}
    ));

    // Slice cannot be used as condition
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var s: []u8 = "abc";
        \\    if s {
        \\        #exit(0);
        \\    }
        \\}
    ));

    // Element type mismatch between []u8 and []i32
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var arr: [2]i32 = [1, 2];
        \\    var s: []u8 = arr;
        \\}
    ));
}

test "sema strict integer typing, u64-only indexing, and as-cast validation" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Valid explicit casts, untyped literals, and u64 indexing
    _ = try test_run_sema(alloc,
        \\fn main() {
        \\    var byte_value: u8 = 65;
        \\    var signed32: i32 = byte_value as i32;
        \\    var signed64: i64 = signed32 as i64;
        \\    var unsigned64: u64 = signed64 as u64;
        \\    var back_byte: u8 = unsigned64 as u8;
        \\    var bytes: [3]u8 = "ABC";
        \\    var idx: u64 = 1;
        \\    var b1: u8 = bytes[idx];
        \\    var b2: u8 = bytes[signed32 as u64];
        \\    var sub: []u8 = @slice(bytes, idx, 3);
        \\    var b3: u8 = sub[0];
        \\    #write(1, &b1, 1);
        \\    #write(1, &b2, 1);
        \\    #write(1, &b3, 1);
        \\    #write(1, &back_byte, 1);
        \\}
    );

    // Implicit integer assignment conversions are rejected
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var a: i32 = 65;
        \\    var b: u8 = a;
        \\}
    ));

    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var a: u8 = 65;
        \\    var b: i32 = a;
        \\}
    ));

    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var a: i32 = 1;
        \\    var b: i64 = a;
        \\}
    ));

    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var a: u64 = 1;
        \\    var b: i64 = a;
        \\}
    ));

    // Mixed integer types in arithmetic and comparisons are rejected
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var a: u8 = 1;
        \\    var b: i32 = 2;
        \\    var c: i32 = a + b;
        \\}
    ));

    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var a: i32 = 1;
        \\    var b: u64 = 1;
        \\    var eq: bool = a == b;
        \\}
    ));

    // Array and slice indexing strictly requires u64
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var bytes: [3]u8 = "ABC";
        \\    var idx: i32 = 0;
        \\    var elem: u8 = bytes[idx];
        \\}
    ));

    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var bytes: []u8 = "ABC";
        \\    var idx: u8 = 0;
        \\    var elem: u8 = bytes[idx];
        \\}
    ));

    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var bytes: [3]u8 = "ABC";
        \\    var start: i32 = 0;
        \\    var sub: []u8 = @slice(bytes, start, 2);
        \\}
    ));

    // Untyped integer literals outside destination range are rejected
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var x: u8 = 300;
        \\}
    ));

    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var x: u64 = -1;
        \\}
    ));

    // Unary negate on unsigned integer is rejected
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var x: u64 = 1;
        \\    var y: i64 = -x;
        \\}
    ));

    // 'as' cast requires two numeric types or two pointer types
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var flag: bool = true;
        \\    var x: i32 = flag as i32;
        \\}
    ));

    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var x: i32 = 1;
        \\    var flag: bool = x as bool;
        \\}
    ));

    // Valid pointer-to-pointer cast
    _ = try test_run_sema(alloc,
        \\fn main() {
        \\    var mem: *u8 = #mmap(0, 4096, 3, 34, -1, 0);
        \\    var slice_ptr: *[]u8 = mem as *[]u8;
        \\    var back: *u8 = slice_ptr as *u8;
        \\    #munmap(back, 4096);
        \\}
    );

    // Casting integer to pointer is rejected
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var x: u64 = 0;
        \\    var p: *u8 = x as *u8;
        \\}
    ));
}

test "sema linux syscalls validation" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Valid calls for all supported Linux syscalls, c"..." strings, and zero-initialized vars
    _ = try test_run_sema(alloc,
        \\fn main() {
        \\    var buf: [16]u8;
        \\    var count: u64;
        \\    var fd: i32 = #open(c"examples/helloworld.sub", 0, 0);
        \\    var mem: *u8 = #mmap(0, 4096, 3, 34, -1, 0);
        \\    var read_bytes: i64 = #read(fd, &buf[0], 16);
        \\    var written: i64 = #write(1, mem, count);
        \\    var close_res: i32 = #close(fd);
        \\    var unmap_res: i32 = #munmap(mem, 4096);
        \\    if read_bytes >= 0 and written >= 0 and close_res == 0 and unmap_res == 0 {
        \\        #exit(0);
        \\    }
        \\}
    );

    // Unknown syscall name
    try std.testing.expectError(SemaErr.UnknownSyscall, test_run_sema(alloc,
        \\fn main() {
        \\    #not_a_syscall(1);
        \\}
    ));

    // Wrong argument count
    try std.testing.expectError(SemaErr.ArgumentCountMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    #write(1);
        \\}
    ));

    // Wrong argument type
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var number: i32 = 65;
        \\    #write(1, &number, 1);
        \\}
    ));

    // Assigning void syscall (#exit) to a variable
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    var code: i32 = #exit(0);
        \\}
    ));

    // Using void syscall (#exit) as condition
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() {
        \\    if #exit(0) {}
        \\}
    ));
}

test "sema standard integer primitives (i8, u8, i16, u16, i32, u32, i64, u64)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const result = try test_run_sema(alloc,
        \\struct Packed {
        \\    a: i8,
        \\    b: u16,
        \\    c: i16,
        \\    d: u32,
        \\    e: u64,
        \\}
        \\fn main() {
        \\    var a: i8 = -128;
        \\    var b: u8 = 255;
        \\    var c: i16 = -32768;
        \\    var d: u16 = 65535;
        \\    var e: i32 = -2147483648;
        \\    var f: u32 = 4294967295;
        \\    var g: i64 = -9223372036854775808;
        \\    var h: u64 = 18446744073709551615;
        \\    var neg_a: i8 = -a;
        \\    var neg_c: i16 = -c;
        \\    var cast1: u16 = b as u16;
        \\    var cast2: i32 = neg_c as i32;
        \\    var cast3: u64 = f as u64;
        \\    if neg_a == a and cast1 == 255 and cast2 > 0 and cast3 == 4294967295 and g < 0 and h > 0 and e < 0 and d == 65535 {
        \\        #exit(0);
        \\    }
        \\}
    );

    const packed_id = result.lookup_type_by_name("Packed").?;
    const packed_type = result.get_type(packed_id);
    // a: 0 (size 1, align 1), b: 2 (size 2, align 2), c: 4 (size 2, align 2), d: 8 (size 4, align 4), e: 16 (size 8, align 8) -> total 24
    try std.testing.expectEqual(@as(usize, 8), packed_type.alignment);
    try std.testing.expectEqual(@as(usize, 24), packed_type.size);
    try std.testing.expectEqual(@as(usize, 0), packed_type.kind.struct_.get_field("a").?.offset);
    try std.testing.expectEqual(@as(usize, 2), packed_type.kind.struct_.get_field("b").?.offset);
    try std.testing.expectEqual(@as(usize, 4), packed_type.kind.struct_.get_field("c").?.offset);
    try std.testing.expectEqual(@as(usize, 8), packed_type.kind.struct_.get_field("d").?.offset);
    try std.testing.expectEqual(@as(usize, 16), packed_type.kind.struct_.get_field("e").?.offset);

    // Out-of-range integer literals rejected for each width
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() { var x: i8 = 128; }
    ));
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() { var x: i8 = -129; }
    ));
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() { var x: u16 = 65536; }
    ));
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() { var x: u16 = -1; }
    ));
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() { var x: i16 = 32768; }
    ));
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() { var x: u32 = 4294967296; }
    ));
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() { var x: u32 = -1; }
    ));

    // Strict typing rejects implicit conversions between new integer types
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() { var a: u16 = 1; var b: u32 = a; }
    ));
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() { var a: i8 = 1; var b: i16 = a; }
    ));
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() { var a: u32 = 1; var b: i32 = a; }
    ));

    // Unary negate rejected on unsigned u16 / u32
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() { var a: u16 = 1; var b: u16 = -a; }
    ));
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() { var a: u32 = 1; var b: u32 = -a; }
    ));
}

test "sema floating-point primitives (f32, f64)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const result = try test_run_sema(alloc,
        \\struct Vec {
        \\    tag: u8,
        \\    x: f32,
        \\    y: f64,
        \\}
        \\fn sum(a: f32, b: f32) f32 {
        \\    return a + b;
        \\}
        \\fn main() {
        \\    var a: f32 = 1.5;
        \\    var b: f32 = -3.75;
        \\    var c: f64 = 2.25;
        \\    var d: f64 = sum(a, b) as f64;
        \\    var n: i32 = -3.7 as i32;
        \\    var f: f64 = n as f64;
        \\    if c > 1.0 and d < 0.0 and f == -3.0 {
        \\        #exit(0);
        \\    }
        \\}
    );

    const vec_id = result.lookup_type_by_name("Vec").?;
    const vec_type = result.get_type(vec_id);
    // tag: 0 (size 1, align 1), x: 4 (size 4, align 4), y: 8 (size 8, align 8) -> total 16
    try std.testing.expectEqual(@as(usize, 8), vec_type.alignment);
    try std.testing.expectEqual(@as(usize, 16), vec_type.size);
    try std.testing.expectEqual(@as(usize, 0), vec_type.kind.struct_.get_field("tag").?.offset);
    try std.testing.expectEqual(@as(usize, 4), vec_type.kind.struct_.get_field("x").?.offset);
    try std.testing.expectEqual(@as(usize, 8), vec_type.kind.struct_.get_field("y").?.offset);

    // Strict typing rejects implicit f32/f64 and int/float conversions
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() { var a: f32 = 1.0; var b: f64 = a; }
    ));
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() { var a: f32 = 1; }
    ));
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() { var a: i32 = 1.0; }
    ));
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() { var a: f32 = 1.0; var b: f64 = 2.0; var c: f64 = a + b; }
    ));
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() { var a: f64 = 1.0 + 2; }
    ));

    // Modulo and float conditions are rejected
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() { var a: f64 = 5.0 % 2.0; }
    ));
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn main() { var a: f64 = 1.0; if a { #exit(0); } }
    ));
}

test "sema generics (structs, functions, inference, recursive, @size_of, and errors)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const result = try test_run_sema(alloc,
        \\struct Box<T> {
        \\    value: T,
        \\}
        \\struct Pair<A, B> {
        \\    first: A,
        \\    second: B,
        \\}
        \\struct Node<T> {
        \\    element: T,
        \\    next: *Node<T>,
        \\}
        \\fn swap<T>(a: *T, b: *T) {
        \\    var tmp: T = a.*;
        \\    a.* = b.*;
        \\    b.* = tmp;
        \\}
        \\fn unwrap<T>(b: Box<T>) T {
        \\    return b.value;
        \\}
        \\fn byte_size<T>() u64 {
        \\    return @size_of(T);
        \\}
        \\fn main() {
        \\    var p: Pair<u8, i64> = @Pair<u8, i64>{ .first = 1, .second = 2 };
        \\    var b: Box<i32> = @Box<i32>{ .value = 42 };
        \\    var x: i32 = unwrap(b);
        \\    var y: i32 = 99;
        \\    swap(&x, &y);
        \\    var n: Node<i32>;
        \\    var sz: u64 = byte_size<Pair<u8, i64>>();
        \\    if p.second == 2 and x == 99 and n.element == 0 and sz == 16 {
        \\        #exit(0);
        \\    }
        \\}
    );

    const pair_id = result.lookup_type_by_name("Pair__L_u8__i64_R").?;
    try std.testing.expectEqual(@as(usize, 16), result.get_type(pair_id).size);
    try std.testing.expectEqual(@as(usize, 8), result.get_type(pair_id).alignment);

    const node_id = result.lookup_type_by_name("Node__L_i32_R").?;
    try std.testing.expectEqual(@as(usize, 16), result.get_type(node_id).size);
    try std.testing.expectEqual(@as(usize, 8), result.get_type(node_id).alignment);

    try std.testing.expectEqual(@as(usize, 3), result.monomorphized_fns.items.len);

    // By-value recursive generic struct rejected
    try std.testing.expectError(SemaErr.RecursiveStruct, test_run_sema(alloc,
        \\struct Bad<T> { element: T, next: Bad<T> }
        \\fn main() { var x: Bad<i32>; }
    ));

    // Missing or wrong number of generic type arguments rejected
    try std.testing.expectError(SemaErr.TypeArgCountMismatch, test_run_sema(alloc,
        \\struct Box<T> { value: T }
        \\fn main() { var x: Box; }
    ));
    try std.testing.expectError(SemaErr.TypeArgCountMismatch, test_run_sema(alloc,
        \\struct Box<T> { value: T }
        \\fn main() { var x: Box<i32, u8>; }
    ));
    try std.testing.expectError(SemaErr.TypeArgCountMismatch, test_run_sema(alloc,
        \\fn id<T>(x: T) T { return x; }
        \\fn main() { var x: i32 = id<i32, u8>(1); }
    ));
    try std.testing.expectError(SemaErr.TypeArgCountMismatch, test_run_sema(alloc,
        \\fn id(x: i32) i32 { return x; }
        \\fn main() { var x: i32 = id<i32>(1); }
    ));

    // Uninferrable return-only type parameter requires explicit <T>
    try std.testing.expectError(SemaErr.TypeInferenceFailed, test_run_sema(alloc,
        \\fn byte_size<T>() u64 { return @size_of(T); }
        \\fn main() { var s: u64 = byte_size(); }
    ));

    // Conflicting inferred types rejected
    try std.testing.expectError(SemaErr.TypeMismatch, test_run_sema(alloc,
        \\fn same<T>(a: T, b: T) T { return a; }
        \\fn main() { var a: i32 = 1; var b: i64 = 2; var c: i32 = same(a, b); }
    ));

    // Duplicate type parameter rejected
    try std.testing.expectError(SemaErr.DuplicateType, test_run_sema(alloc,
        \\struct Dup<T, T> { a: T }
        \\fn main() {}
    ));
}
