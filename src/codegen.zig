const std = @import("std");

const ast_pkg = @import("ast.zig");
const types_pkg = @import("type.zig");
const sema_pkg = @import("sema.zig");
const lexer_pkg = @import("lexer.zig");
const parser_pkg = @import("parser.zig");

const Writer = std.Io.Writer;
const Allocator = std.mem.Allocator;
const Lexer = lexer_pkg.Lexer;
const Type = types_pkg.Type;
const TypeId = types_pkg.TypeId;

const Ast = ast_pkg.Ast;
const SourceLocation = ast_pkg.SourceLocation;
const BlockStmt = ast_pkg.BlockStmt;
const Expr = ast_pkg.Expr;
const UnaryExpr = ast_pkg.UnaryExpr;
const BinaryExpr = ast_pkg.BinaryExpr;
const FnDecl = ast_pkg.FnDecl;
const FnCallExpr = ast_pkg.FnCallExpr;
const SyscallExpr = ast_pkg.SyscallExpr;
const IfStmt = ast_pkg.IfStmt;
const WhileStmt = ast_pkg.WhileStmt;
const SliceExpr = ast_pkg.SliceExpr;
const CastExpr = ast_pkg.CastExpr;
const SemaResult = sema_pkg.SemaResult;

const I32_TYPE_ID = sema_pkg.I32_TYPE_ID;
const U8_TYPE_ID = sema_pkg.U8_TYPE_ID;
const BOOL_TYPE_ID = sema_pkg.BOOL_TYPE_ID;
const I64_TYPE_ID = sema_pkg.I64_TYPE_ID;
const U64_TYPE_ID = sema_pkg.U64_TYPE_ID;
const I8_TYPE_ID = sema_pkg.I8_TYPE_ID;
const U16_TYPE_ID = sema_pkg.U16_TYPE_ID;
const I16_TYPE_ID = sema_pkg.I16_TYPE_ID;
const U32_TYPE_ID = sema_pkg.U32_TYPE_ID;
const F32_TYPE_ID = sema_pkg.F32_TYPE_ID;
const F64_TYPE_ID = sema_pkg.F64_TYPE_ID;

const parse = parser_pkg.parse;
const sema = sema_pkg.sema;
const is_untyped_int = sema_pkg.is_untyped_int;
const is_untyped_float = sema_pkg.is_untyped_float;
const is_signed_integer_type = sema_pkg.is_signed_integer_type;
const is_unsigned_integer_type = sema_pkg.is_unsigned_integer_type;
const is_float_type = sema_pkg.is_float_type;
const integer_bit_width = sema_pkg.integer_bit_width;
const lookup_syscall = sema_pkg.lookup_syscall;
const lookup_syscall_type = sema_pkg.lookup_syscall_type;

const SYSCALL_ARG_REGISTERS = [_][]const u8{ "rdi", "rsi", "rdx", "r10", "r8", "r9" };

const assert = std.debug.assert;
const panic = std.debug.panic;

pub fn gen(alloc: Allocator, w: *Writer, ast: Ast, sema_result: SemaResult) !void {
    print(
        w,
        \\.intel_syntax noprefix
        \\.global _start
        \\
        \\.section .rodata
        \\.L_bounds_err_msg:
        \\  .ascii "index out of bounds\n"
        \\.L_cast_err_msg:
        \\  .ascii "invalid cast\n"
        \\
        \\.text
        \\_start:
        \\  call main
        \\  mov eax, 60
        \\  xor edi, edi
        \\  syscall
        \\__bounds_check_fail:
        \\  mov eax, 1
        \\  mov edi, 2
        \\  lea rsi, [rip + .L_bounds_err_msg]
        \\  mov edx, 20
        \\  syscall
        \\  mov eax, 60
        \\  mov edi, 1
        \\  syscall
        \\__cast_check_fail:
        \\  mov eax, 1
        \\  mov edi, 2
        \\  lea rsi, [rip + .L_cast_err_msg]
        \\  mov edx, 13
        \\  syscall
        \\  mov eax, 60
        \\  mov edi, 1
        \\  syscall
        \\
    ,
        .{},
    );

    var label_counter: usize = 0;

    for (ast.decls.items) |decl| {
        switch (decl.kind) {
            .import_decl, .struct_decl => {},
            .fn_decl => |fn_decl| {
                if (fn_decl.signature.type_params.items.len == 0) {
                    try gen_fn(alloc, w, fn_decl, sema_result, &label_counter);
                }
            },
        }
    }

    for (sema_result.monomorphized_fns.items) |fn_decl| {
        try gen_fn(alloc, w, fn_decl, sema_result, &label_counter);
    }
}

const VarStorage = union(enum) {
    local_rbp_minus: usize,
    const_ref_rbp_plus: usize,
};

const Var = struct {
    name: []const u8,
    storage: VarStorage,
    type_id: TypeId,

    pub fn create_local(name: []const u8, offset: usize, type_id: TypeId) Var {
        return .{ .name = name, .storage = .{ .local_rbp_minus = offset }, .type_id = type_id };
    }

    pub fn create_const_ref(name: []const u8, offset: usize, type_id: TypeId) Var {
        return .{ .name = name, .storage = .{ .const_ref_rbp_plus = offset }, .type_id = type_id };
    }
};

const LValue = struct {
    rbp_offset: usize,
    type_id: TypeId,
};

const BaseRegister = enum {
    rbp_minus,
    rsp_plus,
};

const StackLocation = struct {
    base: BaseRegister,
    offset: usize,

    pub fn rbp_minus(offset: usize) StackLocation {
        return .{ .base = .rbp_minus, .offset = offset };
    }

    pub fn rsp_plus(offset: usize) StackLocation {
        return .{ .base = .rsp_plus, .offset = offset };
    }

    pub fn at_byte_offset(self: StackLocation, byte_offset: usize) StackLocation {
        return switch (self.base) {
            .rbp_minus => .{ .base = .rbp_minus, .offset = self.offset - byte_offset },
            .rsp_plus => .{ .base = .rsp_plus, .offset = self.offset + byte_offset },
        };
    }

    pub fn write_operand(self: StackLocation, w: *Writer) void {
        switch (self.base) {
            .rbp_minus => print(w, "[rbp - {}]", .{self.offset}),
            .rsp_plus => print(w, "[rsp + {}]", .{self.offset}),
        }
    }
};

const ReturnDestination = union(enum) {
    stack_location: StackLocation,
    saved_pointer: usize,
};

const VarType = struct {
    name: []const u8,
    type_id: TypeId,
};

const CodegenContext = struct {
    alloc: Allocator,
    sema_result: SemaResult,
    vars: std.ArrayList(Var),
    current_offset: usize,
    label_counter: *usize,
    loop_stack: std.ArrayList(usize),
    fn_name: []const u8,
    return_type_id: ?TypeId,
    return_pointer_rbp_offset: ?usize,

    pub fn next_label_id(self: *CodegenContext) usize {
        const id = self.label_counter.*;
        self.label_counter.* += 1;
        return id;
    }
};

fn lookup_var_type_id(var_types: []const VarType, needle: []const u8) TypeId {
    var index: usize = var_types.len;
    while (index > 0) {
        index -= 1;
        if (std.mem.eql(u8, var_types[index].name, needle)) return var_types[index].type_id;
    }
    panic("var {s} not found in stack size calculation", .{needle});
}

fn resolve_expr_type_id(
    expr: Expr,
    var_types: []const VarType,
    fn_name: []const u8,
    sema_result: SemaResult,
) TypeId {
    return switch (expr.kind) {
        .identifier => |var_name| lookup_var_type_id(var_types, var_name),
        .int_literal => |value| if (value > std.math.maxInt(i64))
            U64_TYPE_ID
        else if (value > std.math.maxInt(i32) or value < std.math.minInt(i32))
            I64_TYPE_ID
        else
            I32_TYPE_ID,
        .float_literal => F64_TYPE_ID,
        .bool_literal => BOOL_TYPE_ID,
        .unary => |unary| switch (unary.operator) {
            .negate => blk: {
                const operand_type_id = resolve_expr_type_id(unary.operand.*, var_types, fn_name, sema_result);
                if (is_untyped_int(unary.operand.*) and operand_type_id == U64_TYPE_ID) {
                    break :blk I64_TYPE_ID;
                }
                break :blk operand_type_id;
            },
            .not_ => BOOL_TYPE_ID,
        },
        .binary => |binary| switch (binary.operator) {
            .add, .subtract, .multiply, .divide, .modulo => {
                const left_untyped = is_untyped_int(binary.left.*) or is_untyped_float(binary.left.*);
                const right_untyped = is_untyped_int(binary.right.*) or is_untyped_float(binary.right.*);
                if (!left_untyped) return resolve_expr_type_id(binary.left.*, var_types, fn_name, sema_result);
                if (!right_untyped) return resolve_expr_type_id(binary.right.*, var_types, fn_name, sema_result);
                if (is_untyped_float(binary.left.*) or is_untyped_float(binary.right.*)) return F64_TYPE_ID;
                const left_type_id = resolve_expr_type_id(binary.left.*, var_types, fn_name, sema_result);
                const right_type_id = resolve_expr_type_id(binary.right.*, var_types, fn_name, sema_result);
                if (left_type_id == U64_TYPE_ID or right_type_id == U64_TYPE_ID) return U64_TYPE_ID;
                if (left_type_id == I64_TYPE_ID or right_type_id == I64_TYPE_ID) return I64_TYPE_ID;
                return I32_TYPE_ID;
            },
            else => BOOL_TYPE_ID,
        },
        .fn_call => |fn_call| {
            const target_fn_name = sema_result.resolve_fn_call_name(fn_name, expr.location, fn_call.name);
            const fn_sign = sema_result.lookup_fn_by_name(target_fn_name) orelse
                panic("function {s} not found in codegen", .{target_fn_name});
            const return_type = fn_sign.return_type orelse
                panic("void function in value expression", .{});
            return sema_result.resolve_type_expr(return_type) orelse
                panic("return type not found in codegen", .{});
        },
        .syscall => |syscall_expr| {
            const spec = lookup_syscall(syscall_expr.name) orelse
                panic("syscall #{s} not found in codegen", .{syscall_expr.name});
            const return_type = spec.return_type orelse
                panic("void syscall in value expression", .{});
            return lookup_syscall_type(sema_result, return_type);
        },
        .struct_init => |struct_init| sema_result.resolve_struct_init_type_id(struct_init) orelse
            panic("struct {s} not found in codegen", .{struct_init.type_name}),
        .field_access => |field_access| {
            const base_type_id = resolve_expr_type_id(field_access.object.*, var_types, fn_name, sema_result);
            const base_type = sema_result.get_type(base_type_id);
            return switch (base_type.kind) {
                .struct_ => |struct_type| {
                    const field = struct_type.get_field(field_access.field) orelse
                        panic("field {s} not found on struct {s}", .{ field_access.field, base_type.name });
                    return field.type_id;
                },
                .slice => |slice_type| {
                    if (std.mem.eql(u8, field_access.field, "ptr")) {
                        return sema_result.lookup_pointer_type(slice_type.element_type_id) orelse
                            panic("slice pointer type not found in codegen", .{});
                    }
                    if (std.mem.eql(u8, field_access.field, "len")) {
                        return U64_TYPE_ID;
                    }
                    panic("property {s} not found on slice {s}", .{ field_access.field, base_type.name });
                },
                .array => {
                    if (std.mem.eql(u8, field_access.field, "len")) {
                        return U64_TYPE_ID;
                    }
                    panic("property {s} not found on array {s}", .{ field_access.field, base_type.name });
                },
                else => panic("field_access on unsupported type {s}", .{base_type.name}),
            };
        },
        .index_access => |index_access| {
            const base_type_id = resolve_expr_type_id(index_access.object.*, var_types, fn_name, sema_result);
            const base_type = sema_result.get_type(base_type_id);
            return switch (base_type.kind) {
                .array => |array_type| array_type.element_type_id,
                .slice => |slice_type| slice_type.element_type_id,
                .pointer => |pointer_type| pointer_type.pointee_type_id,
                else => panic("index_access on non-array/non-slice/non-pointer type {s}", .{base_type.name}),
            };
        },
        .slice_expr => |slice_expr| {
            const base_type_id = resolve_expr_type_id(slice_expr.object.*, var_types, fn_name, sema_result);
            const base_type = sema_result.get_type(base_type_id);
            return switch (base_type.kind) {
                .array => |array_type| sema_result.lookup_slice_type(array_type.element_type_id) orelse
                    panic("slice type not found in codegen", .{}),
                .slice => base_type_id,
                .pointer => |pointer_type| sema_result.lookup_slice_type(pointer_type.pointee_type_id) orelse
                    panic("slice type not found in codegen", .{}),
                else => panic("slice_expr on unsupported type {s}", .{base_type.name}),
            };
        },
        .c_string_literal => sema_result.lookup_pointer_type(U8_TYPE_ID) orelse
            panic("*u8 type not found in codegen", .{}),
        .cast => |cast_expr| sema_result.resolve_type_expr(cast_expr.target_type) orelse
            panic("cast target type not found in codegen", .{}),
        .size_of => U64_TYPE_ID,
        .address_of => |address_of| {
            const operand_type_id = resolve_expr_type_id(address_of.operand.*, var_types, fn_name, sema_result);
            return sema_result.lookup_pointer_type(operand_type_id) orelse
                panic("pointer type not found in codegen", .{});
        },
        .deref => |deref| {
            const operand_type_id = resolve_expr_type_id(deref.operand.*, var_types, fn_name, sema_result);
            const operand_type = sema_result.get_type(operand_type_id);
            return operand_type.kind.pointer.pointee_type_id;
        },
        else => panic("resolve_expr_type_id called on {}", .{std.meta.activeTag(expr.kind)}),
    };
}

fn resolve_context_expr_type_id(context: *const CodegenContext, expr: Expr) TypeId {
    return switch (expr.kind) {
        .identifier => |var_name| (get_var(context.vars.items, var_name) orelse
            panic("var {s} not found in codegen", .{var_name})).type_id,
        .int_literal => |value| if (value > std.math.maxInt(i64))
            U64_TYPE_ID
        else if (value > std.math.maxInt(i32) or value < std.math.minInt(i32))
            I64_TYPE_ID
        else
            I32_TYPE_ID,
        .float_literal => F64_TYPE_ID,
        .bool_literal => BOOL_TYPE_ID,
        .unary => |unary| switch (unary.operator) {
            .negate => blk: {
                const operand_type_id = resolve_context_expr_type_id(context, unary.operand.*);
                if (is_untyped_int(unary.operand.*) and operand_type_id == U64_TYPE_ID) {
                    break :blk I64_TYPE_ID;
                }
                break :blk operand_type_id;
            },
            .not_ => BOOL_TYPE_ID,
        },
        .binary => |binary| switch (binary.operator) {
            .add, .subtract, .multiply, .divide, .modulo => {
                const left_untyped = is_untyped_int(binary.left.*) or is_untyped_float(binary.left.*);
                const right_untyped = is_untyped_int(binary.right.*) or is_untyped_float(binary.right.*);
                if (!left_untyped) return resolve_context_expr_type_id(context, binary.left.*);
                if (!right_untyped) return resolve_context_expr_type_id(context, binary.right.*);
                if (is_untyped_float(binary.left.*) or is_untyped_float(binary.right.*)) return F64_TYPE_ID;
                const left_type_id = resolve_context_expr_type_id(context, binary.left.*);
                const right_type_id = resolve_context_expr_type_id(context, binary.right.*);
                if (left_type_id == U64_TYPE_ID or right_type_id == U64_TYPE_ID) return U64_TYPE_ID;
                if (left_type_id == I64_TYPE_ID or right_type_id == I64_TYPE_ID) return I64_TYPE_ID;
                return I32_TYPE_ID;
            },
            else => BOOL_TYPE_ID,
        },
        .fn_call => |fn_call| {
            const target_fn_name = context.sema_result.resolve_fn_call_name(
                context.fn_name,
                expr.location,
                fn_call.name,
            );
            const fn_sign = context.sema_result.lookup_fn_by_name(target_fn_name) orelse
                panic("function {s} not found in codegen", .{target_fn_name});
            const return_type = fn_sign.return_type orelse
                panic("void function in value expression", .{});
            return context.sema_result.resolve_type_expr(return_type) orelse
                panic("return type not found in codegen", .{});
        },
        .syscall => |syscall_expr| {
            const spec = lookup_syscall(syscall_expr.name) orelse
                panic("syscall #{s} not found in codegen", .{syscall_expr.name});
            const return_type = spec.return_type orelse
                panic("void syscall in value expression", .{});
            return lookup_syscall_type(context.sema_result, return_type);
        },
        .struct_init => |struct_init| context.sema_result.resolve_struct_init_type_id(struct_init) orelse
            panic("struct {s} not found in codegen", .{struct_init.type_name}),
        .field_access => |field_access| {
            const base_type_id = resolve_context_expr_type_id(context, field_access.object.*);
            const base_type = context.sema_result.get_type(base_type_id);
            return switch (base_type.kind) {
                .struct_ => |struct_type| {
                    const field = struct_type.get_field(field_access.field) orelse
                        panic("field {s} not found on struct {s}", .{ field_access.field, base_type.name });
                    return field.type_id;
                },
                .slice => |slice_type| {
                    if (std.mem.eql(u8, field_access.field, "ptr")) {
                        return context.sema_result.lookup_pointer_type(slice_type.element_type_id) orelse
                            panic("slice pointer type not found in codegen", .{});
                    }
                    if (std.mem.eql(u8, field_access.field, "len")) {
                        return U64_TYPE_ID;
                    }
                    panic("property {s} not found on slice {s}", .{ field_access.field, base_type.name });
                },
                .array => {
                    if (std.mem.eql(u8, field_access.field, "len")) {
                        return U64_TYPE_ID;
                    }
                    panic("property {s} not found on array {s}", .{ field_access.field, base_type.name });
                },
                else => panic("field_access on unsupported type {s}", .{base_type.name}),
            };
        },
        .index_access => |index_access| {
            const base_type_id = resolve_context_expr_type_id(context, index_access.object.*);
            const base_type = context.sema_result.get_type(base_type_id);
            return switch (base_type.kind) {
                .array => |array_type| array_type.element_type_id,
                .slice => |slice_type| slice_type.element_type_id,
                .pointer => |pointer_type| pointer_type.pointee_type_id,
                else => panic("index_access on non-array/non-slice/non-pointer type {s}", .{base_type.name}),
            };
        },
        .slice_expr => |slice_expr| {
            const base_type_id = resolve_context_expr_type_id(context, slice_expr.object.*);
            const base_type = context.sema_result.get_type(base_type_id);
            return switch (base_type.kind) {
                .array => |array_type| context.sema_result.lookup_slice_type(array_type.element_type_id) orelse
                    panic("slice type not found in codegen", .{}),
                .slice => base_type_id,
                .pointer => |pointer_type| context.sema_result.lookup_slice_type(pointer_type.pointee_type_id) orelse
                    panic("slice type not found in codegen", .{}),
                else => panic("slice_expr on unsupported type {s}", .{base_type.name}),
            };
        },
        .c_string_literal => context.sema_result.lookup_pointer_type(U8_TYPE_ID) orelse
            panic("*u8 type not found in codegen", .{}),
        .cast => |cast_expr| context.sema_result.resolve_type_expr(cast_expr.target_type) orelse
            panic("cast target type not found in codegen", .{}),
        .size_of => U64_TYPE_ID,
        .address_of => |address_of| {
            const operand_type_id = resolve_context_expr_type_id(context, address_of.operand.*);
            return context.sema_result.lookup_pointer_type(operand_type_id) orelse
                panic("pointer type not found in codegen", .{});
        },
        .deref => |deref| {
            const operand_type_id = resolve_context_expr_type_id(context, deref.operand.*);
            const operand_type = context.sema_result.get_type(operand_type_id);
            return operand_type.kind.pointer.pointee_type_id;
        },
        else => panic("resolve_context_expr_type_id called on {}", .{std.meta.activeTag(expr.kind)}),
    };
}

fn is_lvalue_expr(expr: Expr, var_types: []const VarType, fn_name: []const u8, sema_result: SemaResult) bool {
    return switch (expr.kind) {
        .identifier, .deref => true,
        .field_access => |field_access| {
            if (!is_lvalue_expr(field_access.object.*, var_types, fn_name, sema_result)) return false;
            const object_type_id = resolve_expr_type_id(field_access.object.*, var_types, fn_name, sema_result);
            return sema_result.get_type(object_type_id).kind == .struct_;
        },
        .index_access => |index_access| {
            if (is_lvalue_expr(index_access.object.*, var_types, fn_name, sema_result)) return true;
            const object_type_id = resolve_expr_type_id(index_access.object.*, var_types, fn_name, sema_result);
            const kind = sema_result.get_type(object_type_id).kind;
            return kind == .pointer or kind == .slice;
        },
        else => false,
    };
}

fn is_context_lvalue_expr(context: *const CodegenContext, expr: Expr) bool {
    return switch (expr.kind) {
        .identifier, .deref => true,
        .field_access => |field_access| {
            if (!is_context_lvalue_expr(context, field_access.object.*)) return false;
            const object_type_id = resolve_context_expr_type_id(context, field_access.object.*);
            return context.sema_result.get_type(object_type_id).kind == .struct_;
        },
        .index_access => |index_access| {
            if (is_context_lvalue_expr(context, index_access.object.*)) return true;
            const object_type_id = resolve_context_expr_type_id(context, index_access.object.*);
            const kind = context.sema_result.get_type(object_type_id).kind;
            return kind == .pointer or kind == .slice;
        },
        else => false,
    };
}

fn can_pass_directly_by_const_ref(
    expr: Expr,
    parameter_type_id: TypeId,
    var_types: []const VarType,
    fn_name: []const u8,
    sema_result: SemaResult,
) bool {
    if (!is_lvalue_expr(expr, var_types, fn_name, sema_result)) return false;
    return resolve_expr_type_id(expr, var_types, fn_name, sema_result) == parameter_type_id;
}

fn calculate_slice_expr_stack_size(
    slice_expr: SliceExpr,
    var_types: []const VarType,
    fn_name: []const u8,
    sema_result: SemaResult,
    start_offset: usize,
) usize {
    var current = start_offset;
    const base_type_id = resolve_expr_type_id(slice_expr.object.*, var_types, fn_name, sema_result);
    const base_type = sema_result.get_type(base_type_id);
    switch (base_type.kind) {
        .array => {
            if (is_lvalue_expr(slice_expr.object.*, var_types, fn_name, sema_result)) {
                current = calculate_lvalue_address_stack_size(slice_expr.object.*, var_types, fn_name, sema_result, current);
            } else {
                current = std.mem.alignForward(usize, current + base_type.size, base_type.alignment);
                current = calculate_store_expr_stack_size(
                    slice_expr.object.*,
                    base_type_id,
                    var_types,
                    fn_name,
                    sema_result,
                    current,
                );
            }
        },
        .slice => {
            current = calculate_slice_value_stack_size(slice_expr.object.*, var_types, fn_name, sema_result, current);
        },
        .pointer => {
            current = calculate_rax_expr_stack_size(slice_expr.object.*, var_types, fn_name, sema_result, current);
        },
        else => {},
    }
    current = calculate_rax_expr_stack_size(slice_expr.start.*, var_types, fn_name, sema_result, current);
    current = calculate_rax_expr_stack_size(slice_expr.end.*, var_types, fn_name, sema_result, current);
    return current;
}

fn calculate_slice_value_stack_size(
    expr: Expr,
    var_types: []const VarType,
    fn_name: []const u8,
    sema_result: SemaResult,
    start_offset: usize,
) usize {
    if (is_lvalue_expr(expr, var_types, fn_name, sema_result)) {
        return calculate_lvalue_address_stack_size(expr, var_types, fn_name, sema_result, start_offset);
    }
    return switch (expr.kind) {
        .slice_expr => |slice_expr| calculate_slice_expr_stack_size(slice_expr, var_types, fn_name, sema_result, start_offset),
        .fn_call => |fn_call| {
            var current = std.mem.alignForward(usize, start_offset + 16, 8);
            current = calculate_fn_call_args_stack_size(fn_call, expr.location, var_types, fn_name, sema_result, current);
            return current;
        },
        else => start_offset,
    };
}

fn calculate_lvalue_address_stack_size(
    expr: Expr,
    var_types: []const VarType,
    fn_name: []const u8,
    sema_result: SemaResult,
    start_offset: usize,
) usize {
    var current = start_offset;
    switch (expr.kind) {
        .identifier => {},
        .deref => |deref| {
            current = calculate_rax_expr_stack_size(deref.operand.*, var_types, fn_name, sema_result, current);
        },
        .field_access => |field_access| {
            current = calculate_lvalue_address_stack_size(field_access.object.*, var_types, fn_name, sema_result, current);
        },
        .index_access => |index_access| {
            const base_type_id = resolve_expr_type_id(index_access.object.*, var_types, fn_name, sema_result);
            switch (sema_result.get_type(base_type_id).kind) {
                .pointer => {
                    current = calculate_rax_expr_stack_size(index_access.object.*, var_types, fn_name, sema_result, current);
                    if (index_access.index.kind != .int_literal) {
                        current = calculate_rax_expr_stack_size(index_access.index.*, var_types, fn_name, sema_result, current);
                    }
                },
                .slice => {
                    current = calculate_slice_value_stack_size(index_access.object.*, var_types, fn_name, sema_result, current);
                    current = calculate_rax_expr_stack_size(index_access.index.*, var_types, fn_name, sema_result, current);
                },
                else => {
                    current = calculate_lvalue_address_stack_size(index_access.object.*, var_types, fn_name, sema_result, current);
                    if (index_access.index.kind != .int_literal) {
                        current = calculate_rax_expr_stack_size(index_access.index.*, var_types, fn_name, sema_result, current);
                    }
                },
            }
        },
        else => {},
    }
    return current;
}

fn calculate_fn_call_args_stack_size(
    fn_call: FnCallExpr,
    call_location: SourceLocation,
    var_types: []const VarType,
    fn_name: []const u8,
    sema_result: SemaResult,
    start_offset: usize,
) usize {
    var current = start_offset;
    const target_fn_name = sema_result.resolve_fn_call_name(fn_name, call_location, fn_call.name);
    const fn_sign = sema_result.lookup_fn_by_name(target_fn_name) orelse
        panic("function {s} not found in codegen", .{target_fn_name});

    for (fn_call.args.items, fn_sign.args.items) |argument_expr, parameter| {
        const parameter_type_id = sema_result.resolve_type_expr(parameter.type_) orelse
            panic("parameter type not found in codegen", .{});
        if (can_pass_directly_by_const_ref(argument_expr, parameter_type_id, var_types, fn_name, sema_result)) {
            current = calculate_lvalue_address_stack_size(argument_expr, var_types, fn_name, sema_result, current);
        } else {
            const parameter_type = sema_result.get_type(parameter_type_id);
            current = std.mem.alignForward(usize, current + parameter_type.size, parameter_type.alignment);
            current = calculate_store_expr_stack_size(
                argument_expr,
                parameter_type_id,
                var_types,
                fn_name,
                sema_result,
                current,
            );
        }
    }
    return current;
}

fn calculate_rax_expr_stack_size(
    expr: Expr,
    var_types: []const VarType,
    fn_name: []const u8,
    sema_result: SemaResult,
    start_offset: usize,
) usize {
    var current = start_offset;
    switch (expr.kind) {
        .int_literal, .float_literal, .bool_literal, .string_literal, .struct_init, .array_init, .slice_expr, .size_of => {},
        .c_string_literal => |string_bytes| {
            current = std.mem.alignForward(usize, current + string_bytes.len + 1, 1);
        },
        .field_access => |field_access| {
            const base_type_id = resolve_expr_type_id(field_access.object.*, var_types, fn_name, sema_result);
            switch (sema_result.get_type(base_type_id).kind) {
                .struct_ => {
                    current = calculate_lvalue_address_stack_size(expr, var_types, fn_name, sema_result, current);
                },
                .slice => {
                    current = calculate_slice_value_stack_size(field_access.object.*, var_types, fn_name, sema_result, current);
                },
                .array => {},
                else => {},
            }
        },
        .identifier, .index_access, .deref => {
            current = calculate_lvalue_address_stack_size(expr, var_types, fn_name, sema_result, current);
        },
        .address_of => |address_of| {
            current = calculate_lvalue_address_stack_size(address_of.operand.*, var_types, fn_name, sema_result, current);
        },
        .unary => |unary| {
            current = calculate_rax_expr_stack_size(unary.operand.*, var_types, fn_name, sema_result, current);
        },
        .cast => |cast_expr| {
            current = calculate_rax_expr_stack_size(cast_expr.operand.*, var_types, fn_name, sema_result, current);
        },
        .binary => |binary| {
            current = calculate_rax_expr_stack_size(binary.left.*, var_types, fn_name, sema_result, current);
            current = calculate_rax_expr_stack_size(binary.right.*, var_types, fn_name, sema_result, current);
        },
        .fn_call => |fn_call| {
            const target_fn_name = sema_result.resolve_fn_call_name(fn_name, expr.location, fn_call.name);
            const fn_sign = sema_result.lookup_fn_by_name(target_fn_name) orelse
                panic("function {s} not found in codegen", .{target_fn_name});
            if (fn_sign.return_type) |return_type_expr| {
                const return_type_id = sema_result.resolve_type_expr(return_type_expr) orelse
                    panic("return type not found in codegen", .{});
                const return_type = sema_result.get_type(return_type_id);
                current = std.mem.alignForward(usize, current + return_type.size, return_type.alignment);
            }
            current = calculate_fn_call_args_stack_size(fn_call, expr.location, var_types, fn_name, sema_result, current);
        },
        .syscall => |syscall_expr| {
            for (syscall_expr.args.items) |argument_expr| {
                current = calculate_rax_expr_stack_size(argument_expr, var_types, fn_name, sema_result, current);
            }
        },
    }
    return current;
}

fn calculate_store_expr_stack_size(
    expr: Expr,
    destination_type_id: TypeId,
    var_types: []const VarType,
    fn_name: []const u8,
    sema_result: SemaResult,
    start_offset: usize,
) usize {
    var current = start_offset;
    const destination_type = sema_result.get_type(destination_type_id);
    switch (expr.kind) {
        .int_literal, .float_literal, .bool_literal, .size_of => {},
        .string_literal => |string_bytes| {
            if (destination_type.kind == .slice) {
                current = std.mem.alignForward(usize, current + string_bytes.len + 1, 1);
            }
        },
        .c_string_literal => |string_bytes| {
            current = std.mem.alignForward(usize, current + string_bytes.len + 1, 1);
        },
        .struct_init => |struct_init| {
            const struct_type = destination_type.kind.struct_;
            for (struct_init.fields.items) |field_init| {
                const struct_field = struct_type.get_field(field_init.name) orelse
                    panic("field {s} not found in struct {s}", .{ field_init.name, struct_type.name });
                current = calculate_store_expr_stack_size(
                    field_init.value,
                    struct_field.type_id,
                    var_types,
                    fn_name,
                    sema_result,
                    current,
                );
            }
        },
        .array_init => |array_init| {
            switch (destination_type.kind) {
                .array => |array_type| {
                    for (array_init.elements.items) |element| {
                        current = calculate_store_expr_stack_size(
                            element,
                            array_type.element_type_id,
                            var_types,
                            fn_name,
                            sema_result,
                            current,
                        );
                    }
                },
                .slice => |slice_type| {
                    const element_type = sema_result.get_type(slice_type.element_type_id);
                    const total_size = element_type.size * array_init.elements.items.len;
                    if (total_size > 0) {
                        current = std.mem.alignForward(usize, current + total_size, element_type.alignment);
                    }
                    for (array_init.elements.items) |element| {
                        current = calculate_store_expr_stack_size(
                            element,
                            slice_type.element_type_id,
                            var_types,
                            fn_name,
                            sema_result,
                            current,
                        );
                    }
                },
                else => {},
            }
        },
        .slice_expr => |slice_expr| {
            current = calculate_slice_expr_stack_size(slice_expr, var_types, fn_name, sema_result, current);
        },
        .field_access => |field_access| {
            const base_type_id = resolve_expr_type_id(field_access.object.*, var_types, fn_name, sema_result);
            switch (sema_result.get_type(base_type_id).kind) {
                .struct_ => {
                    current = calculate_lvalue_address_stack_size(expr, var_types, fn_name, sema_result, current);
                },
                .slice => {
                    current = calculate_slice_value_stack_size(field_access.object.*, var_types, fn_name, sema_result, current);
                },
                .array => {},
                else => {},
            }
        },
        .identifier, .index_access, .deref => {
            current = calculate_lvalue_address_stack_size(expr, var_types, fn_name, sema_result, current);
        },
        .address_of => |address_of| {
            current = calculate_lvalue_address_stack_size(address_of.operand.*, var_types, fn_name, sema_result, current);
        },
        .unary, .binary, .cast, .syscall => {
            current = calculate_rax_expr_stack_size(expr, var_types, fn_name, sema_result, current);
        },
        .fn_call => |fn_call| {
            const target_fn_name = sema_result.resolve_fn_call_name(fn_name, expr.location, fn_call.name);
            const fn_sign = sema_result.lookup_fn_by_name(target_fn_name) orelse
                panic("function {s} not found in codegen", .{target_fn_name});
            const callee_return_type_id = if (fn_sign.return_type) |return_type_expr|
                sema_result.resolve_type_expr(return_type_expr) orelse
                    panic("return type not found in codegen", .{})
            else
                panic("void function called in store expression", .{});
            const callee_return_type = sema_result.get_type(callee_return_type_id);
            if (callee_return_type_id == destination_type_id) {
                current = calculate_fn_call_args_stack_size(fn_call, expr.location, var_types, fn_name, sema_result, current);
            } else if (destination_type.kind == .slice and callee_return_type.kind == .array) {
                current = std.mem.alignForward(usize, current + callee_return_type.size, callee_return_type.alignment);
                current = calculate_fn_call_args_stack_size(fn_call, expr.location, var_types, fn_name, sema_result, current);
            } else {
                current = calculate_rax_expr_stack_size(expr, var_types, fn_name, sema_result, current);
            }
        },
    }
    return current;
}

fn calculate_block_stack_size(
    alloc: Allocator,
    block: BlockStmt,
    var_types: *std.ArrayList(VarType),
    fn_name: []const u8,
    sema_result: SemaResult,
    return_type_id: ?TypeId,
    start_offset: usize,
) error{OutOfMemory}!usize {
    const saved_len = var_types.items.len;
    defer var_types.items.len = saved_len;

    var current = start_offset;
    for (block.stmts.items) |stmt| {
        switch (stmt.kind) {
            .var_decl => |var_decl| {
                const type_id = sema_result.resolve_type_expr(var_decl.type_) orelse
                    panic("type not found in codegen", .{});
                const type_ = sema_result.get_type(type_id);
                current = std.mem.alignForward(usize, current + type_.size, type_.alignment);
                if (var_decl.value) |value_expr| {
                    current = calculate_store_expr_stack_size(
                        value_expr,
                        type_id,
                        var_types.items,
                        fn_name,
                        sema_result,
                        current,
                    );
                }
                try var_types.append(alloc, .{ .name = var_decl.name, .type_id = type_id });
            },
            .if_ => |if_stmt| {
                current = calculate_rax_expr_stack_size(if_stmt.condition, var_types.items, fn_name, sema_result, current);
                current = try calculate_block_stack_size(
                    alloc,
                    if_stmt.then_body,
                    var_types,
                    fn_name,
                    sema_result,
                    return_type_id,
                    current,
                );
                for (if_stmt.else_if_branches.items) |branch| {
                    current = calculate_rax_expr_stack_size(branch.condition, var_types.items, fn_name, sema_result, current);
                    current = try calculate_block_stack_size(
                        alloc,
                        branch.body,
                        var_types,
                        fn_name,
                        sema_result,
                        return_type_id,
                        current,
                    );
                }
                if (if_stmt.else_body) |else_body| {
                    current = try calculate_block_stack_size(
                        alloc,
                        else_body,
                        var_types,
                        fn_name,
                        sema_result,
                        return_type_id,
                        current,
                    );
                }
            },
            .return_ => |maybe_value| {
                if (maybe_value) |value| {
                    const resolved_return_type_id = return_type_id orelse
                        panic("return value in void function in codegen", .{});
                    current = calculate_store_expr_stack_size(
                        value,
                        resolved_return_type_id,
                        var_types.items,
                        fn_name,
                        sema_result,
                        current,
                    );
                }
            },
            .while_ => |while_stmt| {
                current = calculate_rax_expr_stack_size(while_stmt.condition, var_types.items, fn_name, sema_result, current);
                current = try calculate_block_stack_size(
                    alloc,
                    while_stmt.body,
                    var_types,
                    fn_name,
                    sema_result,
                    return_type_id,
                    current,
                );
            },
            .break_, .continue_ => {},
            .expr_stmt => |expr| {
                switch (expr.kind) {
                    .fn_call => |fn_call| {
                        current = calculate_fn_call_args_stack_size(fn_call, expr.location, var_types.items, fn_name, sema_result, current);
                    },
                    .slice_expr => |slice_expr| {
                        current = calculate_slice_expr_stack_size(slice_expr, var_types.items, fn_name, sema_result, current);
                    },
                    .unary, .binary, .cast, .syscall, .address_of, .deref => {
                        current = calculate_rax_expr_stack_size(expr, var_types.items, fn_name, sema_result, current);
                    },
                    else => {},
                }
            },
            .assign => |assign| {
                current = calculate_lvalue_address_stack_size(assign.lvalue, var_types.items, fn_name, sema_result, current);
                const target_type_id = resolve_expr_type_id(assign.lvalue, var_types.items, fn_name, sema_result);
                current = calculate_store_expr_stack_size(
                    assign.rvalue,
                    target_type_id,
                    var_types.items,
                    fn_name,
                    sema_result,
                    current,
                );
            },
        }
    }
    return current;
}

fn gen_fn(
    alloc: Allocator,
    w: *Writer,
    fn_decl: FnDecl,
    sema_result: SemaResult,
    label_counter: *usize,
) !void {
    print(w, "{s}:\n", .{fn_decl.signature.name});

    const prelude =
        \\  push rbp
        \\  mov rbp, rsp
        \\
    ;
    print(w, "{s}", .{prelude});

    const return_type_id: ?TypeId = if (fn_decl.signature.return_type) |return_type|
        sema_result.resolve_type_expr(return_type) orelse panic("return type not found in codegen", .{})
    else
        null;

    var initial_offset: usize = 0;
    if (return_type_id != null) {
        initial_offset = std.mem.alignForward(usize, initial_offset + 8, 8);
    }

    var var_types: std.ArrayList(VarType) = .empty;
    defer var_types.deinit(alloc);
    for (fn_decl.signature.args.items) |parameter| {
        const parameter_type_id = sema_result.resolve_type_expr(parameter.type_) orelse
            panic("parameter type not found in codegen", .{});
        try var_types.append(alloc, .{ .name = parameter.name, .type_id = parameter_type_id });
    }

    const raw_stack_size = try calculate_block_stack_size(
        alloc,
        fn_decl.body,
        &var_types,
        fn_decl.signature.name,
        sema_result,
        return_type_id,
        initial_offset,
    );
    const stack_size = std.mem.alignForward(usize, raw_stack_size, 16);
    if (stack_size > 0) {
        print(w, "  sub rsp, {}\n", .{stack_size});
    }

    var context: CodegenContext = .{
        .alloc = alloc,
        .sema_result = sema_result,
        .vars = .empty,
        .current_offset = 0,
        .label_counter = label_counter,
        .loop_stack = .empty,
        .fn_name = fn_decl.signature.name,
        .return_type_id = return_type_id,
        .return_pointer_rbp_offset = null,
    };
    defer context.vars.deinit(alloc);
    defer context.loop_stack.deinit(alloc);

    if (return_type_id != null) {
        const pointer_offset = std.mem.alignForward(usize, context.current_offset + 8, 8);
        context.current_offset = pointer_offset;
        context.return_pointer_rbp_offset = pointer_offset;
        print(w, "  mov qword ptr [rbp - {}], rdi\n", .{pointer_offset});
    }

    for (fn_decl.signature.args.items, 0..) |parameter, index| {
        const parameter_type_id = sema_result.resolve_type_expr(parameter.type_) orelse
            panic("parameter type not found in codegen", .{});
        try context.vars.append(
            alloc,
            Var.create_const_ref(parameter.name, 16 + index * 8, parameter_type_id),
        );
    }

    try gen_block(&context, w, fn_decl.body);
    assert(context.current_offset == raw_stack_size);

    print(w, ".L_fn_epilogue_{s}:\n", .{fn_decl.signature.name});
    const teardown =
        \\  mov rsp, rbp
        \\  pop rbp
        \\  ret
        \\
    ;
    print(w, "{s}", .{teardown});
}

fn gen_block(context: *CodegenContext, w: *Writer, block: BlockStmt) error{OutOfMemory}!void {
    const saved_vars_len = context.vars.items.len;
    defer context.vars.items.len = saved_vars_len;

    for (block.stmts.items) |stmt| {
        switch (stmt.kind) {
            .var_decl => |var_decl| {
                const type_id = context.sema_result.resolve_type_expr(var_decl.type_) orelse
                    panic("type not found in codegen", .{});
                const type_ = context.sema_result.get_type(type_id);
                const new_offset = std.mem.alignForward(
                    usize,
                    context.current_offset + type_.size,
                    type_.alignment,
                );
                context.current_offset = new_offset;

                if (var_decl.value) |value_expr| {
                    try gen_store_expr_at(
                        context,
                        w,
                        StackLocation.rbp_minus(new_offset),
                        type_id,
                        value_expr,
                    );
                } else {
                    gen_zero_bytes(w, StackLocation.rbp_minus(new_offset), type_.size);
                }

                try context.vars.append(
                    context.alloc,
                    Var.create_local(var_decl.name, new_offset, type_id),
                );
            },
            .expr_stmt => |expr| {
                switch (expr.kind) {
                    .fn_call => |fn_call| try gen_fn_call_expr(context, w, fn_call, expr.location, null),
                    .slice_expr => |slice_expr| try gen_slice_expr_to_rax_rdx(context, w, slice_expr),
                    .syscall => try gen_expr_to_rax(context, w, expr),
                    .unary, .binary, .cast, .address_of, .deref => {
                        const expr_type_id = resolve_context_expr_type_id(context, expr);
                        if (is_float_type(expr_type_id)) {
                            try gen_float_expr_to_xmm0(context, w, expr, expr_type_id);
                        } else {
                            try gen_expr_to_rax(context, w, expr);
                        }
                    },
                    .int_literal, .float_literal, .bool_literal, .string_literal, .c_string_literal, .identifier, .struct_init, .field_access, .array_init, .index_access, .size_of => panic(
                        "panic with {}",
                        .{std.meta.activeTag(expr.kind)},
                    ),
                }
            },
            .if_ => |if_stmt| {
                try gen_if_stmt(context, w, if_stmt);
            },
            .while_ => |while_stmt| {
                try gen_while_stmt(context, w, while_stmt);
            },
            .break_ => {
                const loop_id = context.loop_stack.items[context.loop_stack.items.len - 1];
                print(w, "  jmp .L_while_end_{}\n", .{loop_id});
            },
            .continue_ => {
                const loop_id = context.loop_stack.items[context.loop_stack.items.len - 1];
                print(w, "  jmp .L_while_start_{}\n", .{loop_id});
            },
            .assign => |assign| {
                if (try_resolve_static_lvalue(context, assign.lvalue)) |target| {
                    try gen_store_expr_at(
                        context,
                        w,
                        StackLocation.rbp_minus(target.rbp_offset),
                        target.type_id,
                        assign.rvalue,
                    );
                } else {
                    const target_type_id = try gen_lvalue_address_to_rcx(context, w, assign.lvalue);
                    try gen_store_expr_to_rcx_address(context, w, target_type_id, assign.rvalue);
                }
            },
            .return_ => |maybe_value| {
                try gen_return_stmt(context, w, maybe_value);
            },
        }
    }
}

fn gen_return_stmt(
    context: *CodegenContext,
    w: *Writer,
    maybe_value: ?Expr,
) error{OutOfMemory}!void {
    if (maybe_value) |value| {
        const return_type_id = context.return_type_id orelse
            panic("return value in void function in codegen", .{});
        const pointer_offset = context.return_pointer_rbp_offset orelse
            panic("missing return pointer offset in codegen", .{});
        print(w, "  mov rcx, qword ptr [rbp - {}]\n", .{pointer_offset});
        try gen_store_expr_to_rcx_address(context, w, return_type_id, value);
    }
    print(w, "  jmp .L_fn_epilogue_{s}\n", .{context.fn_name});
}

fn fits_signed_i32(value: i128) bool {
    return value >= std.math.minInt(i32) and value <= std.math.maxInt(i32);
}

fn gen_load_immediate_to_rax(w: *Writer, value: i128) void {
    if (value > std.math.maxInt(i64)) {
        print(w, "  movabs rax, {}\n", .{value});
    } else {
        print(w, "  mov rax, {}\n", .{value});
    }
}

fn gen_store_slice_header_at(w: *Writer, destination: StackLocation, length: usize) void {
    print(w, "  mov qword ptr ", .{});
    destination.at_byte_offset(0).write_operand(w);
    print(w, ", rax\n", .{});
    if (length <= std.math.maxInt(i32)) {
        print(w, "  mov qword ptr ", .{});
        destination.at_byte_offset(8).write_operand(w);
        print(w, ", {}\n", .{length});
    } else {
        print(w, "  mov rdx, {}\n", .{length});
        print(w, "  mov qword ptr ", .{});
        destination.at_byte_offset(8).write_operand(w);
        print(w, ", rdx\n", .{});
    }
}

fn gen_store_slice_header_to_saved(w: *Writer, destination_offset: usize, length: usize) void {
    print(w, "  mov rcx, qword ptr [rsp]\n", .{});
    print(w, "  mov qword ptr [rcx + {}], rax\n", .{destination_offset});
    if (length <= std.math.maxInt(i32)) {
        print(w, "  mov qword ptr [rcx + {}], {}\n", .{ destination_offset + 8, length });
    } else {
        print(w, "  mov rdx, {}\n", .{length});
        print(w, "  mov qword ptr [rcx + {}], rdx\n", .{destination_offset + 8});
    }
}

fn gen_store_expr_at(
    context: *CodegenContext,
    w: *Writer,
    destination: StackLocation,
    destination_type_id: TypeId,
    expr: Expr,
) error{OutOfMemory}!void {
    const destination_type = context.sema_result.get_type(destination_type_id);

    switch (expr.kind) {
        .int_literal => |value| {
            if (destination_type.size == 8 and !fits_signed_i32(value)) {
                gen_load_immediate_to_rax(w, value);
                print(w, "  mov qword ptr ", .{});
                destination.write_operand(w);
                print(w, ", rax\n", .{});
            } else {
                print(w, "  mov {s} ptr ", .{size_mov(destination_type.size)});
                destination.write_operand(w);
                print(w, ", {}\n", .{value});
            }
        },
        .float_literal => |value| {
            if (destination_type_id == F32_TYPE_ID) {
                const bits: u32 = @bitCast(@as(f32, @floatCast(value)));
                print(w, "  mov eax, 0x{x}\n", .{bits});
                print(w, "  mov dword ptr ", .{});
                destination.write_operand(w);
                print(w, ", eax\n", .{});
            } else if (destination_type_id == F64_TYPE_ID) {
                const bits: u64 = @bitCast(value);
                print(w, "  movabs rax, 0x{x}\n", .{bits});
                print(w, "  mov qword ptr ", .{});
                destination.write_operand(w);
                print(w, ", rax\n", .{});
            } else {
                unreachable;
            }
        },
        .bool_literal => |bool_value| {
            const value: u8 = if (bool_value) 1 else 0;
            print(w, "  mov {s} ptr ", .{size_mov(destination_type.size)});
            destination.write_operand(w);
            print(w, ", {}\n", .{value});
        },
        .struct_init => |struct_init| {
            const struct_type = destination_type.kind.struct_;
            for (struct_init.fields.items) |field_init| {
                const struct_field = struct_type.get_field(field_init.name) orelse
                    panic("field {s} not found in struct {s}", .{ field_init.name, struct_type.name });
                try gen_store_expr_at(
                    context,
                    w,
                    destination.at_byte_offset(struct_field.offset),
                    struct_field.type_id,
                    field_init.value,
                );
            }
        },
        .array_init => |array_init| {
            switch (destination_type.kind) {
                .array => |array_type| {
                    const element_type = context.sema_result.get_type(array_type.element_type_id);
                    for (array_init.elements.items, 0..) |element, index| {
                        try gen_store_expr_at(
                            context,
                            w,
                            destination.at_byte_offset(index * element_type.size),
                            array_type.element_type_id,
                            element,
                        );
                    }
                },
                .slice => |slice_type| {
                    const element_type = context.sema_result.get_type(slice_type.element_type_id);
                    const total_size = element_type.size * array_init.elements.items.len;
                    const temp_offset = if (total_size > 0)
                        std.mem.alignForward(usize, context.current_offset + total_size, element_type.alignment)
                    else
                        context.current_offset;
                    context.current_offset = temp_offset;
                    const temp_location = StackLocation.rbp_minus(temp_offset);
                    for (array_init.elements.items, 0..) |element, index| {
                        try gen_store_expr_at(
                            context,
                            w,
                            temp_location.at_byte_offset(index * element_type.size),
                            slice_type.element_type_id,
                            element,
                        );
                    }
                    print(w, "  lea rax, [rbp - {}]\n", .{temp_offset});
                    gen_store_slice_header_at(w, destination, array_init.elements.items.len);
                },
                else => panic("array_init stored into non-array/non-slice type {s}", .{destination_type.name}),
            }
        },
        .string_literal => |string_bytes| {
            switch (destination_type.kind) {
                .array => {
                    for (string_bytes, 0..) |byte_value, index| {
                        const byte_slot = destination.at_byte_offset(index);
                        print(w, "  mov byte ptr ", .{});
                        byte_slot.write_operand(w);
                        print(w, ", {}\n", .{byte_value});
                    }
                },
                .slice => {
                    const temp_offset = std.mem.alignForward(usize, context.current_offset + string_bytes.len + 1, 1);
                    context.current_offset = temp_offset;
                    const temp_location = StackLocation.rbp_minus(temp_offset);
                    for (string_bytes, 0..) |byte_value, index| {
                        const byte_slot = temp_location.at_byte_offset(index);
                        print(w, "  mov byte ptr ", .{});
                        byte_slot.write_operand(w);
                        print(w, ", {}\n", .{byte_value});
                    }
                    const nul_slot = temp_location.at_byte_offset(string_bytes.len);
                    print(w, "  mov byte ptr ", .{});
                    nul_slot.write_operand(w);
                    print(w, ", 0\n", .{});
                    print(w, "  lea rax, [rbp - {}]\n", .{temp_offset});
                    gen_store_slice_header_at(w, destination, string_bytes.len);
                },
                else => panic("string_literal stored into unsupported type {s}", .{destination_type.name}),
            }
        },
        .c_string_literal => {
            try gen_expr_to_rax(context, w, expr);
            print(w, "  mov qword ptr ", .{});
            destination.write_operand(w);
            print(w, ", rax\n", .{});
        },
        .slice_expr => |slice_expr| {
            try gen_slice_expr_to_rax_rdx(context, w, slice_expr);
            print(w, "  mov qword ptr ", .{});
            destination.at_byte_offset(0).write_operand(w);
            print(w, ", rax\n", .{});
            print(w, "  mov qword ptr ", .{});
            destination.at_byte_offset(8).write_operand(w);
            print(w, ", rdx\n", .{});
        },
        .identifier, .field_access, .index_access, .deref => {
            switch (destination_type.kind) {
                .struct_, .array => {
                    if (try_resolve_static_lvalue(context, expr)) |source| {
                        gen_copy_bytes(
                            w,
                            StackLocation.rbp_minus(source.rbp_offset),
                            destination,
                            destination_type.size,
                        );
                    } else {
                        _ = try gen_lvalue_address_to_rcx(context, w, expr);
                        gen_copy_from_rcx(w, destination, destination_type.size);
                    }
                },
                .slice => {
                    const source_type_id = resolve_context_expr_type_id(context, expr);
                    const source_type = context.sema_result.get_type(source_type_id);
                    switch (source_type.kind) {
                        .slice => {
                            if (try_resolve_static_lvalue(context, expr)) |source| {
                                gen_copy_bytes(
                                    w,
                                    StackLocation.rbp_minus(source.rbp_offset),
                                    destination,
                                    destination_type.size,
                                );
                            } else {
                                _ = try gen_lvalue_address_to_rcx(context, w, expr);
                                gen_copy_from_rcx(w, destination, destination_type.size);
                            }
                        },
                        .array => |array_type| {
                            if (try_resolve_static_lvalue(context, expr)) |source| {
                                print(w, "  lea rax, [rbp - {}]\n", .{source.rbp_offset});
                            } else {
                                _ = try gen_lvalue_address_to_rcx(context, w, expr);
                                print(w, "  mov rax, rcx\n", .{});
                            }
                            gen_store_slice_header_at(w, destination, array_type.length);
                        },
                        else => panic("cannot store {s} into slice {s}", .{ source_type.name, destination_type.name }),
                    }
                },
                .primitive, .pointer => {
                    try gen_expr_to_rax(context, w, expr);
                    print(w, "  mov {s} ptr ", .{size_mov(destination_type.size)});
                    destination.write_operand(w);
                    print(w, ", {s}\n", .{register_for_size(destination_type.size)});
                },
            }
        },
        .fn_call => |fn_call| {
            const target_fn_name = context.sema_result.resolve_fn_call_name(
                context.fn_name,
                expr.location,
                fn_call.name,
            );
            const fn_sign = context.sema_result.lookup_fn_by_name(target_fn_name) orelse
                panic("function {s} not found in codegen", .{target_fn_name});
            const callee_return_type_id = if (fn_sign.return_type) |return_type|
                context.sema_result.resolve_type_expr(return_type) orelse
                    panic("return type not found in codegen", .{})
            else
                panic("void function called in store expression", .{});
            const callee_return_type = context.sema_result.get_type(callee_return_type_id);
            if (callee_return_type_id == destination_type_id) {
                try gen_fn_call_expr(context, w, fn_call, expr.location, .{ .stack_location = destination });
            } else if (destination_type.kind == .slice and callee_return_type.kind == .array) {
                const temp_offset = std.mem.alignForward(
                    usize,
                    context.current_offset + callee_return_type.size,
                    callee_return_type.alignment,
                );
                context.current_offset = temp_offset;
                try gen_fn_call_expr(
                    context,
                    w,
                    fn_call,
                    expr.location,
                    .{ .stack_location = StackLocation.rbp_minus(temp_offset) },
                );
                print(w, "  lea rax, [rbp - {}]\n", .{temp_offset});
                gen_store_slice_header_at(w, destination, callee_return_type.kind.array.length);
            } else {
                try gen_expr_to_rax(context, w, expr);
                print(w, "  mov {s} ptr ", .{size_mov(destination_type.size)});
                destination.write_operand(w);
                print(w, ", {s}\n", .{register_for_size(destination_type.size)});
            }
        },
        .unary, .binary, .cast, .size_of, .syscall, .address_of => {
            if (is_float_type(destination_type_id)) {
                try gen_float_expr_to_xmm0(context, w, expr, destination_type_id);
                if (destination_type_id == F32_TYPE_ID) {
                    print(w, "  movss dword ptr ", .{});
                } else if (destination_type_id == F64_TYPE_ID) {
                    print(w, "  movsd qword ptr ", .{});
                } else {
                    unreachable;
                }
                destination.write_operand(w);
                print(w, ", xmm0\n", .{});
            } else {
                try gen_expr_to_rax(context, w, expr);
                print(w, "  mov {s} ptr ", .{size_mov(destination_type.size)});
                destination.write_operand(w);
                print(w, ", {s}\n", .{register_for_size(destination_type.size)});
            }
        },
    }
}

fn gen_store_expr_to_rcx_address(
    context: *CodegenContext,
    w: *Writer,
    destination_type_id: TypeId,
    expr: Expr,
) error{OutOfMemory}!void {
    print(w, "  sub rsp, 16\n", .{});
    print(w, "  mov qword ptr [rsp], rcx\n", .{});
    try gen_store_expr_to_saved_address(context, w, 0, destination_type_id, expr);
    print(w, "  add rsp, 16\n", .{});
}

fn gen_store_expr_to_saved_address(
    context: *CodegenContext,
    w: *Writer,
    destination_offset: usize,
    destination_type_id: TypeId,
    expr: Expr,
) error{OutOfMemory}!void {
    const destination_type = context.sema_result.get_type(destination_type_id);

    switch (expr.kind) {
        .int_literal => |value| {
            if (destination_type.size == 8 and !fits_signed_i32(value)) {
                gen_load_immediate_to_rax(w, value);
                print(w, "  mov rcx, qword ptr [rsp]\n", .{});
                print(w, "  mov qword ptr [rcx + {}], rax\n", .{destination_offset});
            } else {
                print(w, "  mov rcx, qword ptr [rsp]\n", .{});
                print(w, "  mov {s} ptr [rcx + {}], {}\n", .{
                    size_mov(destination_type.size),
                    destination_offset,
                    value,
                });
            }
        },
        .float_literal => |value| {
            if (destination_type_id == F32_TYPE_ID) {
                const bits: u32 = @bitCast(@as(f32, @floatCast(value)));
                print(w, "  mov eax, 0x{x}\n", .{bits});
                print(w, "  mov rcx, qword ptr [rsp]\n", .{});
                print(w, "  mov dword ptr [rcx + {}], eax\n", .{destination_offset});
            } else if (destination_type_id == F64_TYPE_ID) {
                const bits: u64 = @bitCast(value);
                print(w, "  movabs rax, 0x{x}\n", .{bits});
                print(w, "  mov rcx, qword ptr [rsp]\n", .{});
                print(w, "  mov qword ptr [rcx + {}], rax\n", .{destination_offset});
            } else {
                unreachable;
            }
        },
        .bool_literal => |bool_value| {
            const value: u8 = if (bool_value) 1 else 0;
            print(w, "  mov rcx, qword ptr [rsp]\n", .{});
            print(w, "  mov {s} ptr [rcx + {}], {}\n", .{
                size_mov(destination_type.size),
                destination_offset,
                value,
            });
        },
        .struct_init => |struct_init| {
            const struct_type = destination_type.kind.struct_;
            for (struct_init.fields.items) |field_init| {
                const struct_field = struct_type.get_field(field_init.name) orelse
                    panic("field {s} not found in struct {s}", .{ field_init.name, struct_type.name });
                try gen_store_expr_to_saved_address(
                    context,
                    w,
                    destination_offset + struct_field.offset,
                    struct_field.type_id,
                    field_init.value,
                );
            }
        },
        .array_init => |array_init| {
            switch (destination_type.kind) {
                .array => |array_type| {
                    const element_type = context.sema_result.get_type(array_type.element_type_id);
                    for (array_init.elements.items, 0..) |element, index| {
                        try gen_store_expr_to_saved_address(
                            context,
                            w,
                            destination_offset + index * element_type.size,
                            array_type.element_type_id,
                            element,
                        );
                    }
                },
                .slice => |slice_type| {
                    const element_type = context.sema_result.get_type(slice_type.element_type_id);
                    const total_size = element_type.size * array_init.elements.items.len;
                    const temp_offset = if (total_size > 0)
                        std.mem.alignForward(usize, context.current_offset + total_size, element_type.alignment)
                    else
                        context.current_offset;
                    context.current_offset = temp_offset;
                    const temp_location = StackLocation.rbp_minus(temp_offset);
                    for (array_init.elements.items, 0..) |element, index| {
                        try gen_store_expr_at(
                            context,
                            w,
                            temp_location.at_byte_offset(index * element_type.size),
                            slice_type.element_type_id,
                            element,
                        );
                    }
                    print(w, "  lea rax, [rbp - {}]\n", .{temp_offset});
                    gen_store_slice_header_to_saved(w, destination_offset, array_init.elements.items.len);
                },
                else => panic("array_init stored into non-array/non-slice type {s}", .{destination_type.name}),
            }
        },
        .string_literal => |string_bytes| {
            switch (destination_type.kind) {
                .array => {
                    print(w, "  mov rcx, qword ptr [rsp]\n", .{});
                    for (string_bytes, 0..) |byte_value, index| {
                        print(w, "  mov byte ptr [rcx + {}], {}\n", .{
                            destination_offset + index,
                            byte_value,
                        });
                    }
                },
                .slice => {
                    const temp_offset = std.mem.alignForward(usize, context.current_offset + string_bytes.len + 1, 1);
                    context.current_offset = temp_offset;
                    const temp_location = StackLocation.rbp_minus(temp_offset);
                    for (string_bytes, 0..) |byte_value, index| {
                        const byte_slot = temp_location.at_byte_offset(index);
                        print(w, "  mov byte ptr ", .{});
                        byte_slot.write_operand(w);
                        print(w, ", {}\n", .{byte_value});
                    }
                    const nul_slot = temp_location.at_byte_offset(string_bytes.len);
                    print(w, "  mov byte ptr ", .{});
                    nul_slot.write_operand(w);
                    print(w, ", 0\n", .{});
                    print(w, "  lea rax, [rbp - {}]\n", .{temp_offset});
                    gen_store_slice_header_to_saved(w, destination_offset, string_bytes.len);
                },
                else => panic("string_literal stored into unsupported type {s}", .{destination_type.name}),
            }
        },
        .c_string_literal => {
            try gen_expr_to_rax(context, w, expr);
            print(w, "  mov rcx, qword ptr [rsp]\n", .{});
            print(w, "  mov qword ptr [rcx + {}], rax\n", .{destination_offset});
        },
        .slice_expr => |slice_expr| {
            try gen_slice_expr_to_rax_rdx(context, w, slice_expr);
            print(w, "  mov rcx, qword ptr [rsp]\n", .{});
            print(w, "  mov qword ptr [rcx + {}], rax\n", .{destination_offset});
            print(w, "  mov qword ptr [rcx + {}], rdx\n", .{destination_offset + 8});
        },
        .identifier, .field_access, .index_access, .deref => {
            switch (destination_type.kind) {
                .struct_, .array => {
                    if (try_resolve_static_lvalue(context, expr)) |source| {
                        print(w, "  mov rcx, qword ptr [rsp]\n", .{});
                        gen_copy_to_rcx(
                            w,
                            StackLocation.rbp_minus(source.rbp_offset),
                            destination_offset,
                            destination_type.size,
                        );
                    } else {
                        _ = try gen_lvalue_address_to_rcx(context, w, expr);
                        print(w, "  mov rdx, qword ptr [rsp]\n", .{});
                        gen_copy_rcx_to_rdx(w, destination_offset, destination_type.size);
                    }
                },
                .slice => {
                    const source_type_id = resolve_context_expr_type_id(context, expr);
                    const source_type = context.sema_result.get_type(source_type_id);
                    switch (source_type.kind) {
                        .slice => {
                            if (try_resolve_static_lvalue(context, expr)) |source| {
                                print(w, "  mov rcx, qword ptr [rsp]\n", .{});
                                gen_copy_to_rcx(
                                    w,
                                    StackLocation.rbp_minus(source.rbp_offset),
                                    destination_offset,
                                    destination_type.size,
                                );
                            } else {
                                _ = try gen_lvalue_address_to_rcx(context, w, expr);
                                print(w, "  mov rdx, qword ptr [rsp]\n", .{});
                                gen_copy_rcx_to_rdx(w, destination_offset, destination_type.size);
                            }
                        },
                        .array => |array_type| {
                            if (try_resolve_static_lvalue(context, expr)) |source| {
                                print(w, "  lea rax, [rbp - {}]\n", .{source.rbp_offset});
                            } else {
                                _ = try gen_lvalue_address_to_rcx(context, w, expr);
                                print(w, "  mov rax, rcx\n", .{});
                            }
                            gen_store_slice_header_to_saved(w, destination_offset, array_type.length);
                        },
                        else => panic("cannot store {s} into slice {s}", .{ source_type.name, destination_type.name }),
                    }
                },
                .primitive, .pointer => {
                    try gen_expr_to_rax(context, w, expr);
                    print(w, "  mov rcx, qword ptr [rsp]\n", .{});
                    print(w, "  mov {s} ptr [rcx + {}], {s}\n", .{
                        size_mov(destination_type.size),
                        destination_offset,
                        register_for_size(destination_type.size),
                    });
                },
            }
        },
        .fn_call => |fn_call| {
            const target_fn_name = context.sema_result.resolve_fn_call_name(
                context.fn_name,
                expr.location,
                fn_call.name,
            );
            const fn_sign = context.sema_result.lookup_fn_by_name(target_fn_name) orelse
                panic("function {s} not found in codegen", .{target_fn_name});
            const callee_return_type_id = if (fn_sign.return_type) |return_type|
                context.sema_result.resolve_type_expr(return_type) orelse
                    panic("return type not found in codegen", .{})
            else
                panic("void function called in store expression", .{});
            const callee_return_type = context.sema_result.get_type(callee_return_type_id);
            if (callee_return_type_id == destination_type_id) {
                try gen_fn_call_expr(context, w, fn_call, expr.location, .{ .saved_pointer = destination_offset });
            } else if (destination_type.kind == .slice and callee_return_type.kind == .array) {
                const temp_offset = std.mem.alignForward(
                    usize,
                    context.current_offset + callee_return_type.size,
                    callee_return_type.alignment,
                );
                context.current_offset = temp_offset;
                try gen_fn_call_expr(
                    context,
                    w,
                    fn_call,
                    expr.location,
                    .{ .stack_location = StackLocation.rbp_minus(temp_offset) },
                );
                print(w, "  lea rax, [rbp - {}]\n", .{temp_offset});
                gen_store_slice_header_to_saved(w, destination_offset, callee_return_type.kind.array.length);
            } else {
                try gen_expr_to_rax(context, w, expr);
                print(w, "  mov rcx, qword ptr [rsp]\n", .{});
                print(w, "  mov {s} ptr [rcx + {}], {s}\n", .{
                    size_mov(destination_type.size),
                    destination_offset,
                    register_for_size(destination_type.size),
                });
            }
        },
        .unary, .binary, .cast, .size_of, .syscall, .address_of => {
            if (is_float_type(destination_type_id)) {
                try gen_float_expr_to_xmm0(context, w, expr, destination_type_id);
                print(w, "  mov rcx, qword ptr [rsp]\n", .{});
                if (destination_type_id == F32_TYPE_ID) {
                    print(w, "  movss dword ptr [rcx + {}], xmm0\n", .{destination_offset});
                } else if (destination_type_id == F64_TYPE_ID) {
                    print(w, "  movsd qword ptr [rcx + {}], xmm0\n", .{destination_offset});
                } else {
                    unreachable;
                }
            } else {
                try gen_expr_to_rax(context, w, expr);
                print(w, "  mov rcx, qword ptr [rsp]\n", .{});
                print(w, "  mov {s} ptr [rcx + {}], {s}\n", .{
                    size_mov(destination_type.size),
                    destination_offset,
                    register_for_size(destination_type.size),
                });
            }
        },
    }
}

fn gen_zero_bytes(w: *Writer, destination: StackLocation, size: usize) void {
    if (size == 0) return;
    if (size >= 64) {
        print(w, "  lea rdi, ", .{});
        destination.write_operand(w);
        print(w, "\n", .{});
        print(w, "  xor eax, eax\n", .{});
        print(w, "  mov rcx, {}\n", .{size});
        print(w, "  rep stosb\n", .{});
        return;
    }
    var offset: usize = 0;
    while (offset + 8 <= size) : (offset += 8) {
        const slot = destination.at_byte_offset(offset);
        print(w, "  mov qword ptr ", .{});
        slot.write_operand(w);
        print(w, ", 0\n", .{});
    }
    while (offset + 4 <= size) : (offset += 4) {
        const slot = destination.at_byte_offset(offset);
        print(w, "  mov dword ptr ", .{});
        slot.write_operand(w);
        print(w, ", 0\n", .{});
    }
    while (offset < size) : (offset += 1) {
        const slot = destination.at_byte_offset(offset);
        print(w, "  mov byte ptr ", .{});
        slot.write_operand(w);
        print(w, ", 0\n", .{});
    }
}

fn gen_copy_bytes(
    w: *Writer,
    source: StackLocation,
    destination: StackLocation,
    size: usize,
) void {
    var offset: usize = 0;
    while (offset + 8 <= size) : (offset += 8) {
        const source_slot = source.at_byte_offset(offset);
        const destination_slot = destination.at_byte_offset(offset);
        print(w, "  mov rax, qword ptr ", .{});
        source_slot.write_operand(w);
        print(w, "\n", .{});
        print(w, "  mov qword ptr ", .{});
        destination_slot.write_operand(w);
        print(w, ", rax\n", .{});
    }
    while (offset + 4 <= size) : (offset += 4) {
        const source_slot = source.at_byte_offset(offset);
        const destination_slot = destination.at_byte_offset(offset);
        print(w, "  mov eax, dword ptr ", .{});
        source_slot.write_operand(w);
        print(w, "\n", .{});
        print(w, "  mov dword ptr ", .{});
        destination_slot.write_operand(w);
        print(w, ", eax\n", .{});
    }
    while (offset < size) : (offset += 1) {
        const source_slot = source.at_byte_offset(offset);
        const destination_slot = destination.at_byte_offset(offset);
        print(w, "  movzx eax, byte ptr ", .{});
        source_slot.write_operand(w);
        print(w, "\n", .{});
        print(w, "  mov byte ptr ", .{});
        destination_slot.write_operand(w);
        print(w, ", al\n", .{});
    }
}

fn gen_copy_from_rcx(w: *Writer, destination: StackLocation, size: usize) void {
    var offset: usize = 0;
    while (offset + 8 <= size) : (offset += 8) {
        const destination_slot = destination.at_byte_offset(offset);
        print(w, "  mov rax, qword ptr [rcx + {}]\n", .{offset});
        print(w, "  mov qword ptr ", .{});
        destination_slot.write_operand(w);
        print(w, ", rax\n", .{});
    }
    while (offset + 4 <= size) : (offset += 4) {
        const destination_slot = destination.at_byte_offset(offset);
        print(w, "  mov eax, dword ptr [rcx + {}]\n", .{offset});
        print(w, "  mov dword ptr ", .{});
        destination_slot.write_operand(w);
        print(w, ", eax\n", .{});
    }
    while (offset < size) : (offset += 1) {
        const destination_slot = destination.at_byte_offset(offset);
        print(w, "  movzx eax, byte ptr [rcx + {}]\n", .{offset});
        print(w, "  mov byte ptr ", .{});
        destination_slot.write_operand(w);
        print(w, ", al\n", .{});
    }
}

fn gen_copy_to_rcx(w: *Writer, source: StackLocation, destination_offset: usize, size: usize) void {
    var offset: usize = 0;
    while (offset + 8 <= size) : (offset += 8) {
        const source_slot = source.at_byte_offset(offset);
        print(w, "  mov rax, qword ptr ", .{});
        source_slot.write_operand(w);
        print(w, "\n", .{});
        print(w, "  mov qword ptr [rcx + {}], rax\n", .{destination_offset + offset});
    }
    while (offset + 4 <= size) : (offset += 4) {
        const source_slot = source.at_byte_offset(offset);
        print(w, "  mov eax, dword ptr ", .{});
        source_slot.write_operand(w);
        print(w, "\n", .{});
        print(w, "  mov dword ptr [rcx + {}], eax\n", .{destination_offset + offset});
    }
    while (offset < size) : (offset += 1) {
        const source_slot = source.at_byte_offset(offset);
        print(w, "  movzx eax, byte ptr ", .{});
        source_slot.write_operand(w);
        print(w, "\n", .{});
        print(w, "  mov byte ptr [rcx + {}], al\n", .{destination_offset + offset});
    }
}

fn gen_copy_rcx_to_rdx(w: *Writer, destination_offset: usize, size: usize) void {
    var offset: usize = 0;
    while (offset + 8 <= size) : (offset += 8) {
        print(w, "  mov rax, qword ptr [rcx + {}]\n", .{offset});
        print(w, "  mov qword ptr [rdx + {}], rax\n", .{destination_offset + offset});
    }
    while (offset + 4 <= size) : (offset += 4) {
        print(w, "  mov eax, dword ptr [rcx + {}]\n", .{offset});
        print(w, "  mov dword ptr [rdx + {}], eax\n", .{destination_offset + offset});
    }
    while (offset < size) : (offset += 1) {
        print(w, "  movzx eax, byte ptr [rcx + {}]\n", .{offset});
        print(w, "  mov byte ptr [rdx + {}], al\n", .{destination_offset + offset});
    }
}

fn try_resolve_static_lvalue(context: *const CodegenContext, expr: Expr) ?LValue {
    switch (expr.kind) {
        .identifier => |var_name| {
            const var_ = get_var(context.vars.items, var_name) orelse
                panic("var {s} not found in codegen", .{var_name});
            return switch (var_.storage) {
                .local_rbp_minus => |offset| .{
                    .rbp_offset = offset,
                    .type_id = var_.type_id,
                },
                .const_ref_rbp_plus => null,
            };
        },
        .field_access => |field_access| {
            const base = try_resolve_static_lvalue(context, field_access.object.*) orelse return null;
            const base_type = context.sema_result.get_type(base.type_id);
            const struct_type = switch (base_type.kind) {
                .struct_ => |struct_info| struct_info,
                .slice, .array => return null,
                else => panic("field_access on non-struct type {s}", .{base_type.name}),
            };
            const field = struct_type.get_field(field_access.field) orelse
                panic("field {s} not found on struct {s}", .{ field_access.field, base_type.name });
            return .{
                .rbp_offset = base.rbp_offset - field.offset,
                .type_id = field.type_id,
            };
        },
        .index_access => |index_access| {
            if (index_access.index.kind != .int_literal) return null;
            const base = try_resolve_static_lvalue(context, index_access.object.*) orelse return null;
            const base_type = context.sema_result.get_type(base.type_id);
            const array_type = switch (base_type.kind) {
                .array => |array_info| array_info,
                .slice, .pointer => return null,
                else => panic("index_access on non-array/non-slice/non-pointer type {s}", .{base_type.name}),
            };
            const element_type = context.sema_result.get_type(array_type.element_type_id);
            const constant_index: usize = @intCast(index_access.index.kind.int_literal);
            return .{
                .rbp_offset = base.rbp_offset - constant_index * element_type.size,
                .type_id = array_type.element_type_id,
            };
        },
        else => return null,
    }
}

fn gen_lvalue_address_to_rcx(context: *CodegenContext, w: *Writer, expr: Expr) error{OutOfMemory}!TypeId {
    switch (expr.kind) {
        .identifier => |var_name| {
            const var_ = get_var(context.vars.items, var_name) orelse
                panic("var {s} not found in codegen", .{var_name});
            switch (var_.storage) {
                .local_rbp_minus => |offset| print(w, "  lea rcx, [rbp - {}]\n", .{offset}),
                .const_ref_rbp_plus => |offset| print(w, "  mov rcx, qword ptr [rbp + {}]\n", .{offset}),
            }
            return var_.type_id;
        },
        .deref => |deref| {
            const pointer_type_id = resolve_context_expr_type_id(context, deref.operand.*);
            const pointer_type = context.sema_result.get_type(pointer_type_id).kind.pointer;
            try gen_expr_to_rax(context, w, deref.operand.*);
            print(w, "  mov rcx, rax\n", .{});
            return pointer_type.pointee_type_id;
        },
        .field_access => |field_access| {
            const base_type_id = try gen_lvalue_address_to_rcx(context, w, field_access.object.*);
            const base_type = context.sema_result.get_type(base_type_id);
            const field = base_type.kind.struct_.get_field(field_access.field) orelse
                panic("field {s} not found on struct {s}", .{ field_access.field, base_type.name });
            if (field.offset > 0) {
                print(w, "  add rcx, {}\n", .{field.offset});
            }
            return field.type_id;
        },
        .index_access => |index_access| {
            const object_type_id = resolve_context_expr_type_id(context, index_access.object.*);
            const object_type = context.sema_result.get_type(object_type_id);
            switch (object_type.kind) {
                .array => |array_type| {
                    _ = try gen_lvalue_address_to_rcx(context, w, index_access.object.*);
                    const element_type = context.sema_result.get_type(array_type.element_type_id);

                    if (index_access.index.kind == .int_literal) {
                        const constant_index: usize = @intCast(index_access.index.kind.int_literal);
                        const byte_offset = constant_index * element_type.size;
                        if (byte_offset > 0) {
                            print(w, "  add rcx, {}\n", .{byte_offset});
                        }
                    } else {
                        print(w, "  sub rsp, 16\n", .{});
                        print(w, "  mov qword ptr [rsp], rcx\n", .{});
                        try gen_expr_to_rax(context, w, index_access.index.*);
                        if (array_type.length <= std.math.maxInt(i32)) {
                            print(w, "  cmp rax, {}\n", .{array_type.length});
                        } else {
                            print(w, "  mov rdx, {}\n", .{array_type.length});
                            print(w, "  cmp rax, rdx\n", .{});
                        }
                        print(w, "  jae __bounds_check_fail\n", .{});
                        if (element_type.size != 1) {
                            print(w, "  imul rax, rax, {}\n", .{element_type.size});
                        }
                        print(w, "  mov rcx, qword ptr [rsp]\n", .{});
                        print(w, "  add rsp, 16\n", .{});
                        print(w, "  add rcx, rax\n", .{});
                    }
                    return array_type.element_type_id;
                },
                .slice => |slice_type| {
                    const element_type = context.sema_result.get_type(slice_type.element_type_id);
                    try gen_slice_to_rax_rdx(context, w, index_access.object.*);
                    print(w, "  sub rsp, 16\n", .{});
                    print(w, "  mov qword ptr [rsp], rax\n", .{});
                    print(w, "  mov qword ptr [rsp + 8], rdx\n", .{});
                    try gen_expr_to_rax(context, w, index_access.index.*);
                    print(w, "  cmp rax, qword ptr [rsp + 8]\n", .{});
                    print(w, "  jae __bounds_check_fail\n", .{});
                    if (element_type.size != 1) {
                        print(w, "  imul rax, rax, {}\n", .{element_type.size});
                    }
                    print(w, "  mov rcx, qword ptr [rsp]\n", .{});
                    print(w, "  add rsp, 16\n", .{});
                    print(w, "  add rcx, rax\n", .{});
                    return slice_type.element_type_id;
                },
                .pointer => |pointer_type| {
                    const element_type = context.sema_result.get_type(pointer_type.pointee_type_id);
                    try gen_expr_to_rax(context, w, index_access.object.*);
                    print(w, "  mov rcx, rax\n", .{});

                    if (index_access.index.kind == .int_literal) {
                        const constant_index: usize = @intCast(index_access.index.kind.int_literal);
                        const byte_offset = constant_index * element_type.size;
                        if (byte_offset > 0) {
                            print(w, "  add rcx, {}\n", .{byte_offset});
                        }
                    } else {
                        print(w, "  sub rsp, 16\n", .{});
                        print(w, "  mov qword ptr [rsp], rcx\n", .{});
                        try gen_expr_to_rax(context, w, index_access.index.*);
                        if (element_type.size != 1) {
                            print(w, "  imul rax, rax, {}\n", .{element_type.size});
                        }
                        print(w, "  mov rcx, qword ptr [rsp]\n", .{});
                        print(w, "  add rsp, 16\n", .{});
                        print(w, "  add rcx, rax\n", .{});
                    }
                    return pointer_type.pointee_type_id;
                },
                else => panic("index_access on non-array/non-slice/non-pointer type {s}", .{object_type.name}),
            }
        },
        else => panic("gen_lvalue_address_to_rcx not implemented for {}", .{std.meta.activeTag(expr.kind)}),
    }
}

fn gen_slice_to_rax_rdx(context: *CodegenContext, w: *Writer, expr: Expr) error{OutOfMemory}!void {
    if (try_resolve_static_lvalue(context, expr)) |location| {
        print(w, "  mov rax, qword ptr [rbp - {}]\n", .{location.rbp_offset});
        print(w, "  mov rdx, qword ptr [rbp - {}]\n", .{location.rbp_offset - 8});
        return;
    }
    if (is_context_lvalue_expr(context, expr)) {
        _ = try gen_lvalue_address_to_rcx(context, w, expr);
        print(w, "  mov rax, qword ptr [rcx + 0]\n", .{});
        print(w, "  mov rdx, qword ptr [rcx + 8]\n", .{});
        return;
    }
    switch (expr.kind) {
        .slice_expr => |slice_expr| {
            try gen_slice_expr_to_rax_rdx(context, w, slice_expr);
        },
        .fn_call => |fn_call| {
            const temporary_offset = std.mem.alignForward(usize, context.current_offset + 16, 8);
            context.current_offset = temporary_offset;
            try gen_fn_call_expr(
                context,
                w,
                fn_call,
                expr.location,
                .{ .stack_location = StackLocation.rbp_minus(temporary_offset) },
            );
            print(w, "  mov rax, qword ptr [rbp - {}]\n", .{temporary_offset});
            print(w, "  mov rdx, qword ptr [rbp - {}]\n", .{temporary_offset - 8});
        },
        else => panic("gen_slice_to_rax_rdx not implemented for {}", .{std.meta.activeTag(expr.kind)}),
    }
}

fn gen_slice_expr_to_rax_rdx(context: *CodegenContext, w: *Writer, slice_expr: SliceExpr) error{OutOfMemory}!void {
    const object_type_id = resolve_context_expr_type_id(context, slice_expr.object.*);
    const object_type = context.sema_result.get_type(object_type_id);

    var element_size: usize = 1;
    var has_upper_bound: bool = false;

    switch (object_type.kind) {
        .array => |array_type| {
            element_size = context.sema_result.get_type(array_type.element_type_id).size;
            has_upper_bound = true;
            if (is_context_lvalue_expr(context, slice_expr.object.*)) {
                _ = try gen_lvalue_address_to_rcx(context, w, slice_expr.object.*);
                print(w, "  mov rax, rcx\n", .{});
            } else {
                const temp_offset = std.mem.alignForward(
                    usize,
                    context.current_offset + object_type.size,
                    object_type.alignment,
                );
                context.current_offset = temp_offset;
                try gen_store_expr_at(
                    context,
                    w,
                    StackLocation.rbp_minus(temp_offset),
                    object_type_id,
                    slice_expr.object.*,
                );
                print(w, "  lea rax, [rbp - {}]\n", .{temp_offset});
            }
            print(w, "  mov rdx, {}\n", .{array_type.length});
        },
        .slice => |slice_type| {
            element_size = context.sema_result.get_type(slice_type.element_type_id).size;
            has_upper_bound = true;
            try gen_slice_to_rax_rdx(context, w, slice_expr.object.*);
        },
        .pointer => |pointer_type| {
            element_size = context.sema_result.get_type(pointer_type.pointee_type_id).size;
            has_upper_bound = false;
            try gen_expr_to_rax(context, w, slice_expr.object.*);
        },
        else => panic("gen_slice_expr_to_rax_rdx on unsupported type {s}", .{object_type.name}),
    }

    // Scratch layout: [rsp + 0] = base_ptr, [rsp + 8] = base_len, [rsp + 16] = start
    print(w, "  sub rsp, 32\n", .{});
    print(w, "  mov qword ptr [rsp + 0], rax\n", .{});
    if (has_upper_bound) {
        print(w, "  mov qword ptr [rsp + 8], rdx\n", .{});
    }

    try gen_expr_to_rax(context, w, slice_expr.start.*);
    print(w, "  mov qword ptr [rsp + 16], rax\n", .{});

    try gen_expr_to_rax(context, w, slice_expr.end.*);
    print(w, "  mov rdx, rax\n", .{});
    print(w, "  mov rax, qword ptr [rsp + 16]\n", .{});

    if (has_upper_bound) {
        print(w, "  mov rcx, qword ptr [rsp + 8]\n", .{});
        print(w, "  cmp rdx, rcx\n", .{});
        print(w, "  ja __bounds_check_fail\n", .{});
    } else {
        print(w, "  test rdx, rdx\n", .{});
        print(w, "  js __bounds_check_fail\n", .{});
    }
    print(w, "  cmp rax, rdx\n", .{});
    print(w, "  ja __bounds_check_fail\n", .{});

    print(w, "  sub rdx, rax\n", .{});
    if (element_size != 1) {
        print(w, "  imul rax, rax, {}\n", .{element_size});
    }
    print(w, "  add rax, qword ptr [rsp + 0]\n", .{});
    print(w, "  add rsp, 32\n", .{});
}

fn gen_if_stmt(context: *CodegenContext, w: *Writer, if_stmt: IfStmt) error{OutOfMemory}!void {
    const if_id = context.next_label_id();
    const elseif_count = if_stmt.else_if_branches.items.len;
    const has_else = if_stmt.else_body != null;

    try gen_expr_to_rax(context, w, if_stmt.condition);
    print(w, "  cmp rax, 0\n", .{});
    if (elseif_count > 0) {
        print(w, "  je .L_elseif_{}_0\n", .{if_id});
    } else if (has_else) {
        print(w, "  je .L_else_{}\n", .{if_id});
    } else {
        print(w, "  je .L_if_end_{}\n", .{if_id});
    }

    try gen_block(context, w, if_stmt.then_body);
    if (elseif_count > 0 or has_else) {
        print(w, "  jmp .L_if_end_{}\n", .{if_id});
    }

    for (if_stmt.else_if_branches.items, 0..) |branch, index| {
        print(w, ".L_elseif_{}_{}:\n", .{ if_id, index });
        try gen_expr_to_rax(context, w, branch.condition);
        print(w, "  cmp rax, 0\n", .{});

        const is_last_elseif = (index + 1 == elseif_count);
        if (!is_last_elseif) {
            print(w, "  je .L_elseif_{}_{}\n", .{ if_id, index + 1 });
        } else if (has_else) {
            print(w, "  je .L_else_{}\n", .{if_id});
        } else {
            print(w, "  je .L_if_end_{}\n", .{if_id});
        }

        try gen_block(context, w, branch.body);
        if (!is_last_elseif or has_else) {
            print(w, "  jmp .L_if_end_{}\n", .{if_id});
        }
    }

    if (if_stmt.else_body) |else_block| {
        print(w, ".L_else_{}:\n", .{if_id});
        try gen_block(context, w, else_block);
    }

    print(w, ".L_if_end_{}:\n", .{if_id});
}

fn gen_while_stmt(context: *CodegenContext, w: *Writer, while_stmt: WhileStmt) error{OutOfMemory}!void {
    const while_id = context.next_label_id();

    print(w, ".L_while_start_{}:\n", .{while_id});
    try gen_expr_to_rax(context, w, while_stmt.condition);
    print(w, "  cmp rax, 0\n", .{});
    print(w, "  je .L_while_end_{}\n", .{while_id});

    try context.loop_stack.append(context.alloc, while_id);
    defer _ = context.loop_stack.pop();

    try gen_block(context, w, while_stmt.body);
    print(w, "  jmp .L_while_start_{}\n", .{while_id});
    print(w, ".L_while_end_{}:\n", .{while_id});
}

fn gen_load_type_from_rbp_to_rax(w: *Writer, rbp_offset: usize, type_id: TypeId, sema_result: SemaResult) void {
    const type_info = sema_result.get_type(type_id);
    switch (type_info.size) {
        1 => if (type_id == I8_TYPE_ID) {
            print(w, "  movsx rax, byte ptr [rbp - {}]\n", .{rbp_offset});
        } else {
            print(w, "  movzx eax, byte ptr [rbp - {}]\n", .{rbp_offset});
        },
        2 => if (type_id == I16_TYPE_ID) {
            print(w, "  movsx rax, word ptr [rbp - {}]\n", .{rbp_offset});
        } else {
            print(w, "  movzx eax, word ptr [rbp - {}]\n", .{rbp_offset});
        },
        4 => if (type_id == I32_TYPE_ID) {
            print(w, "  movsxd rax, dword ptr [rbp - {}]\n", .{rbp_offset});
        } else {
            print(w, "  mov eax, dword ptr [rbp - {}]\n", .{rbp_offset});
        },
        8 => print(w, "  mov rax, qword ptr [rbp - {}]\n", .{rbp_offset}),
        else => panic("load not defined for size {}", .{type_info.size}),
    }
}

fn gen_load_type_from_rcx_to_rax(w: *Writer, type_id: TypeId, sema_result: SemaResult) void {
    const type_info = sema_result.get_type(type_id);
    switch (type_info.size) {
        1 => if (type_id == I8_TYPE_ID) {
            print(w, "  movsx rax, byte ptr [rcx]\n", .{});
        } else {
            print(w, "  movzx eax, byte ptr [rcx]\n", .{});
        },
        2 => if (type_id == I16_TYPE_ID) {
            print(w, "  movsx rax, word ptr [rcx]\n", .{});
        } else {
            print(w, "  movzx eax, word ptr [rcx]\n", .{});
        },
        4 => if (type_id == I32_TYPE_ID) {
            print(w, "  movsxd rax, dword ptr [rcx]\n", .{});
        } else {
            print(w, "  mov eax, dword ptr [rcx]\n", .{});
        },
        8 => print(w, "  mov rax, qword ptr [rcx]\n", .{}),
        else => panic("load not defined for size {}", .{type_info.size}),
    }
}

fn gen_normalize_integer_in_rax(w: *Writer, type_id: TypeId) void {
    switch (type_id) {
        U8_TYPE_ID => print(w, "  movzx eax, al\n", .{}),
        I8_TYPE_ID => print(w, "  movsx rax, al\n", .{}),
        U16_TYPE_ID => print(w, "  movzx eax, ax\n", .{}),
        I16_TYPE_ID => print(w, "  movsx rax, ax\n", .{}),
        U32_TYPE_ID => print(w, "  mov eax, eax\n", .{}),
        I32_TYPE_ID => print(w, "  movsxd rax, eax\n", .{}),
        U64_TYPE_ID, I64_TYPE_ID => {},
        else => {},
    }
}

fn gen_expr_to_rax(context: *CodegenContext, w: *Writer, expr: Expr) error{OutOfMemory}!void {
    switch (expr.kind) {
        .int_literal => |value| {
            gen_load_immediate_to_rax(w, value);
        },
        .bool_literal => |bool_value| {
            const value: u8 = if (bool_value) 1 else 0;
            print(w, "  mov rax, {}\n", .{value});
        },
        .c_string_literal => |string_bytes| {
            const temp_offset = std.mem.alignForward(usize, context.current_offset + string_bytes.len + 1, 1);
            context.current_offset = temp_offset;
            const temp_location = StackLocation.rbp_minus(temp_offset);
            for (string_bytes, 0..) |byte_value, index| {
                const byte_slot = temp_location.at_byte_offset(index);
                print(w, "  mov byte ptr ", .{});
                byte_slot.write_operand(w);
                print(w, ", {}\n", .{byte_value});
            }
            const nul_slot = temp_location.at_byte_offset(string_bytes.len);
            print(w, "  mov byte ptr ", .{});
            nul_slot.write_operand(w);
            print(w, ", 0\n", .{});
            print(w, "  lea rax, [rbp - {}]\n", .{temp_offset});
        },
        .field_access => |field_access| {
            const base_type_id = resolve_context_expr_type_id(context, field_access.object.*);
            const base_type = context.sema_result.get_type(base_type_id);
            switch (base_type.kind) {
                .slice => {
                    try gen_slice_to_rax_rdx(context, w, field_access.object.*);
                    if (std.mem.eql(u8, field_access.field, "len")) {
                        print(w, "  mov rax, rdx\n", .{});
                    }
                },
                .array => |array_type| {
                    print(w, "  mov rax, {}\n", .{array_type.length});
                },
                .struct_ => {
                    if (try_resolve_static_lvalue(context, expr)) |location| {
                        gen_load_type_from_rbp_to_rax(w, location.rbp_offset, location.type_id, context.sema_result);
                    } else {
                        const type_id = try gen_lvalue_address_to_rcx(context, w, expr);
                        gen_load_type_from_rcx_to_rax(w, type_id, context.sema_result);
                    }
                },
                else => panic("field_access on unsupported type {s}", .{base_type.name}),
            }
        },
        .identifier, .index_access, .deref => {
            if (try_resolve_static_lvalue(context, expr)) |location| {
                gen_load_type_from_rbp_to_rax(w, location.rbp_offset, location.type_id, context.sema_result);
            } else {
                const type_id = try gen_lvalue_address_to_rcx(context, w, expr);
                gen_load_type_from_rcx_to_rax(w, type_id, context.sema_result);
            }
        },
        .address_of => |address_of| {
            _ = try gen_lvalue_address_to_rcx(context, w, address_of.operand.*);
            print(w, "  mov rax, rcx\n", .{});
        },
        .fn_call => |fn_call| {
            const target_fn_name = context.sema_result.resolve_fn_call_name(
                context.fn_name,
                expr.location,
                fn_call.name,
            );
            const fn_sign = context.sema_result.lookup_fn_by_name(target_fn_name) orelse
                panic("function {s} not found in codegen", .{target_fn_name});
            const return_type_id = if (fn_sign.return_type) |return_type|
                context.sema_result.resolve_type_expr(return_type) orelse
                    panic("return type not found in codegen", .{})
            else
                panic("void function called in value expression", .{});
            const return_type = context.sema_result.get_type(return_type_id);
            const temporary_offset = std.mem.alignForward(
                usize,
                context.current_offset + return_type.size,
                return_type.alignment,
            );
            context.current_offset = temporary_offset;

            try gen_fn_call_expr(
                context,
                w,
                fn_call,
                expr.location,
                .{ .stack_location = StackLocation.rbp_minus(temporary_offset) },
            );
            gen_load_type_from_rbp_to_rax(w, temporary_offset, return_type_id, context.sema_result);
        },
        .unary => |unary| {
            try gen_unary_expr_to_rax(context, w, unary);
        },
        .cast => |cast_expr| {
            try gen_cast_expr_to_rax(context, w, cast_expr);
        },
        .size_of => |size_of_expr| {
            const target_type_id = context.sema_result.resolve_type_expr(size_of_expr.target_type) orelse
                panic("@size_of target type not found in codegen", .{});
            const target_type = context.sema_result.get_type(target_type_id);
            gen_load_immediate_to_rax(w, @intCast(target_type.size));
        },
        .syscall => |syscall_expr| {
            try gen_syscall_expr_to_rax(context, w, syscall_expr);
        },
        .binary => |binary| {
            try gen_binary_expr_to_rax(context, w, binary);
        },
        .float_literal, .string_literal, .struct_init, .array_init, .slice_expr => panic("gen_expr_to_rax not implemented for {}", .{std.meta.activeTag(expr.kind)}),
    }
}

fn gen_load_f64_bits_to_xmm1(w: *Writer, bits: u64) void {
    print(w, "  movabs rcx, 0x{x}\n", .{bits});
    print(w, "  movq xmm1, rcx\n", .{});
}

fn float_sse_suffix(type_id: TypeId) []const u8 {
    return switch (type_id) {
        F32_TYPE_ID => "ss",
        F64_TYPE_ID => "sd",
        else => unreachable,
    };
}

fn gen_float_expr_to_xmm0(
    context: *CodegenContext,
    w: *Writer,
    expr: Expr,
    target_type_id: TypeId,
) error{OutOfMemory}!void {
    assert(target_type_id == F32_TYPE_ID or target_type_id == F64_TYPE_ID);
    switch (expr.kind) {
        .float_literal => |value| {
            if (target_type_id == F32_TYPE_ID) {
                const bits: u32 = @bitCast(@as(f32, @floatCast(value)));
                print(w, "  mov eax, 0x{x}\n", .{bits});
                print(w, "  movd xmm0, eax\n", .{});
            } else if (target_type_id == F64_TYPE_ID) {
                const bits: u64 = @bitCast(value);
                print(w, "  movabs rax, 0x{x}\n", .{bits});
                print(w, "  movq xmm0, rax\n", .{});
            } else {
                unreachable;
            }
        },
        .identifier, .field_access, .index_access, .deref => {
            if (try_resolve_static_lvalue(context, expr)) |location| {
                if (target_type_id == F32_TYPE_ID) {
                    print(w, "  movss xmm0, dword ptr [rbp - {}]\n", .{location.rbp_offset});
                } else if (target_type_id == F64_TYPE_ID) {
                    print(w, "  movsd xmm0, qword ptr [rbp - {}]\n", .{location.rbp_offset});
                } else {
                    unreachable;
                }
            } else {
                _ = try gen_lvalue_address_to_rcx(context, w, expr);
                if (target_type_id == F32_TYPE_ID) {
                    print(w, "  movss xmm0, dword ptr [rcx]\n", .{});
                } else if (target_type_id == F64_TYPE_ID) {
                    print(w, "  movsd xmm0, qword ptr [rcx]\n", .{});
                } else {
                    unreachable;
                }
            }
        },
        .fn_call => |fn_call| {
            const target_fn_name = context.sema_result.resolve_fn_call_name(
                context.fn_name,
                expr.location,
                fn_call.name,
            );
            const fn_sign = context.sema_result.lookup_fn_by_name(target_fn_name) orelse
                panic("function {s} not found in codegen", .{target_fn_name});
            const return_type_id = if (fn_sign.return_type) |return_type|
                context.sema_result.resolve_type_expr(return_type) orelse
                    panic("return type not found in codegen", .{})
            else
                panic("void function called in float expression", .{});
            const return_type = context.sema_result.get_type(return_type_id);
            const temporary_offset = std.mem.alignForward(
                usize,
                context.current_offset + return_type.size,
                return_type.alignment,
            );
            context.current_offset = temporary_offset;

            try gen_fn_call_expr(
                context,
                w,
                fn_call,
                expr.location,
                .{ .stack_location = StackLocation.rbp_minus(temporary_offset) },
            );
            if (target_type_id == F32_TYPE_ID) {
                print(w, "  movss xmm0, dword ptr [rbp - {}]\n", .{temporary_offset});
            } else if (target_type_id == F64_TYPE_ID) {
                print(w, "  movsd xmm0, qword ptr [rbp - {}]\n", .{temporary_offset});
            } else {
                unreachable;
            }
        },
        .unary => |unary| {
            assert(unary.operator == .negate);
            try gen_float_expr_to_xmm0(context, w, unary.operand.*, target_type_id);
            if (target_type_id == F32_TYPE_ID) {
                print(w, "  movd eax, xmm0\n", .{});
                print(w, "  xor eax, 0x80000000\n", .{});
                print(w, "  movd xmm0, eax\n", .{});
            } else if (target_type_id == F64_TYPE_ID) {
                print(w, "  movq rax, xmm0\n", .{});
                print(w, "  movabs rcx, 0x8000000000000000\n", .{});
                print(w, "  xor rax, rcx\n", .{});
                print(w, "  movq xmm0, rax\n", .{});
            } else {
                unreachable;
            }
        },
        .binary => |binary| {
            try gen_float_expr_to_xmm0(context, w, binary.left.*, target_type_id);
            print(w, "  sub rsp, 16\n", .{});
            if (target_type_id == F32_TYPE_ID) {
                print(w, "  movss dword ptr [rsp], xmm0\n", .{});
            } else if (target_type_id == F64_TYPE_ID) {
                print(w, "  movsd qword ptr [rsp], xmm0\n", .{});
            } else {
                unreachable;
            }
            try gen_float_expr_to_xmm0(context, w, binary.right.*, target_type_id);
            print(w, "  movaps xmm1, xmm0\n", .{});
            if (target_type_id == F32_TYPE_ID) {
                print(w, "  movss xmm0, dword ptr [rsp]\n", .{});
            } else if (target_type_id == F64_TYPE_ID) {
                print(w, "  movsd xmm0, qword ptr [rsp]\n", .{});
            } else {
                unreachable;
            }
            print(w, "  add rsp, 16\n", .{});

            const suffix = float_sse_suffix(target_type_id);
            switch (binary.operator) {
                .add => print(w, "  add{s} xmm0, xmm1\n", .{suffix}),
                .subtract => print(w, "  sub{s} xmm0, xmm1\n", .{suffix}),
                .multiply => print(w, "  mul{s} xmm0, xmm1\n", .{suffix}),
                .divide => print(w, "  div{s} xmm0, xmm1\n", .{suffix}),
                else => panic("unsupported float binary operator {}", .{binary.operator}),
            }
        },
        .cast => |cast_expr| {
            const source_type_id = resolve_context_expr_type_id(context, cast_expr.operand.*);
            if (is_float_type(source_type_id)) {
                if (source_type_id == target_type_id) {
                    try gen_float_expr_to_xmm0(context, w, cast_expr.operand.*, target_type_id);
                } else if (source_type_id == F32_TYPE_ID and target_type_id == F64_TYPE_ID) {
                    try gen_float_expr_to_xmm0(context, w, cast_expr.operand.*, F32_TYPE_ID);
                    print(w, "  cvtss2sd xmm0, xmm0\n", .{});
                } else if (source_type_id == F64_TYPE_ID and target_type_id == F32_TYPE_ID) {
                    try gen_float_expr_to_xmm0(context, w, cast_expr.operand.*, F64_TYPE_ID);
                    print(w, "  cvtsd2ss xmm0, xmm0\n", .{});
                } else {
                    unreachable;
                }
            } else {
                try gen_expr_to_rax(context, w, cast_expr.operand.*);
                const suffix = float_sse_suffix(target_type_id);
                if (source_type_id == U64_TYPE_ID) {
                    const label_id = context.next_label_id();
                    print(w, "  test rax, rax\n", .{});
                    print(w, "  js .L_u64_to_flt_high_{}\n", .{label_id});
                    print(w, "  cvtsi2{s} xmm0, rax\n", .{suffix});
                    print(w, "  jmp .L_u64_to_flt_done_{}\n", .{label_id});
                    print(w, ".L_u64_to_flt_high_{}:\n", .{label_id});
                    print(w, "  mov rcx, rax\n", .{});
                    print(w, "  shr rax, 1\n", .{});
                    print(w, "  and rcx, 1\n", .{});
                    print(w, "  or rax, rcx\n", .{});
                    print(w, "  cvtsi2{s} xmm0, rax\n", .{suffix});
                    print(w, "  add{s} xmm0, xmm0\n", .{suffix});
                    print(w, ".L_u64_to_flt_done_{}:\n", .{label_id});
                } else {
                    print(w, "  cvtsi2{s} xmm0, rax\n", .{suffix});
                }
            }
        },
        else => panic("gen_float_expr_to_xmm0 not implemented for {}", .{std.meta.activeTag(expr.kind)}),
    }
}

fn gen_unary_expr_to_rax(context: *CodegenContext, w: *Writer, unary: UnaryExpr) error{OutOfMemory}!void {
    try gen_expr_to_rax(context, w, unary.operand.*);
    switch (unary.operator) {
        .negate => {
            print(w, "  neg rax\n", .{});
            if (!is_untyped_int(unary.operand.*)) {
                const operand_type_id = resolve_context_expr_type_id(context, unary.operand.*);
                gen_normalize_integer_in_rax(w, operand_type_id);
            }
        },
        .not_ => print(w, "  xor eax, 1\n", .{}),
    }
}

fn gen_syscall_expr_to_rax(context: *CodegenContext, w: *Writer, syscall_expr: SyscallExpr) error{OutOfMemory}!void {
    const spec = lookup_syscall(syscall_expr.name) orelse
        panic("syscall #{s} not found in codegen", .{syscall_expr.name});
    const arg_count = syscall_expr.args.items.len;
    assert(arg_count <= SYSCALL_ARG_REGISTERS.len);

    const arg_save_size = std.mem.alignForward(usize, arg_count * 8, 16);
    if (arg_save_size > 0) {
        print(w, "  sub rsp, {}\n", .{arg_save_size});
    }

    for (syscall_expr.args.items, 0..) |argument_expr, index| {
        try gen_expr_to_rax(context, w, argument_expr);
        print(w, "  mov qword ptr [rsp + {}], rax\n", .{index * 8});
    }

    for (0..arg_count) |index| {
        print(w, "  mov {s}, qword ptr [rsp + {}]\n", .{ SYSCALL_ARG_REGISTERS[index], index * 8 });
    }

    if (arg_save_size > 0) {
        print(w, "  add rsp, {}\n", .{arg_save_size});
    }

    print(w, "  mov rax, {}\n", .{spec.number});
    print(w, "  syscall\n", .{});
}

fn gen_checked_int_cast_in_rax(w: *Writer, source_type_id: TypeId, destination_type_id: TypeId) void {
    if (source_type_id == destination_type_id) return;

    const source_signed = is_signed_integer_type(source_type_id);
    const destination_signed = is_signed_integer_type(destination_type_id);
    const source_bits = integer_bit_width(source_type_id);
    const destination_bits = integer_bit_width(destination_type_id);

    if (!destination_signed) {
        if (destination_type_id == U64_TYPE_ID) {
            if (source_signed) {
                print(w, "  test rax, rax\n", .{});
                print(w, "  js __cast_check_fail\n", .{});
            }
        } else if (source_signed or source_bits > destination_bits) {
            switch (destination_type_id) {
                U8_TYPE_ID => {
                    print(w, "  cmp rax, 255\n", .{});
                    print(w, "  ja __cast_check_fail\n", .{});
                },
                U16_TYPE_ID => {
                    print(w, "  cmp rax, 65535\n", .{});
                    print(w, "  ja __cast_check_fail\n", .{});
                },
                U32_TYPE_ID => {
                    print(w, "  mov ecx, 4294967295\n", .{});
                    print(w, "  cmp rax, rcx\n", .{});
                    print(w, "  ja __cast_check_fail\n", .{});
                },
                else => unreachable,
            }
        }
    } else {
        if (source_signed) {
            if (source_bits > destination_bits) {
                switch (destination_type_id) {
                    I8_TYPE_ID => print(w, "  movsx rcx, al\n", .{}),
                    I16_TYPE_ID => print(w, "  movsx rcx, ax\n", .{}),
                    I32_TYPE_ID => print(w, "  movsxd rcx, eax\n", .{}),
                    else => unreachable,
                }
                print(w, "  cmp rax, rcx\n", .{});
                print(w, "  jne __cast_check_fail\n", .{});
            }
        } else if (source_bits >= destination_bits) {
            switch (destination_type_id) {
                I8_TYPE_ID => {
                    print(w, "  cmp rax, 127\n", .{});
                    print(w, "  ja __cast_check_fail\n", .{});
                },
                I16_TYPE_ID => {
                    print(w, "  cmp rax, 32767\n", .{});
                    print(w, "  ja __cast_check_fail\n", .{});
                },
                I32_TYPE_ID => {
                    print(w, "  cmp rax, 2147483647\n", .{});
                    print(w, "  ja __cast_check_fail\n", .{});
                },
                I64_TYPE_ID => {
                    print(w, "  test rax, rax\n", .{});
                    print(w, "  js __cast_check_fail\n", .{});
                },
                else => unreachable,
            }
        }
    }
}

fn gen_cast_expr_to_rax(context: *CodegenContext, w: *Writer, cast_expr: CastExpr) error{OutOfMemory}!void {
    const source_type_id = resolve_context_expr_type_id(context, cast_expr.operand.*);
    const destination_type_id = context.sema_result.resolve_type_expr(cast_expr.target_type) orelse
        panic("cast target type not found in codegen", .{});

    if (is_float_type(source_type_id)) {
        try gen_float_expr_to_xmm0(context, w, cast_expr.operand.*, source_type_id);
        if (source_type_id == F32_TYPE_ID) {
            print(w, "  cvtss2sd xmm0, xmm0\n", .{});
        } else if (source_type_id == F64_TYPE_ID) {
            // Already f64 in xmm0.
        } else {
            unreachable;
        }

        if (destination_type_id == U64_TYPE_ID) {
            const label_id = context.next_label_id();
            // Reject NaN and values <= -1.0 (truncation toward zero of (-1.0, 0] is 0)
            gen_load_f64_bits_to_xmm1(w, 0xbff0000000000000); // -1.0
            print(w, "  ucomisd xmm0, xmm1\n", .{});
            print(w, "  jbe __cast_check_fail\n", .{});
            // Reject values >= 2^64 (including +inf)
            gen_load_f64_bits_to_xmm1(w, 0x43f0000000000000); // 2^64
            print(w, "  ucomisd xmm0, xmm1\n", .{});
            print(w, "  jae __cast_check_fail\n", .{});
            // Split at 2^63 for unsigned 64-bit conversion
            gen_load_f64_bits_to_xmm1(w, 0x43e0000000000000); // 2^63
            print(w, "  ucomisd xmm0, xmm1\n", .{});
            print(w, "  jae .L_flt_to_u64_high_{}\n", .{label_id});
            print(w, "  cvttsd2si rax, xmm0\n", .{});
            print(w, "  jmp .L_flt_to_u64_done_{}\n", .{label_id});
            print(w, ".L_flt_to_u64_high_{}:\n", .{label_id});
            print(w, "  subsd xmm0, xmm1\n", .{});
            print(w, "  cvttsd2si rax, xmm0\n", .{});
            print(w, "  movabs rcx, 0x8000000000000000\n", .{});
            print(w, "  or rax, rcx\n", .{});
            print(w, ".L_flt_to_u64_done_{}:\n", .{label_id});
        } else {
            // Reject NaN and values < -2^63 (including -inf)
            gen_load_f64_bits_to_xmm1(w, 0xc3e0000000000000); // -2^63
            print(w, "  ucomisd xmm0, xmm1\n", .{});
            print(w, "  jb __cast_check_fail\n", .{});
            // Reject values >= 2^63 (including +inf)
            gen_load_f64_bits_to_xmm1(w, 0x43e0000000000000); // 2^63
            print(w, "  ucomisd xmm0, xmm1\n", .{});
            print(w, "  jae __cast_check_fail\n", .{});
            print(w, "  cvttsd2si rax, xmm0\n", .{});
            gen_checked_int_cast_in_rax(w, I64_TYPE_ID, destination_type_id);
        }
        return;
    }

    try gen_expr_to_rax(context, w, cast_expr.operand.*);

    if (source_type_id == destination_type_id) return;

    const destination_type = context.sema_result.get_type(destination_type_id);
    if (destination_type.kind == .pointer) {
        const pointee_type = context.sema_result.get_type(destination_type.kind.pointer.pointee_type_id);
        if (pointee_type.alignment > 1) {
            print(w, "  test rax, {}\n", .{pointee_type.alignment - 1});
            print(w, "  jnz __cast_check_fail\n", .{});
        }
        return;
    }

    gen_checked_int_cast_in_rax(w, source_type_id, destination_type_id);
}

fn is_unsigned_binary(context: *const CodegenContext, binary: BinaryExpr) bool {
    const left_untyped = is_untyped_int(binary.left.*);
    const right_untyped = is_untyped_int(binary.right.*);
    const operand_type_id: TypeId = if (!left_untyped)
        resolve_context_expr_type_id(context, binary.left.*)
    else if (!right_untyped)
        resolve_context_expr_type_id(context, binary.right.*)
    else
        return false;
    return is_unsigned_integer_type(operand_type_id);
}

fn gen_binary_expr_to_rax(context: *CodegenContext, w: *Writer, binary: BinaryExpr) error{OutOfMemory}!void {
    switch (binary.operator) {
        .and_ => {
            const label_id = context.next_label_id();
            try gen_expr_to_rax(context, w, binary.left.*);
            print(w, "  cmp rax, 0\n", .{});
            print(w, "  je .L_and_false_{}\n", .{label_id});
            try gen_expr_to_rax(context, w, binary.right.*);
            print(w, "  cmp rax, 0\n", .{});
            print(w, "  setne al\n", .{});
            print(w, "  movzx eax, al\n", .{});
            print(w, "  jmp .L_and_end_{}\n", .{label_id});
            print(w, ".L_and_false_{}:\n", .{label_id});
            print(w, "  mov rax, 0\n", .{});
            print(w, ".L_and_end_{}:\n", .{label_id});
            return;
        },
        .or_ => {
            const label_id = context.next_label_id();
            try gen_expr_to_rax(context, w, binary.left.*);
            print(w, "  cmp rax, 0\n", .{});
            print(w, "  jne .L_or_true_{}\n", .{label_id});
            try gen_expr_to_rax(context, w, binary.right.*);
            print(w, "  cmp rax, 0\n", .{});
            print(w, "  setne al\n", .{});
            print(w, "  movzx eax, al\n", .{});
            print(w, "  jmp .L_or_end_{}\n", .{label_id});
            print(w, ".L_or_true_{}:\n", .{label_id});
            print(w, "  mov rax, 1\n", .{});
            print(w, ".L_or_end_{}:\n", .{label_id});
            return;
        },
        else => {},
    }

    const left_type_id = resolve_context_expr_type_id(context, binary.left.*);
    const right_type_id = resolve_context_expr_type_id(context, binary.right.*);
    if (is_float_type(left_type_id) or is_float_type(right_type_id)) {
        const float_type_id: TypeId = if (!is_untyped_float(binary.left.*))
            left_type_id
        else if (!is_untyped_float(binary.right.*))
            right_type_id
        else
            F64_TYPE_ID;
        const suffix = float_sse_suffix(float_type_id);

        try gen_float_expr_to_xmm0(context, w, binary.left.*, float_type_id);
        print(w, "  sub rsp, 16\n", .{});
        if (float_type_id == F32_TYPE_ID) {
            print(w, "  movss dword ptr [rsp], xmm0\n", .{});
        } else if (float_type_id == F64_TYPE_ID) {
            print(w, "  movsd qword ptr [rsp], xmm0\n", .{});
        } else {
            unreachable;
        }
        try gen_float_expr_to_xmm0(context, w, binary.right.*, float_type_id);
        print(w, "  movaps xmm1, xmm0\n", .{});
        if (float_type_id == F32_TYPE_ID) {
            print(w, "  movss xmm0, dword ptr [rsp]\n", .{});
        } else if (float_type_id == F64_TYPE_ID) {
            print(w, "  movsd xmm0, qword ptr [rsp]\n", .{});
        } else {
            unreachable;
        }
        print(w, "  add rsp, 16\n", .{});

        switch (binary.operator) {
            .equal => {
                print(w, "  ucomi{s} xmm0, xmm1\n", .{suffix});
                print(w, "  sete al\n", .{});
                print(w, "  setnp cl\n", .{});
                print(w, "  and al, cl\n", .{});
                print(w, "  movzx eax, al\n", .{});
            },
            .not_equal => {
                print(w, "  ucomi{s} xmm0, xmm1\n", .{suffix});
                print(w, "  setne al\n", .{});
                print(w, "  setp cl\n", .{});
                print(w, "  or al, cl\n", .{});
                print(w, "  movzx eax, al\n", .{});
            },
            .less => {
                print(w, "  ucomi{s} xmm1, xmm0\n", .{suffix});
                print(w, "  seta al\n", .{});
                print(w, "  movzx eax, al\n", .{});
            },
            .less_equal => {
                print(w, "  ucomi{s} xmm1, xmm0\n", .{suffix});
                print(w, "  setae al\n", .{});
                print(w, "  movzx eax, al\n", .{});
            },
            .greater => {
                print(w, "  ucomi{s} xmm0, xmm1\n", .{suffix});
                print(w, "  seta al\n", .{});
                print(w, "  movzx eax, al\n", .{});
            },
            .greater_equal => {
                print(w, "  ucomi{s} xmm0, xmm1\n", .{suffix});
                print(w, "  setae al\n", .{});
                print(w, "  movzx eax, al\n", .{});
            },
            else => panic("float binary operator {} evaluated in rax", .{binary.operator}),
        }
        return;
    }

    try gen_expr_to_rax(context, w, binary.left.*);
    print(w, "  sub rsp, 16\n", .{});
    print(w, "  mov qword ptr [rsp], rax\n", .{});
    try gen_expr_to_rax(context, w, binary.right.*);
    print(w, "  mov rcx, rax\n", .{});
    print(w, "  mov rax, qword ptr [rsp]\n", .{});
    print(w, "  add rsp, 16\n", .{});

    const is_unsigned = is_unsigned_binary(context, binary);
    const left_untyped = is_untyped_int(binary.left.*);
    const right_untyped = is_untyped_int(binary.right.*);
    const arithmetic_result_type_id: ?TypeId = if (!left_untyped)
        resolve_context_expr_type_id(context, binary.left.*)
    else if (!right_untyped)
        resolve_context_expr_type_id(context, binary.right.*)
    else
        null;

    switch (binary.operator) {
        .add => print(w, "  add rax, rcx\n", .{}),
        .subtract => print(w, "  sub rax, rcx\n", .{}),
        .multiply => print(w, "  imul rax, rcx\n", .{}),
        .divide => {
            if (is_unsigned) {
                print(w, "  xor edx, edx\n", .{});
                print(w, "  div rcx\n", .{});
            } else {
                print(w, "  cqo\n", .{});
                print(w, "  idiv rcx\n", .{});
            }
        },
        .modulo => {
            if (is_unsigned) {
                print(w, "  xor edx, edx\n", .{});
                print(w, "  div rcx\n", .{});
            } else {
                print(w, "  cqo\n", .{});
                print(w, "  idiv rcx\n", .{});
            }
            print(w, "  mov rax, rdx\n", .{});
        },
        .equal => {
            print(w, "  cmp rax, rcx\n", .{});
            print(w, "  sete al\n", .{});
            print(w, "  movzx eax, al\n", .{});
        },
        .not_equal => {
            print(w, "  cmp rax, rcx\n", .{});
            print(w, "  setne al\n", .{});
            print(w, "  movzx eax, al\n", .{});
        },
        .less => {
            print(w, "  cmp rax, rcx\n", .{});
            print(w, "  {s} al\n", .{if (is_unsigned) "setb" else "setl"});
            print(w, "  movzx eax, al\n", .{});
        },
        .less_equal => {
            print(w, "  cmp rax, rcx\n", .{});
            print(w, "  {s} al\n", .{if (is_unsigned) "setbe" else "setle"});
            print(w, "  movzx eax, al\n", .{});
        },
        .greater => {
            print(w, "  cmp rax, rcx\n", .{});
            print(w, "  {s} al\n", .{if (is_unsigned) "seta" else "setg"});
            print(w, "  movzx eax, al\n", .{});
        },
        .greater_equal => {
            print(w, "  cmp rax, rcx\n", .{});
            print(w, "  {s} al\n", .{if (is_unsigned) "setae" else "setge"});
            print(w, "  movzx eax, al\n", .{});
        },
        .and_, .or_ => unreachable,
    }

    switch (binary.operator) {
        .add, .subtract, .multiply, .divide, .modulo => {
            if (arithmetic_result_type_id) |result_type_id| {
                gen_normalize_integer_in_rax(w, result_type_id);
            }
        },
        else => {},
    }
}

fn gen_fn_call_expr(
    context: *CodegenContext,
    w: *Writer,
    fn_call: FnCallExpr,
    call_location: SourceLocation,
    return_destination: ?ReturnDestination,
) error{OutOfMemory}!void {
    const target_fn_name = context.sema_result.resolve_fn_call_name(
        context.fn_name,
        call_location,
        fn_call.name,
    );
    const fn_sign = context.sema_result.lookup_fn_by_name(target_fn_name) orelse
        panic("function {s} not found in codegen", .{target_fn_name});

    const argument_stack_size = std.mem.alignForward(usize, fn_sign.args.items.len * 8, 16);

    const return_type_id: ?TypeId = if (fn_sign.return_type) |return_type|
        context.sema_result.resolve_type_expr(return_type) orelse
            panic("return type not found in codegen", .{})
    else
        null;

    const discard_buffer_size: usize = if (return_type_id != null and return_destination == null)
        std.mem.alignForward(usize, context.sema_result.get_type(return_type_id.?).size, 16)
    else
        0;
    const total_stack_allocation = argument_stack_size + discard_buffer_size;

    if (total_stack_allocation > 0) {
        print(w, "  sub rsp, {}\n", .{total_stack_allocation});
    }

    for (fn_call.args.items, fn_sign.args.items, 0..) |argument_expr, parameter, index| {
        const parameter_type_id = context.sema_result.resolve_type_expr(parameter.type_) orelse
            panic("parameter type not found in codegen", .{});
        const pass_directly = is_context_lvalue_expr(context, argument_expr) and
            resolve_context_expr_type_id(context, argument_expr) == parameter_type_id;
        if (pass_directly) {
            _ = try gen_lvalue_address_to_rcx(context, w, argument_expr);
            print(w, "  mov qword ptr [rsp + {}], rcx\n", .{index * 8});
        } else {
            const parameter_type = context.sema_result.get_type(parameter_type_id);
            const temporary_offset = std.mem.alignForward(
                usize,
                context.current_offset + parameter_type.size,
                parameter_type.alignment,
            );
            context.current_offset = temporary_offset;

            try gen_store_expr_at(
                context,
                w,
                StackLocation.rbp_minus(temporary_offset),
                parameter_type_id,
                argument_expr,
            );
            print(w, "  lea rax, [rbp - {}]\n", .{temporary_offset});
            print(w, "  mov qword ptr [rsp + {}], rax\n", .{index * 8});
        }
    }

    if (return_type_id != null) {
        if (return_destination) |destination| {
            switch (destination) {
                .stack_location => |location| switch (location.base) {
                    .rbp_minus => print(w, "  lea rdi, [rbp - {}]\n", .{location.offset}),
                    .rsp_plus => print(w, "  lea rdi, [rsp + {}]\n", .{location.offset + total_stack_allocation}),
                },
                .saved_pointer => |destination_offset| {
                    print(w, "  mov rdi, qword ptr [rsp + {}]\n", .{total_stack_allocation});
                    if (destination_offset > 0) {
                        print(w, "  add rdi, {}\n", .{destination_offset});
                    }
                },
            }
        } else {
            print(w, "  lea rdi, [rsp + {}]\n", .{argument_stack_size});
        }
    }

    print(w, "  call {s}\n", .{target_fn_name});
    if (total_stack_allocation > 0) {
        print(w, "  add rsp, {}\n", .{total_stack_allocation});
    }
}

fn size_mov(size: usize) []const u8 {
    return switch (size) {
        1 => "byte",
        2 => "word",
        4 => "dword",
        8 => "qword",
        else => panic("mov prefix not defined for {}", .{size}),
    };
}

fn register_for_size(size: usize) []const u8 {
    return switch (size) {
        1 => "al",
        2 => "ax",
        4 => "eax",
        8 => "rax",
        else => panic("register not defined for size {}", .{size}),
    };
}

fn get_var(vars: []const Var, needle: []const u8) ?Var {
    var index: usize = vars.len;
    while (index > 0) {
        index -= 1;
        const current = vars[index];
        if (std.mem.eql(u8, current.name, needle)) return current;
    }
    return null;
}

fn print(w: *Writer, comptime fmt: []const u8, args: anytype) void {
    w.print(fmt, args) catch unreachable;
}

fn test_compile_to_assembly(alloc: Allocator, source: []const u8) ![]u8 {
    var lexer = Lexer.init(source, "test.sub");
    const ast = try parse(&lexer, alloc);
    const sema_result = try sema(alloc, ast);

    var assembly: std.Io.Writer.Allocating = .init(alloc);
    try gen(alloc, &assembly.writer, ast, sema_result);
    return assembly.toOwnedSlice();
}

test "codegen simple if without else" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const assembly_output = try test_compile_to_assembly(alloc,
        \\fn sink(c: u8) {}
        \\fn main() {
        \\    if true {
        \\        sink(65);
        \\    }
        \\}
    );

    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov rax, 1\n  cmp rax, 0\n  je .L_if_end_0\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, ".L_if_end_0:\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, ".L_else_0:") == null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "jmp .L_if_end_0") == null);
}

test "codegen if elseif else" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const assembly_output = try test_compile_to_assembly(alloc,
        \\fn sink(c: u8) {}
        \\fn main() {
        \\    if false {
        \\        sink(65);
        \\    } elseif true {
        \\        sink(66);
        \\    } else {
        \\        sink(67);
        \\    }
        \\}
    );

    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  je .L_elseif_0_0\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, ".L_elseif_0_0:\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  je .L_else_0\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, ".L_else_0:\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  jmp .L_if_end_0\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, ".L_if_end_0:\n") != null);
}

test "codegen nested if generates unique labels" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const assembly_output = try test_compile_to_assembly(alloc,
        \\fn sink(c: u8) {}
        \\fn main() {
        \\    if true {
        \\        if false {
        \\            sink(65);
        \\        }
        \\    }
        \\}
    );

    try std.testing.expect(std.mem.indexOf(u8, assembly_output, ".L_if_end_0:\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, ".L_if_end_1:\n") != null);
}

test "codegen if across multiple functions and empty blocks" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const assembly_output = try test_compile_to_assembly(alloc,
        \\fn helper() {
        \\    if true {} else {}
        \\}
        \\
        \\fn main() {
        \\    var cond: i32 = 1;
        \\    if cond {
        \\        helper();
        \\    }
        \\}
    );

    try std.testing.expect(std.mem.indexOf(u8, assembly_output, ".L_else_0:\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, ".L_if_end_0:\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  movsxd rax, dword ptr [rbp - 4]\n  cmp rax, 0\n  je .L_if_end_1\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, ".L_if_end_1:\n") != null);
}

test "codegen struct init and field access" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const assembly_output = try test_compile_to_assembly(alloc,
        \\struct Box {
        \\    ch: u8,
        \\    n: i32,
        \\}
        \\
        \\fn main() {
        \\    var b: Box = @Box{ .ch = 65, .n = 1 };
        \\    if b.n {
        \\        var out: u8 = b.ch;
        \\        #write(1, &out, 1);
        \\    }
        \\}
    );

    // Box has size 8, align 4: ch at offset 0 (rbp - 8), n at offset 4 (rbp - 4)
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov byte ptr [rbp - 8], 65\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov dword ptr [rbp - 4], 1\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  movsxd rax, dword ptr [rbp - 4]\n  cmp rax, 0\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  movzx eax, byte ptr [rbp - 8]\n") != null);
}

test "codegen array string init and dynamic indexing" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const assembly_output = try test_compile_to_assembly(alloc,
        \\fn main() {
        \\    var message: [2]u8 = "Hi";
        \\    var numbers: [2]i32 = [10, 20];
        \\    var index: u64 = 1;
        \\    var first: u8 = message[0];
        \\    if numbers[index] {
        \\        var second: u8 = message[index];
        \\        #write(1, &first, 1);
        \\        #write(1, &second, 1);
        \\    }
        \\}
    );

    // message: [rbp - 2] = 'H' (72), [rbp - 1] = 'i' (105)
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov byte ptr [rbp - 2], 72\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov byte ptr [rbp - 1], 105\n") != null);
    // static constant index message[0] -> direct [rbp - 2]
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  movzx eax, byte ptr [rbp - 2]\n") != null);
    // dynamic index into i32 array -> scales by 4
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  imul rax, rax, 4\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  movsxd rax, dword ptr [rcx]\n") != null);
}

test "codegen while loop with break and continue" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const assembly_output = try test_compile_to_assembly(alloc,
        \\fn sink(c: u8) {}
        \\fn main() {
        \\    while true {
        \\        if false {
        \\            continue;
        \\        }
        \\        sink(65);
        \\        break;
        \\    }
        \\}
    );

    try std.testing.expect(std.mem.indexOf(u8, assembly_output, ".L_while_start_0:\n  mov rax, 1\n  cmp rax, 0\n  je .L_while_end_0\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  je .L_if_end_1\n  jmp .L_while_start_0\n.L_if_end_1:\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  jmp .L_while_end_0\n  jmp .L_while_start_0\n.L_while_end_0:\n") != null);
}

test "codegen nested while loops jump to innermost loop" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const assembly_output = try test_compile_to_assembly(alloc,
        \\fn main() {
        \\    while true {
        \\        while true {
        \\            if false {
        \\                continue;
        \\            }
        \\            break;
        \\        }
        \\        if false {
        \\            continue;
        \\        }
        \\        break;
        \\    }
        \\}
    );

    try std.testing.expect(std.mem.indexOf(u8, assembly_output, ".L_while_start_0:\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, ".L_while_start_1:\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  je .L_if_end_2\n  jmp .L_while_start_1\n.L_if_end_2:\n  jmp .L_while_end_1\n  jmp .L_while_start_1\n.L_while_end_1:\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  je .L_if_end_3\n  jmp .L_while_start_0\n.L_if_end_3:\n  jmp .L_while_end_0\n  jmp .L_while_start_0\n.L_while_end_0:\n") != null);
}

test "codegen static reassignment for vars, struct fields, and arrays" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const assembly_output = try test_compile_to_assembly(alloc,
        \\struct Box {
        \\    letter: u8,
        \\    value: i32,
        \\}
        \\fn main() {
        \\    var box: Box = @Box{ .letter = 65, .value = 1 };
        \\    box.letter = 66;
        \\    box.value = 42;
        \\    var letters: [2]u8 = "Hi";
        \\    letters[1] = 33;
        \\}
    );

    // Box at [rbp - 8] (size 8, align 4): letter at [rbp - 8], value at [rbp - 4]
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov byte ptr [rbp - 8], 66\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov dword ptr [rbp - 4], 42\n") != null);
    // letters at [rbp - 10] (size 2, align 1): letters[1] at [rbp - 9]
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov byte ptr [rbp - 9], 33\n") != null);
}

test "codegen dynamic array reassignment preserves destination address" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const assembly_output = try test_compile_to_assembly(alloc,
        \\struct Entry {
        \\    letter: u8,
        \\    enabled: bool,
        \\}
        \\fn main() {
        \\    var values: [2]i32 = [10, 20];
        \\    var left: u64 = 0;
        \\    var right: u64 = 1;
        \\    values[left] = values[right];
        \\
        \\    var entries: [2]Entry = [
        \\        @Entry{ .letter = 65, .enabled = false },
        \\        @Entry{ .letter = 66, .enabled = true },
        \\    ];
        \\    entries[left] = entries[right];
        \\
        \\    var words: [2][5]u8 = [
        \\        "12345",
        \\        "67890",
        \\    ];
        \\    var template: [5]u8 = "Hello";
        \\    words[right] = template;
        \\    words[left] = words[right];
        \\}
    );

    // Dynamic primitive assignment saves destination pointer, loads rvalue, restores rcx, stores dword
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  movsxd rax, dword ptr [rcx]\n  mov rcx, qword ptr [rsp]\n  mov dword ptr [rcx + 0], eax\n") != null);
    // Dynamic aggregate copy uses rcx (source) and rdx (saved destination)
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov rdx, qword ptr [rsp]\n  movzx eax, byte ptr [rcx + 0]\n  mov byte ptr [rdx + 0], al\n") != null);
    // 5-byte dynamic copy uses both dword and trailing byte transfers
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov eax, dword ptr [rcx + 0]\n  mov dword ptr [rdx + 0], eax\n  movzx eax, byte ptr [rcx + 4]\n  mov byte ptr [rdx + 4], al\n") != null);
}

test "codegen arithmetic, unary, comparison, and short-circuit operators" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const assembly_output = try test_compile_to_assembly(alloc,
        \\fn sink(c: u8) {}
        \\fn main() {
        \\    var a: i32 = (10 + 5) * 2 - 6 / 3 + 7 % 4;
        \\    var b: i32 = -a;
        \\    var letters: [3]u8 = "ABC";
        \\    var index: u64 = 1;
        \\    a = a + 1;
        \\    letters[index] = letters[index] + 1;
        \\    if b < a and !false or (a != 0) {
        \\        sink(60 + 5);
        \\        sink(letters[index + 1]);
        \\    }
        \\}
    );

    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  add rax, rcx\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  sub rax, rcx\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  imul rax, rcx\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  cqo\n  idiv rcx\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov rax, rdx\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  neg rax\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  xor eax, 1\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  cmp rax, rcx\n  setl al\n  movzx eax, al\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  cmp rax, rcx\n  setne al\n  movzx eax, al\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, ".L_and_false_") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, ".L_or_true_") != null);
}

test "codegen const-ref function parameters and caller-destination return" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const assembly_output = try test_compile_to_assembly(alloc,
        \\fn pick(flag: bool, number: i32, letter: u8) u8 {
        \\    if flag {
        \\        return letter;
        \\    }
        \\    if number {
        \\        return 66;
        \\    }
        \\    return 67;
        \\}
        \\
        \\fn main() {
        \\    var result: u8 = pick(true, 1, 65);
        \\    #write(1, &result, 1);
        \\}
    );

    // Callee saves caller-provided return pointer from rdi in [rbp - 8]
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov qword ptr [rbp - 8], rdi\n") != null);
    // Callee reads const-ref parameters directly via pointers at [rbp + 16], [rbp + 24], [rbp + 32]
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov rcx, qword ptr [rbp + 16]\n  movzx eax, byte ptr [rcx]\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov rcx, qword ptr [rbp + 24]\n  movsxd rax, dword ptr [rcx]\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov rcx, qword ptr [rbp + 32]\n  movzx eax, byte ptr [rcx]\n") != null);
    // Callee writes return value directly to caller-provided destination and jumps to epilogue
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov rcx, qword ptr [rbp - 8]\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov byte ptr [rcx + 0], 66\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  jmp .L_fn_epilogue_pick\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, ".L_fn_epilogue_pick:\n  mov rsp, rbp\n  pop rbp\n  ret\n") != null);
    // Caller materializes rvalue temporaries in [rbp - ...], passes 8-byte const pointers on [rsp + 0/8/16], and passes &result in rdi
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov byte ptr [rbp - 2], 1\n  lea rax, [rbp - 2]\n  mov qword ptr [rsp + 0], rax\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov dword ptr [rbp - 8], 1\n  lea rax, [rbp - 8]\n  mov qword ptr [rsp + 8], rax\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov byte ptr [rbp - 9], 65\n  lea rax, [rbp - 9]\n  mov qword ptr [rsp + 16], rax\n  lea rdi, [rbp - 1]\n  call pick\n") != null);
}

test "codegen const-ref lvalue passing, forwarding, aggregate return, and void early return" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const assembly_output = try test_compile_to_assembly(alloc,
        \\struct Box {
        \\    letter: u8,
        \\    code: i32,
        \\}
        \\
        \\fn make_box(letter: u8, code: i32) Box {
        \\    return @Box{ .letter = letter, .code = code };
        \\}
        \\
        \\fn emit_box(box: Box) {
        \\    if box.code {
        \\        var ch: u8 = box.letter;
        \\        #write(1, &ch, 1);
        \\        return;
        \\    }
        \\    var fallback: u8 = 88;
        \\    #write(1, &fallback, 1);
        \\}
        \\
        \\fn forward_box(box: Box) {
        \\    emit_box(box);
        \\}
        \\
        \\fn main() {
        \\    var box: Box = make_box(65, 1);
        \\    forward_box(box);
        \\}
    );

    // main passes &box directly in rdi so make_box writes straight into [rbp - 8]
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  lea rdi, [rbp - 8]\n  call make_box\n") != null);
    // main passes local Box by const-ref (pointer only, no struct copy)
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  lea rcx, [rbp - 8]\n  mov qword ptr [rsp + 0], rcx\n  call forward_box\n") != null);
    // forward_box forwards the incoming const-ref pointer directly without copying
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov rcx, qword ptr [rbp + 16]\n  mov qword ptr [rsp + 0], rcx\n  call emit_box\n") != null);
    // emit_box reads box.code via pointer + field offset 4
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov rcx, qword ptr [rbp + 16]\n  add rcx, 4\n  movsxd rax, dword ptr [rcx]\n") != null);
    // Void early return jumps to epilogue
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  jmp .L_fn_epilogue_emit_box\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, ".L_fn_epilogue_emit_box:\n") != null);
}

test "codegen 64-bit integers and mutable pointers" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const assembly_output = try test_compile_to_assembly(alloc,
        \\fn bump(pointer: *i64) {
        \\    pointer.* = pointer.* + 1;
        \\}
        \\fn main() {
        \\    var big: i64 = 5000000000;
        \\    var pointer: *i64 = &big;
        \\    bump(pointer);
        \\}
    );

    // 64-bit immediate > i32 max moves via rax into qword slot
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov rax, 5000000000\n  mov qword ptr [rbp - 8], rax\n") != null);
    // &big computes address into rcx -> rax -> qword slot
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  lea rcx, [rbp - 8]\n  mov rax, rcx\n  mov qword ptr [rbp - 16], rax\n") != null);
    // Callee dereferences const-ref pointer param to get *i64, then loads/stores qword
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov rcx, qword ptr [rbp + 16]\n  mov rax, qword ptr [rcx]\n  mov rcx, rax\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov qword ptr [rcx + 0], rax\n") != null);
}

test "codegen slices, @slice, and runtime bounds checks" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const assembly_output = try test_compile_to_assembly(alloc,
        \\fn emit_first(items: []u8) {
        \\    var first: u8 = items[0];
        \\    #write(1, &first, 1);
        \\}
        \\fn main() {
        \\    var bytes: [4]u8 = "ABCD";
        \\    var index: u64 = 2;
        \\    var ch: u8 = bytes[index];
        \\    #write(1, &ch, 1);
        \\    var sub: []u8 = @slice(bytes, 1, 3);
        \\    emit_first(sub);
        \\}
    );

    // Runtime bounds-check helper is emitted in .text with .rodata error message
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "__bounds_check_fail:\n") != null);
    // Dynamic array indexing checks against compile-time array length 4
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  cmp rax, 4\n  jae __bounds_check_fail\n") != null);
    // @slice checks end <= base_len and start <= end
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  cmp rdx, rcx\n  ja __bounds_check_fail\n  cmp rax, rdx\n  ja __bounds_check_fail\n") != null);
    // Slice indexing checks against runtime slice.len saved at [rsp + 8]
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  cmp rax, qword ptr [rsp + 8]\n  jae __bounds_check_fail\n") != null);
}

test "codegen as-cast runtime range checks" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const assembly_output = try test_compile_to_assembly(alloc,
        \\fn main() {
        \\    var a: i32 = 65;
        \\    var b: u8 = a as u8;
        \\    var c: u64 = a as u64;
        \\    var d: i64 = c as i64;
        \\    var e: i32 = d as i32;
        \\    var f: i32 = c as i32;
        \\    #write(1, &b, 1);
        \\    if e == f {
        \\        var ok: u8 = 66;
        \\        #write(1, &ok, 1);
        \\    }
        \\}
    );

    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "__cast_check_fail:\n") != null);
    // i32 -> u8 checks unsigned <= 255
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  cmp rax, 255\n  ja __cast_check_fail\n") != null);
    // i32 -> u64 and u64 -> i64 check sign bit
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  test rax, rax\n  js __cast_check_fail\n") != null);
    // i64 -> i32 checks sign-extension round-trip
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  movsxd rcx, eax\n  cmp rax, rcx\n  jne __cast_check_fail\n") != null);
    // u64 -> i32 checks unsigned <= 2147483647
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  cmp rax, 2147483647\n  ja __cast_check_fail\n") != null);
}

test "codegen linux syscalls x86-64 ABI and no builtin put_char" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const assembly_output = try test_compile_to_assembly(alloc,
        \\fn main() {
        \\    var mem: *u8 = #mmap(0, 4096, 3, 34, -1, 0);
        \\    mem[0] = 65;
        \\    #write(1, mem, 1);
        \\    #munmap(mem, 4096);
        \\    #exit(0);
        \\}
    );

    // Builtin put_char assembly stub must no longer be emitted
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "put_char:") == null);
    // #mmap loads all 6 Linux x86-64 syscall argument registers and invokes syscall 9
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov rdi, qword ptr [rsp + 0]\n  mov rsi, qword ptr [rsp + 8]\n  mov rdx, qword ptr [rsp + 16]\n  mov r10, qword ptr [rsp + 24]\n  mov r8, qword ptr [rsp + 32]\n  mov r9, qword ptr [rsp + 40]\n  add rsp, 48\n  mov rax, 9\n  syscall\n") != null);
    // #write uses syscall 1
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov rax, 1\n  syscall\n") != null);
    // #munmap uses syscall 11
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov rax, 11\n  syscall\n") != null);
    // #exit uses syscall 60
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov rax, 60\n  syscall\n") != null);
}

test "codegen c-string literals and zero-initialized declarations" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const assembly_output = try test_compile_to_assembly(alloc,
        \\fn main() {
        \\    var small_buf: [16]u8;
        \\    var large_buf: [128]u8;
        \\    var fd: i32 = #open(c"hi", 0, 0);
        \\    #read(fd, &small_buf[0], small_buf.len);
        \\    #read(fd, &large_buf[0], large_buf.len);
        \\}
    );

    // Small uninitialized buffer zeroed via qword stores
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov qword ptr [rbp - 16], 0\n  mov qword ptr [rbp - 8], 0\n") != null);
    // Large uninitialized buffer zeroed via rep stosb
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  xor eax, eax\n  mov rcx, 128\n  rep stosb\n") != null);
    // c"hi" stores 'h', 'i', and trailing NUL byte 0
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov byte ptr [rbp - 151], 104\n  mov byte ptr [rbp - 150], 105\n  mov byte ptr [rbp - 149], 0\n  lea rax, [rbp - 151]\n") != null);
}

test "codegen alignment-checked pointer cast" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const assembly_output = try test_compile_to_assembly(alloc,
        \\fn main() {
        \\    var mem: *u8 = #mmap(0, 4096, 3, 34, -1, 0);
        \\    var slices: *[]u8 = mem as *[]u8;
        \\    var ints: *i32 = mem as *i32;
        \\    var bytes: *u8 = slices as *u8;
        \\    if bytes == mem and ints == ints {
        \\        #munmap(mem, 4096);
        \\    }
        \\}
    );

    // *[]u8 requires 8-byte alignment (mask 7)
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  test rax, 7\n  jnz __cast_check_fail\n") != null);
    // *i32 requires 4-byte alignment (mask 3)
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  test rax, 3\n  jnz __cast_check_fail\n") != null);
}

test "codegen standard integer primitives (i8, u16, i16, u32) loads, stores, and casts" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const assembly_output = try test_compile_to_assembly(alloc,
        \\fn main() {
        \\    var a: i8 = -5;
        \\    var b: u16 = 50000;
        \\    var c: i16 = -20000;
        \\    var d: u32 = 4000000000;
        \\    var e: i8 = c as i8;
        \\    var f: u16 = d as u16;
        \\    var g: u32 = b as u32;
        \\    if a < 0 and b > 40000 and c < 0 and d > 3000000000 and e == a and f == b and g == d {
        \\        #exit(0);
        \\    }
        \\}
    );

    // Signed 1-byte load uses movsx, unsigned 2-byte uses movzx, signed 2-byte uses movsx, unsigned 4-byte uses mov eax
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  movsx rax, byte ptr [rbp - 1]\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  movzx eax, word ptr [rbp - 4]\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  movsx rax, word ptr [rbp - 6]\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov eax, dword ptr [rbp - 12]\n") != null);
    // Narrowing signed i16 -> i8 checks movsx rcx, al
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  movsx rcx, al\n  cmp rax, rcx\n  jne __cast_check_fail\n") != null);
    // Narrowing unsigned u32 -> u16 checks cmp rax, 65535
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  cmp rax, 65535\n  ja __cast_check_fail\n") != null);
}

test "codegen floating-point primitives (f32, f64) SSE2 arithmetic, comparisons, and casts" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const assembly_output = try test_compile_to_assembly(alloc,
        \\fn main() {
        \\    var a: f32 = 1.5;
        \\    var b: f32 = a + 2.5;
        \\    var c: f64 = b as f64 * -2.0;
        \\    var n: i32 = c as i32;
        \\    if b == 4.0 and c < 0.0 and n == -8 {
        \\        #exit(0);
        \\    }
        \\}
    );

    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  addss xmm0, xmm1\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  cvtss2sd xmm0, xmm0\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mulsd xmm0, xmm1\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  cvttsd2si rax, xmm0\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  ucomiss xmm0, xmm1\n") != null);
}

test "codegen generics monomorphization and @size_of" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const assembly_output = try test_compile_to_assembly(alloc,
        \\struct Pair<A, B> {
        \\    first: A,
        \\    second: B,
        \\}
        \\fn swap<T>(a: *T, b: *T) {
        \\    var tmp: T = a.*;
        \\    a.* = b.*;
        \\    b.* = tmp;
        \\}
        \\fn main() {
        \\    var x: i32 = 1;
        \\    var y: i32 = 2;
        \\    swap(&x, &y);
        \\    var fx: f64 = 1.5;
        \\    var fy: f64 = 2.5;
        \\    swap(&fx, &fy);
        \\    var sz: u64 = @size_of(Pair<u8, i64>);
        \\    if sz == 16 and x == 2 and fx == 2.5 {
        \\        #exit(0);
        \\    }
        \\}
    );

    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "swap__L_i32_R:\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "swap__L_f64_R:\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  call swap__L_i32_R\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  call swap__L_f64_R\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, assembly_output, "  mov rax, 16\n") != null);
}
