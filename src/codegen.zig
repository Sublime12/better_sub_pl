const std = @import("std");

const ast_pkg = @import("ast.zig");
const types_pkg = @import("type.zig");
const sema_pkg = @import("sema.zig");

const Writer = std.Io.Writer;
const Allocator = std.mem.Allocator;
const Type = types_pkg.Type;

const Ast = ast_pkg.Ast;
const BlockStmt = ast_pkg.BlockStmt;
const Expr = ast_pkg.Expr;
const FnDecl = ast_pkg.FnDecl;
const FnCallExpr = ast_pkg.FnCallExpr;
const IfStmt = ast_pkg.IfStmt;
const SemaResult = sema_pkg.SemaResult;

const assert = std.debug.assert;
const panic = std.debug.panic;

pub fn gen(alloc: Allocator, w: *Writer, ast: Ast, sema: SemaResult) !void {
    print(
        w,
        \\.intel_syntax noprefix
        \\.global _start
        \\
        \\.text
        \\_start:
        \\  call main
        \\  mov eax, 60
        \\  xor edi, edi
        \\  syscall
        \\put_char:
        \\  push rbp
        \\  mov rbp, rsp
        \\  mov eax, 1
        \\  mov edi, 1
        \\  lea rsi, [rbp + 16]
        \\  mov edx, 1
        \\  syscall
        \\  mov rsp, rbp
        \\  pop rbp
        \\  ret
        \\
    ,
        .{},
    );

    var label_counter: usize = 0;

    for (ast.decls.items) |decl| {
        switch (decl) {
            .fn_decl => |fn_decl| try gen_fn(alloc, w, fn_decl, sema, &label_counter),
        }
    }
}

const Var = struct {
    name: []const u8,
    offset: usize,
    size: usize,

    pub fn create(name: []const u8, offset: usize, size: usize) Var {
        return .{ .name = name, .offset = offset, .size = size };
    }
};

const CodegenCtx = struct {
    alloc: Allocator,
    sema: SemaResult,
    vars: std.ArrayList(Var),
    current_offset: usize,
    label_counter: *usize,

    pub fn next_label_id(self: *CodegenCtx) usize {
        const id = self.label_counter.*;
        self.label_counter.* += 1;
        return id;
    }
};

fn calc_block_stack_size(block: BlockStmt, sema: SemaResult) usize {
    var total: usize = 0;
    for (block.stmts.items) |stmt| {
        switch (stmt) {
            .declare_and_assign => |var_decl| {
                const type_ = get_type(sema.types.items, var_decl.type_) orelse
                    panic("type {s} not found", .{var_decl.type_});
                total += type_.size;
            },
            .if_ => |if_stmt| {
                total += calc_block_stack_size(if_stmt.if_body, sema);
                for (if_stmt.elseif_thens.items) |elseif_body| {
                    total += calc_block_stack_size(elseif_body, sema);
                }
                if (if_stmt.else_then) |else_body| {
                    total += calc_block_stack_size(else_body, sema);
                }
            },
            .no_assign => {},
            .assign => panic("gen not implemented for assign", .{}),
        }
    }
    return total;
}

fn gen_fn(
    alloc: Allocator,
    w: *Writer,
    fn_decl: FnDecl,
    sema: SemaResult,
    label_counter: *usize,
) !void {
    print(w, "{s}:\n", .{fn_decl.fn_sign.name});

    const prelude =
        \\  push rbp
        \\  mov rbp, rsp
        \\
    ;
    print(w, "{s}", .{prelude});

    const raw_stack_size = calc_block_stack_size(fn_decl.body, sema);
    const stack_size = std.mem.alignForward(usize, raw_stack_size, 16);
    if (stack_size > 0) {
        print(w, "  sub rsp, {}\n", .{stack_size});
    }

    var ctx: CodegenCtx = .{
        .alloc = alloc,
        .sema = sema,
        .vars = .empty,
        .current_offset = 0,
        .label_counter = label_counter,
    };
    defer ctx.vars.deinit(alloc);

    try gen_block(&ctx, w, fn_decl.body);

    const teardown =
        \\  mov rsp, rbp
        \\  pop rbp
        \\  ret
        \\
    ;
    print(w, "{s}", .{teardown});
}

fn gen_block(ctx: *CodegenCtx, w: *Writer, block: BlockStmt) error{OutOfMemory}!void {
    const saved_vars_len = ctx.vars.items.len;
    defer ctx.vars.items.len = saved_vars_len;

    for (block.stmts.items) |stmt| {
        switch (stmt) {
            .declare_and_assign => |decl_assign| {
                const type_ = get_type(ctx.sema.types.items, decl_assign.type_) orelse
                    panic("type {s} not found", .{decl_assign.type_});
                const new_offset = ctx.current_offset + type_.size;

                switch (decl_assign.value.as) {
                    .arith => |arith| {
                        print(w, "  mov {s} ptr [rbp - {}], {}\n", .{
                            size_mov(type_.size),
                            new_offset,
                            arith.i32_value,
                        });
                    },
                    .bool_ => |b| {
                        const val: u8 = if (b.value) 1 else 0;
                        print(w, "  mov {s} ptr [rbp - {}], {}\n", .{
                            size_mov(type_.size),
                            new_offset,
                            val,
                        });
                    },
                    .var_, .fn_call => {
                        try gen_expr_to_eax(ctx, w, decl_assign.value);
                        print(w, "  mov {s} ptr [rbp - {}], {s}\n", .{
                            size_mov(type_.size),
                            new_offset,
                            reg_for_size(type_.size),
                        });
                    },
                    .str => panic("panic with {}", .{std.meta.activeTag(decl_assign.value.as)}),
                }

                ctx.current_offset = new_offset;
                try ctx.vars.append(ctx.alloc, Var.create(decl_assign.var_, new_offset, type_.size));
            },
            .no_assign => |no_assign| {
                switch (no_assign.rvalue.as) {
                    .fn_call => |fn_call| try gen_fn_call_expr(ctx, w, fn_call),
                    .arith, .bool_, .str, .var_ => panic(
                        "panic with {}",
                        .{std.meta.activeTag(no_assign.rvalue.as)},
                    ),
                }
            },
            .if_ => |if_stmt| {
                try gen_if_stmt(ctx, w, if_stmt);
            },
            .assign => panic("gen not implemented for assign", .{}),
        }
    }
}

fn gen_if_stmt(ctx: *CodegenCtx, w: *Writer, if_stmt: IfStmt) error{OutOfMemory}!void {
    assert(if_stmt.elseif_evals.items.len == if_stmt.elseif_thens.items.len);

    const if_id = ctx.next_label_id();
    const num_elseifs = if_stmt.elseif_evals.items.len;
    const has_else = if_stmt.else_then != null;

    try gen_expr_to_eax(ctx, w, if_stmt.if_eval);
    print(w, "  cmp eax, 0\n", .{});
    if (num_elseifs > 0) {
        print(w, "  je .L_elseif_{}_0\n", .{if_id});
    } else if (has_else) {
        print(w, "  je .L_else_{}\n", .{if_id});
    } else {
        print(w, "  je .L_if_end_{}\n", .{if_id});
    }

    try gen_block(ctx, w, if_stmt.if_body);
    if (num_elseifs > 0 or has_else) {
        print(w, "  jmp .L_if_end_{}\n", .{if_id});
    }

    for (if_stmt.elseif_evals.items, if_stmt.elseif_thens.items, 0..) |eval, then_block, i| {
        print(w, ".L_elseif_{}_{}:\n", .{ if_id, i });
        try gen_expr_to_eax(ctx, w, eval);
        print(w, "  cmp eax, 0\n", .{});

        const is_last_elseif = (i + 1 == num_elseifs);
        if (!is_last_elseif) {
            print(w, "  je .L_elseif_{}_{}\n", .{ if_id, i + 1 });
        } else if (has_else) {
            print(w, "  je .L_else_{}\n", .{if_id});
        } else {
            print(w, "  je .L_if_end_{}\n", .{if_id});
        }

        try gen_block(ctx, w, then_block);
        if (!is_last_elseif or has_else) {
            print(w, "  jmp .L_if_end_{}\n", .{if_id});
        }
    }

    if (if_stmt.else_then) |else_block| {
        print(w, ".L_else_{}:\n", .{if_id});
        try gen_block(ctx, w, else_block);
    }

    print(w, ".L_if_end_{}:\n", .{if_id});
}

fn gen_expr_to_eax(ctx: *CodegenCtx, w: *Writer, expr: Expr) error{OutOfMemory}!void {
    switch (expr.as) {
        .arith => |arith| {
            print(w, "  mov eax, {}\n", .{arith.i32_value});
        },
        .bool_ => |b| {
            const val: u8 = if (b.value) 1 else 0;
            print(w, "  mov eax, {}\n", .{val});
        },
        .var_ => |var_name| {
            const var_ = get_var(ctx.vars.items, var_name) orelse
                panic("var {s} not found in codegen", .{var_name});
            switch (var_.size) {
                1 => print(w, "  movzx eax, byte ptr [rbp - {}]\n", .{var_.offset}),
                4 => print(w, "  mov eax, dword ptr [rbp - {}]\n", .{var_.offset}),
                else => panic("load not defined for size {}", .{var_.size}),
            }
        },
        .fn_call => |fn_call| {
            try gen_fn_call_expr(ctx, w, fn_call);
        },
        .str => panic("gen_expr_to_eax not implemented for str", .{}),
    }
}

fn gen_fn_call_expr(ctx: *CodegenCtx, w: *Writer, fn_call: FnCallExpr) error{OutOfMemory}!void {
    var offset: usize = 0;

    print(w, "  sub rsp, 16\n", .{});
    for (fn_call.args.items) |arg| {
        switch (arg.as) {
            .arith => |arith| {
                print(w, "  mov byte ptr [rsp + {}], {}\n", .{ offset, arith.i32_value });
            },
            .bool_ => |b| {
                const val: u8 = if (b.value) 1 else 0;
                print(w, "  mov byte ptr [rsp + {}], {}\n", .{ offset, val });
            },
            .var_, .fn_call => {
                try gen_expr_to_eax(ctx, w, arg);
                print(w, "  mov byte ptr [rsp + {}], al\n", .{offset});
            },
            .str => panic("gen_fn_call_expr not implemented for str", .{}),
        }
        offset += 4;
    }
    print(w, "  call {s}\n", .{fn_call.name});
    print(w, "  add rsp, 16\n", .{});
}

fn size_mov(size: usize) []const u8 {
    return switch (size) {
        1 => "byte",
        4 => "dword",
        else => panic("mov prefix not defined for {}", .{size}),
    };
}

fn reg_for_size(size: usize) []const u8 {
    return switch (size) {
        1 => "al",
        4 => "eax",
        else => panic("register not defined for size {}", .{size}),
    };
}

fn get_type(types: []const Type, needle: []const u8) ?Type {
    var i: usize = types.len;
    while (i > 0) {
        i -= 1;
        const cur = types[i];
        if (std.mem.eql(u8, cur.name, needle)) return cur;
    }
    return null;
}

fn get_var(vars: []const Var, needle: []const u8) ?Var {
    var i: usize = vars.len;
    while (i > 0) {
        i -= 1;
        const cur = vars[i];
        if (std.mem.eql(u8, cur.name, needle)) return cur;
    }
    return null;
}

fn print(w: *Writer, comptime fmt: []const u8, args: anytype) void {
    w.print(fmt, args) catch unreachable;
}

fn testCompileToAsm(alloc: Allocator, source: []const u8) ![]u8 {
    const lexer_pkg = @import("lexer.zig");
    const parser_pkg = @import("parser.zig");

    var l = lexer_pkg.Lexer.init(source, "test.sub");
    const ast = try parser_pkg.parse(&l, alloc);
    const sema_res = try sema_pkg.sema(alloc, &ast);

    var assembly: std.Io.Writer.Allocating = .init(alloc);
    try gen(alloc, &assembly.writer, ast, sema_res);
    return assembly.toOwnedSlice();
}

test "codegen simple if without else" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const asm_out = try testCompileToAsm(alloc,
        \\fn main() {
        \\    if true {
        \\        put_char(65);
        \\    }
        \\}
    );

    try std.testing.expect(std.mem.indexOf(u8, asm_out, "  mov eax, 1\n  cmp eax, 0\n  je .L_if_end_0\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, asm_out, ".L_if_end_0:\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, asm_out, ".L_else_0:") == null);
    try std.testing.expect(std.mem.indexOf(u8, asm_out, "jmp .L_if_end_0") == null);
}

test "codegen if elseif else" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const asm_out = try testCompileToAsm(alloc,
        \\fn main() {
        \\    if false {
        \\        put_char(65);
        \\    } elseif true {
        \\        put_char(66);
        \\    } else {
        \\        put_char(67);
        \\    }
        \\}
    );

    try std.testing.expect(std.mem.indexOf(u8, asm_out, "  je .L_elseif_0_0\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, asm_out, ".L_elseif_0_0:\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, asm_out, "  je .L_else_0\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, asm_out, ".L_else_0:\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, asm_out, "  jmp .L_if_end_0\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, asm_out, ".L_if_end_0:\n") != null);
}

test "codegen nested if generates unique labels" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const asm_out = try testCompileToAsm(alloc,
        \\fn main() {
        \\    if true {
        \\        if false {
        \\            put_char(65);
        \\        }
        \\    }
        \\}
    );

    try std.testing.expect(std.mem.indexOf(u8, asm_out, ".L_if_end_0:\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, asm_out, ".L_if_end_1:\n") != null);
}

test "codegen if across multiple functions and empty blocks" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const asm_out = try testCompileToAsm(alloc,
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

    try std.testing.expect(std.mem.indexOf(u8, asm_out, ".L_else_0:\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, asm_out, ".L_if_end_0:\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, asm_out, "  mov eax, dword ptr [rbp - 4]\n  cmp eax, 0\n  je .L_if_end_1\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, asm_out, ".L_if_end_1:\n") != null);
}
