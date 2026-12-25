const std = @import("std");

const lexer_pkg = @import("lexer.zig");
const ast_pkg = @import("ast.zig");

const Lexer = lexer_pkg.Lexer;
const Cursor = lexer_pkg.Cursor;
const Allocator = std.mem.Allocator;
const ProgramDecl = ast_pkg.ProgramDecl;
const StructFieldDecl = ast_pkg.StructFieldDecl;
const StructFieldInit = ast_pkg.StructFieldInit;
const Stmt = ast_pkg.Stmt;
const BlockStmt = ast_pkg.BlockStmt;
const Expr = ast_pkg.Expr;
const UnaryOp = ast_pkg.UnaryOp;
const BinaryOp = ast_pkg.BinaryOp;
const TypeExpr = ast_pkg.TypeExpr;
const Ast = ast_pkg.Ast;
const Arg = ast_pkg.Arg;

const panic = std.debug.panic;

pub fn parse(l: *Lexer, alloc: Allocator) !Ast {
    l.reset();
    l.nexti();
    var decls: std.ArrayList(ProgramDecl) = .empty;
    while (l.token != .end) {
        const decl = try parse_decl(l, alloc);
        try decls.append(alloc, decl);
    }

    return Ast.create(decls);
}

fn parse_decl(l: *Lexer, alloc: Allocator) !ProgramDecl {
    if (l.token == .fn_) {
        return parse_fn_decl(l, alloc);
    } else if (l.token == .struct_) {
        return parse_struct_decl(l, alloc);
    } else if (l.token == .import_) {
        return parse_import_decl(l);
    }
    panic("panic in parse_decl with {}", .{l.token});
}

fn parse_import_decl(l: *Lexer) ProgramDecl {
    l.eat(.import_);
    l.expect(.str);
    const import_path = l.name.as_str(l.content);
    const cursor = l.previous_cursor;
    l.eat(.str);
    l.eat(.semicolon);
    return ProgramDecl.create_import(import_path, l.file_path, cursor, l.content);
}

fn parse_type(l: *Lexer, alloc: Allocator) error{OutOfMemory}!TypeExpr {
    if (l.token == .prod) {
        const cursor = l.previous_cursor;
        l.eat(.prod);

        const pointee_type = try alloc.create(TypeExpr);
        pointee_type.* = try parse_type(l, alloc);
        return TypeExpr.create_pointer(pointee_type, l.file_path, cursor, l.content);
    }

    if (l.token == .obracket) {
        const cursor = l.previous_cursor;
        l.eat(.obracket);
        if (l.token == .cbracket) {
            l.eat(.cbracket);
            const element_type = try alloc.create(TypeExpr);
            element_type.* = try parse_type(l, alloc);
            return TypeExpr.create_slice(element_type, l.file_path, cursor, l.content);
        }
        l.expect(.int);
        const raw_length = l.integer_value.?;
        if (raw_length < 0) {
            panic("array length must be non-negative, found {}", .{raw_length});
        }
        const length: usize = @intCast(raw_length);
        l.eat(.int);
        l.eat(.cbracket);

        const element_type = try alloc.create(TypeExpr);
        element_type.* = try parse_type(l, alloc);
        return TypeExpr.create_array(element_type, length, l.file_path, cursor, l.content);
    }

    l.expect(.id);
    const name = l.name.as_str(l.content);
    const cursor = l.previous_cursor;
    l.eat(.id);
    return TypeExpr.create_named(name, l.file_path, cursor, l.content);
}

fn parse_struct_decl(l: *Lexer, alloc: Allocator) !ProgramDecl {
    l.eat(.struct_);

    l.expect(.id);
    const name = l.name.as_str(l.content);
    const name_cursor = l.previous_cursor;
    l.eat(.id);

    l.eat(.obrace);
    var fields: std.ArrayList(StructFieldDecl) = .empty;
    while (l.token != .cbrace) {
        l.expect(.id);
        const field_name = l.name.as_str(l.content);
        const field_cursor = l.previous_cursor;
        l.eat(.id);

        l.eat(.colon);
        const field_type = try parse_type(l, alloc);

        try fields.append(alloc, .{
            .name = field_name,
            .type_ = field_type,
            .cursor = field_cursor,
            .file_path = l.file_path,
            .file_content = l.content,
        });

        if (l.token == .comma) {
            l.eat(.comma);
        } else {
            l.expect(.cbrace);
        }
    }
    l.eat(.cbrace);

    return ProgramDecl.create_struct(name, fields, l.file_path, name_cursor, l.content);
}

fn parse_fn_decl(l: *Lexer, alloc: Allocator) !ProgramDecl {
    l.eat(.fn_);

    // parse fn signature
    l.expect(.id);
    const id = l.name.as_str(l.content);
    const name_cursor = l.previous_cursor;
    var args: std.ArrayList(Arg) = .empty;
    l.eat(.id);

    l.eat(.oparen);
    while (l.token != .cparen) {
        l.expect(.id);
        const arg_name = l.name.as_str(l.content);
        l.eat(.id);

        l.eat(.colon);
        const type_ = try parse_type(l, alloc);
        const arg: Arg = .{ .name = arg_name, .type_ = type_ };

        try args.append(alloc, arg);

        if (l.token != .comma) {
            l.expect(.cparen);
        } else {
            l.nexti();
        }
    }

    l.eat(.cparen);
    var return_type: ?TypeExpr = null;
    if (l.token != .obrace) {
        const parsed_return_type = try parse_type(l, alloc);
        switch (parsed_return_type.as) {
            .named => |return_type_name| {
                if (std.mem.eql(u8, return_type_name, "void")) {
                    panic("void return type must not be mentioned", .{});
                }
            },
            .array, .slice, .pointer => {},
        }
        return_type = parsed_return_type;
    }

    // parse fn body
    const body = try parse_block_stmt(l, alloc);

    return ProgramDecl.create_fn(id, args, body, return_type, l.file_path, name_cursor, l.content);
}

fn parse_stmt(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Stmt {
    if (l.token == .var_) {
        // var declaration
        const stmt = parse_var_decl_stmt(l, alloc);
        l.eat(.semicolon);
        return stmt;
    } else if (l.token == .if_) {
        return parse_if_stmt(l, alloc);
    } else if (l.token == .while_) {
        return parse_while_stmt(l, alloc);
    } else if (l.token == .break_) {
        const stmt = parse_break_stmt(l);
        l.eat(.semicolon);
        return stmt;
    } else if (l.token == .continue_) {
        const stmt = parse_continue_stmt(l);
        l.eat(.semicolon);
        return stmt;
    } else if (l.token == .return_) {
        return parse_return_stmt(l, alloc);
    } else {
        // can be lvalue = rvalue
        // or rvalue
        const stmt = parse_no_var_decl_stmt(l, alloc);
        l.eat(.semicolon);
        return stmt;
    }
}

fn parse_return_stmt(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Stmt {
    const cursor = l.previous_cursor;
    l.eat(.return_);
    if (l.token == .semicolon) {
        l.eat(.semicolon);
        return Stmt.create_return(null, l.file_path, cursor, l.content);
    }
    const value = try parse_expr(l, alloc);
    l.eat(.semicolon);
    return Stmt.create_return(value, l.file_path, cursor, l.content);
}

fn parse_no_var_decl_stmt(l: *Lexer, alloc: Allocator) !Stmt {
    const lhs = try parse_expr(l, alloc);
    if (l.token == .assign) {
        l.eat(.assign);
        const rhs = try parse_expr(l, alloc);
        return Stmt.create_assign(lhs, rhs);
    }
    return Stmt.create_no_assign(lhs);
}

fn parse_var_decl_stmt(l: *Lexer, alloc: Allocator) !Stmt {
    l.eat(.var_);
    l.expect(.id);
    const name = l.name.as_str(l.content);
    l.eat(.id);
    l.eat(.colon);
    const type_ = try parse_type(l, alloc);
    var expr: ?Expr = null;
    if (l.token == .assign) {
        l.eat(.assign);
        expr = try parse_expr(l, alloc);
    }
    return Stmt.create_declare_and_assign(name, type_, expr);
}

fn parse_if_stmt(l: *Lexer, alloc: Allocator) !Stmt {
    l.eat(.if_);
    const if_eval = try parse_expr(l, alloc);
    const if_body = try parse_block_stmt(l, alloc);
    var elseif_evals: std.ArrayList(Expr) = .empty;
    var elseif_thens: std.ArrayList(BlockStmt) = .empty;

    while (l.token == .elseif) {
        l.eat(.elseif);
        const eval = try parse_expr(l, alloc);

        const then = try parse_block_stmt(l, alloc);
        try elseif_evals.append(alloc, eval);
        try elseif_thens.append(alloc, then);
    }

    var else_then: ?BlockStmt = null;

    if (l.token == .else_) {
        l.eat(.else_);
        else_then = try parse_block_stmt(l, alloc);
    }

    return Stmt.create_if(
        if_eval,
        if_body,
        elseif_evals,
        elseif_thens,
        else_then,
    );
}

fn parse_while_stmt(l: *Lexer, alloc: Allocator) !Stmt {
    l.eat(.while_);
    const condition = try parse_expr(l, alloc);
    const body = try parse_block_stmt(l, alloc);
    return Stmt.create_while(condition, body);
}

fn parse_break_stmt(l: *Lexer) Stmt {
    const cursor = l.previous_cursor;
    l.eat(.break_);
    return Stmt.create_break(l.file_path, cursor, l.content);
}

fn parse_continue_stmt(l: *Lexer) Stmt {
    const cursor = l.previous_cursor;
    l.eat(.continue_);
    return Stmt.create_continue(l.file_path, cursor, l.content);
}

fn parse_block_stmt(l: *Lexer, alloc: Allocator) !BlockStmt {
    var block: std.ArrayList(Stmt) = .empty;
    l.eat(.obrace);
    while (l.token != .cbrace) {
        const stmt = try parse_stmt(l, alloc);
        try block.append(alloc, stmt);
    }
    l.eat(.cbrace);

    return .{ .stmts = block };
}

fn create_binary_expr(
    alloc: Allocator,
    operator: BinaryOp,
    left: Expr,
    right: Expr,
    file_path: []const u8,
    cursor: Cursor,
    file_content: []const u8,
) error{OutOfMemory}!Expr {
    const left_expr = try alloc.create(Expr);
    left_expr.* = left;
    const right_expr = try alloc.create(Expr);
    right_expr.* = right;
    return Expr.create_binary(operator, left_expr, right_expr, file_path, cursor, file_content);
}

fn parse_expr(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Expr {
    return parse_or_expr(l, alloc);
}

fn parse_or_expr(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Expr {
    var left = try parse_and_expr(l, alloc);

    while (l.token == .or_) {
        const operator_cursor = l.previous_cursor;
        l.eat(.or_);
        const right = try parse_and_expr(l, alloc);
        left = try create_binary_expr(alloc, .or_, left, right, l.file_path, operator_cursor, l.content);
    }

    return left;
}

fn parse_and_expr(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Expr {
    var left = try parse_comparison_expr(l, alloc);

    while (l.token == .and_) {
        const operator_cursor = l.previous_cursor;
        l.eat(.and_);
        const right = try parse_comparison_expr(l, alloc);
        left = try create_binary_expr(alloc, .and_, left, right, l.file_path, operator_cursor, l.content);
    }

    return left;
}

fn parse_comparison_expr(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Expr {
    var left = try parse_additive_expr(l, alloc);

    while (true) {
        const operator: BinaryOp = switch (l.token) {
            .eql => .equal,
            .neq => .not_equal,
            .lt => .less,
            .le => .less_equal,
            .gt => .greater,
            .ge => .greater_equal,
            else => break,
        };
        const operator_cursor = l.previous_cursor;
        l.nexti();

        const right = try parse_additive_expr(l, alloc);
        left = try create_binary_expr(alloc, operator, left, right, l.file_path, operator_cursor, l.content);
    }

    return left;
}

fn parse_additive_expr(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Expr {
    var left = try parse_multiplicative_expr(l, alloc);

    while (l.token == .plus or l.token == .minus) {
        const operator: BinaryOp = if (l.token == .plus) .add else .subtract;
        const operator_cursor = l.previous_cursor;
        l.nexti();

        const right = try parse_multiplicative_expr(l, alloc);
        left = try create_binary_expr(alloc, operator, left, right, l.file_path, operator_cursor, l.content);
    }

    return left;
}

fn parse_multiplicative_expr(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Expr {
    var left = try parse_unary_expr(l, alloc);

    while (true) {
        const operator: BinaryOp = switch (l.token) {
            .prod => .multiply,
            .div => .divide,
            .modulo => .modulo,
            else => break,
        };
        const operator_cursor = l.previous_cursor;
        l.nexti();

        const right = try parse_unary_expr(l, alloc);
        left = try create_binary_expr(alloc, operator, left, right, l.file_path, operator_cursor, l.content);
    }

    return left;
}

fn parse_unary_expr(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Expr {
    if (l.token == .ampersand) {
        const operator_cursor = l.previous_cursor;
        l.eat(.ampersand);

        const operand_expr = try alloc.create(Expr);
        operand_expr.* = try parse_unary_expr(l, alloc);
        return Expr.create_address_of(operand_expr, l.file_path, operator_cursor, l.content);
    }

    if (l.token == .minus or l.token == .not_) {
        const operator: UnaryOp = if (l.token == .minus) .negate else .not_;
        const operator_cursor = l.previous_cursor;
        l.nexti();

        const operand_expr = try alloc.create(Expr);
        operand_expr.* = try parse_unary_expr(l, alloc);
        return Expr.create_unary(operator, operand_expr, l.file_path, operator_cursor, l.content);
    }

    return parse_postfix_expr(l, alloc);
}

fn parse_postfix_expr(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Expr {
    var expr = try parse_primary_expr(l, alloc);

    while (l.token == .dot or l.token == .obracket) {
        if (l.token == .dot) {
            l.eat(.dot);
            if (l.token == .prod) {
                const deref_cursor = l.previous_cursor;
                l.eat(.prod);

                const object_expr = try alloc.create(Expr);
                object_expr.* = expr;
                expr = Expr.create_deref(
                    object_expr,
                    l.file_path,
                    deref_cursor,
                    l.content,
                );
            } else {
                l.expect(.id);
                const field_name = l.name.as_str(l.content);
                const field_cursor = l.previous_cursor;
                l.eat(.id);

                const object_expr = try alloc.create(Expr);
                object_expr.* = expr;
                expr = Expr.create_field_access(
                    object_expr,
                    field_name,
                    l.file_path,
                    field_cursor,
                    l.content,
                );
            }
        } else {
            const index_cursor = l.previous_cursor;
            l.eat(.obracket);
            const index_expr = try alloc.create(Expr);
            index_expr.* = try parse_expr(l, alloc);
            l.eat(.cbracket);

            const object_expr = try alloc.create(Expr);
            object_expr.* = expr;
            expr = Expr.create_index_access(
                object_expr,
                index_expr,
                l.file_path,
                index_cursor,
                l.content,
            );
        }
    }

    return expr;
}

fn parse_primary_expr(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Expr {
    if (l.token == .oparen) {
        l.eat(.oparen);
        const inner_expr = try parse_expr(l, alloc);
        l.eat(.cparen);
        return inner_expr;
    } else if (l.token == .id) {
        const next_l = l.nextl();
        if (next_l.token == .oparen) {
            return parse_fn_call_expr(l, alloc);
        }
        const name = l.name.as_str(l.content);
        const cursor = l.previous_cursor;
        l.eat(.id);
        return Expr.create_var(
            name,
            l.file_path,
            cursor,
            l.content,
        );
    } else if (l.token == .at) {
        const after_at = l.nextl();
        if (after_at.token == .id and after_at.nextl().token == .oparen) {
            const builtin_name = after_at.name.as_str(l.content);
            if (std.mem.eql(u8, builtin_name, "slice")) {
                return parse_slice_expr(l, alloc);
            }
            if (std.mem.eql(u8, builtin_name, "cast")) {
                return parse_cast_expr(l, alloc);
            }
        }
        return parse_struct_init_expr(l, alloc);
    } else if (l.token == .hash) {
        return parse_syscall_expr(l, alloc);
    } else if (l.token == .obracket) {
        return parse_array_init_expr(l, alloc);
    } else if (l.token == .str) {
        return parse_str(l);
    } else if (l.token == .cstr) {
        return parse_cstr(l);
    } else if (l.token == .int) {
        const integer = l.integer_value.?;
        const cursor = l.previous_cursor;
        l.eat(.int);
        return Expr.create_int(
            integer,
            l.file_path,
            cursor,
            l.content,
        );
    } else if (l.token == .bool_) {
        const value = l.bool_value.?;
        const cursor = l.previous_cursor;
        l.eat(.bool_);
        return Expr.create_bool(
            value,
            l.file_path,
            cursor,
            l.content,
        );
    }
    panic("parse_expr panics with {}, name: {s}", .{ l.token, l.name.as_str(l.content) });
}

fn parse_slice_expr(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Expr {
    const cursor = l.previous_cursor;
    l.eat(.at);
    l.eat(.id);
    l.eat(.oparen);

    const object_expr = try alloc.create(Expr);
    object_expr.* = try parse_expr(l, alloc);
    l.eat(.comma);

    const start_expr = try alloc.create(Expr);
    start_expr.* = try parse_expr(l, alloc);
    l.eat(.comma);

    const end_expr = try alloc.create(Expr);
    end_expr.* = try parse_expr(l, alloc);
    l.eat(.cparen);

    return Expr.create_slice_expr(object_expr, start_expr, end_expr, l.file_path, cursor, l.content);
}

fn parse_cast_expr(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Expr {
    const cursor = l.previous_cursor;
    l.eat(.at);
    l.eat(.id);
    l.eat(.oparen);

    const target_type = try parse_type(l, alloc);
    l.eat(.comma);

    const operand_expr = try alloc.create(Expr);
    operand_expr.* = try parse_expr(l, alloc);
    l.eat(.cparen);

    return Expr.create_cast(target_type, operand_expr, l.file_path, cursor, l.content);
}

fn parse_struct_init_expr(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Expr {
    l.eat(.at);
    l.expect(.id);
    const type_name = l.name.as_str(l.content);
    const cursor = l.previous_cursor;
    l.eat(.id);
    l.eat(.obrace);

    var fields: std.ArrayList(StructFieldInit) = .empty;
    while (l.token != .cbrace) {
        l.eat(.dot);
        l.expect(.id);
        const field_name = l.name.as_str(l.content);
        const field_cursor = l.previous_cursor;
        l.eat(.id);

        l.eat(.assign);
        const value = try parse_expr(l, alloc);

        try fields.append(alloc, .{
            .name = field_name,
            .value = value,
            .cursor = field_cursor,
            .file_path = l.file_path,
            .file_content = l.content,
        });

        if (l.token == .comma) {
            l.eat(.comma);
        } else {
            l.expect(.cbrace);
        }
    }
    l.eat(.cbrace);

    return Expr.create_struct_init(type_name, fields, l.file_path, cursor, l.content);
}

fn parse_array_init_expr(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Expr {
    const cursor = l.previous_cursor;
    l.eat(.obracket);

    var elements: std.ArrayList(Expr) = .empty;
    while (l.token != .cbracket) {
        const element = try parse_expr(l, alloc);
        try elements.append(alloc, element);

        if (l.token == .comma) {
            l.eat(.comma);
        } else {
            l.expect(.cbracket);
        }
    }
    l.eat(.cbracket);

    return Expr.create_array_init(elements, l.file_path, cursor, l.content);
}

fn parse_str(l: *Lexer) !Expr {
    const raw_str = l.name.as_str(l.content);
    const cursor = l.previous_cursor;
    l.eat(.str);
    return Expr.create_str(
        raw_str,
        l.file_path,
        cursor,
        l.content,
    );
}

fn parse_cstr(l: *Lexer) !Expr {
    const raw_str = l.name.as_str(l.content);
    const cursor = l.previous_cursor;
    l.eat(.cstr);
    return Expr.create_cstr(
        raw_str,
        l.file_path,
        cursor,
        l.content,
    );
}

fn parse_syscall_expr(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Expr {
    const cursor = l.previous_cursor;
    l.eat(.hash);
    l.expect(.id);
    const syscall_name = l.name.as_str(l.content);
    l.eat(.id);
    l.eat(.oparen);

    var args: std.ArrayList(Expr) = .empty;
    while (l.token != .cparen) {
        const arg = try parse_expr(l, alloc);
        try args.append(alloc, arg);
        if (l.token == .comma) {
            l.eat(.comma);
        } else {
            l.expect(.cparen);
        }
    }
    l.eat(.cparen);

    return Expr.create_syscall(syscall_name, args, l.file_path, cursor, l.content);
}

fn parse_fn_call_expr(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Expr {
    const fn_name = l.name.as_str(l.content);
    const cursor = l.previous_cursor;
    l.eat(.id);
    l.eat(.oparen);
    var args: std.ArrayList(Expr) = .empty;

    while (l.token != .cparen) {
        const arg = try parse_expr(l, alloc);

        try args.append(alloc, arg);
        if (l.token == .comma) {
            l.eat(.comma);
        } else {
            l.expect(.cparen);
        }
    }
    l.eat(.cparen);

    return Expr.create_fn_call(fn_name, args, l.file_path, cursor, l.content);
}
