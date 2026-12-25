const std = @import("std");

const lexer_pkg = @import("lexer.zig");
const ast_pkg = @import("ast.zig");

const Lexer = lexer_pkg.Lexer;
const Cursor = lexer_pkg.Cursor;
const Allocator = std.mem.Allocator;
const SourceLocation = ast_pkg.SourceLocation;
const ProgramDecl = ast_pkg.ProgramDecl;
const StructFieldDecl = ast_pkg.StructFieldDecl;
const StructFieldInit = ast_pkg.StructFieldInit;
const Stmt = ast_pkg.Stmt;
const ElseIfBranch = ast_pkg.ElseIfBranch;
const BlockStmt = ast_pkg.BlockStmt;
const Expr = ast_pkg.Expr;
const UnaryOp = ast_pkg.UnaryOp;
const BinaryOp = ast_pkg.BinaryOp;
const TypeExpr = ast_pkg.TypeExpr;
const Ast = ast_pkg.Ast;
const Arg = ast_pkg.Arg;

const panic = std.debug.panic;

fn make_location(l: *const Lexer, cursor: Cursor) SourceLocation {
    return .{
        .cursor = cursor,
        .file_path = l.file_path,
        .file_content = l.content,
    };
}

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
    const location = make_location(l, l.previous_cursor);
    l.eat(.str);
    l.eat(.semicolon);
    return ProgramDecl.create_import(import_path, location);
}

fn parse_type_params(l: *Lexer, alloc: Allocator) error{OutOfMemory}!std.ArrayList([]const u8) {
    var type_params: std.ArrayList([]const u8) = .empty;
    if (l.token != .lt) {
        return type_params;
    }
    l.eat(.lt);
    while (true) {
        l.expect(.id);
        const param_name = l.name.as_str(l.content);
        l.eat(.id);
        try type_params.append(alloc, param_name);

        if (l.token == .comma) {
            l.eat(.comma);
        } else {
            break;
        }
    }
    l.eat(.gt);
    return type_params;
}

fn parse_type_args(l: *Lexer, alloc: Allocator) error{OutOfMemory}!std.ArrayList(TypeExpr) {
    var type_args: std.ArrayList(TypeExpr) = .empty;
    l.eat(.lt);
    while (true) {
        const type_arg = try parse_type(l, alloc);
        try type_args.append(alloc, type_arg);

        if (l.token == .comma) {
            l.eat(.comma);
        } else {
            break;
        }
    }
    l.eat(.gt);
    return type_args;
}

fn skip_type_expr(probe: *Lexer) bool {
    if (probe.token == .prod) {
        probe.nexti();
        return skip_type_expr(probe);
    }
    if (probe.token == .obracket) {
        probe.nexti();
        if (probe.token == .cbracket) {
            probe.nexti();
            return skip_type_expr(probe);
        }
        if (probe.token != .int) return false;
        probe.nexti();
        if (probe.token != .cbracket) return false;
        probe.nexti();
        return skip_type_expr(probe);
    }
    if (probe.token != .id) return false;
    probe.nexti();
    if (probe.token == .lt) {
        probe.nexti();
        while (true) {
            if (!skip_type_expr(probe)) return false;
            if (probe.token == .comma) {
                probe.nexti();
            } else {
                break;
            }
        }
        if (probe.token != .gt) return false;
        probe.nexti();
    }
    return true;
}

fn looks_like_generic_call(lexer_at_lt: Lexer) bool {
    var probe = lexer_at_lt;
    if (probe.token != .lt) return false;
    probe.nexti();
    while (true) {
        if (!skip_type_expr(&probe)) return false;
        if (probe.token == .comma) {
            probe.nexti();
        } else {
            break;
        }
    }
    if (probe.token != .gt) return false;
    probe.nexti();
    return probe.token == .oparen;
}

fn parse_type(l: *Lexer, alloc: Allocator) error{OutOfMemory}!TypeExpr {
    if (l.token == .prod) {
        const location = make_location(l, l.previous_cursor);
        l.eat(.prod);

        const pointee_type = try alloc.create(TypeExpr);
        pointee_type.* = try parse_type(l, alloc);
        return TypeExpr.create_pointer(pointee_type, location);
    }

    if (l.token == .obracket) {
        const location = make_location(l, l.previous_cursor);
        l.eat(.obracket);
        if (l.token == .cbracket) {
            l.eat(.cbracket);
            const element_type = try alloc.create(TypeExpr);
            element_type.* = try parse_type(l, alloc);
            return TypeExpr.create_slice(element_type, location);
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
        return TypeExpr.create_array(element_type, length, location);
    }

    l.expect(.id);
    const name = l.name.as_str(l.content);
    const location = make_location(l, l.previous_cursor);
    l.eat(.id);
    if (l.token == .lt) {
        const type_args = try parse_type_args(l, alloc);
        return TypeExpr.create_generic(name, type_args, location);
    }
    return TypeExpr.create_named(name, location);
}

fn parse_struct_decl(l: *Lexer, alloc: Allocator) !ProgramDecl {
    l.eat(.struct_);

    l.expect(.id);
    const name = l.name.as_str(l.content);
    const location = make_location(l, l.previous_cursor);
    l.eat(.id);

    const type_params = try parse_type_params(l, alloc);

    l.eat(.obrace);
    var fields: std.ArrayList(StructFieldDecl) = .empty;
    while (l.token != .cbrace) {
        l.expect(.id);
        const field_name = l.name.as_str(l.content);
        const field_location = make_location(l, l.previous_cursor);
        l.eat(.id);

        l.eat(.colon);
        const field_type = try parse_type(l, alloc);

        try fields.append(alloc, .{
            .name = field_name,
            .type_ = field_type,
            .location = field_location,
        });

        if (l.token == .comma) {
            l.eat(.comma);
        } else {
            l.expect(.cbrace);
        }
    }
    l.eat(.cbrace);

    return ProgramDecl.create_struct(name, type_params, fields, location);
}

fn parse_fn_decl(l: *Lexer, alloc: Allocator) !ProgramDecl {
    l.eat(.fn_);

    // parse fn signature
    l.expect(.id);
    const name = l.name.as_str(l.content);
    const location = make_location(l, l.previous_cursor);
    var args: std.ArrayList(Arg) = .empty;
    l.eat(.id);

    const type_params = try parse_type_params(l, alloc);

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
        switch (parsed_return_type.kind) {
            .named => |return_type_name| {
                if (std.mem.eql(u8, return_type_name, "void")) {
                    panic("void return type must not be mentioned", .{});
                }
            },
            .array, .slice, .pointer, .generic_instance => {},
        }
        return_type = parsed_return_type;
    }

    // parse fn body
    const body = try parse_block_stmt(l, alloc);

    return ProgramDecl.create_fn(name, type_params, args, body, return_type, location);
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
    const location = make_location(l, l.previous_cursor);
    l.eat(.return_);
    if (l.token == .semicolon) {
        l.eat(.semicolon);
        return Stmt.create_return(null, location);
    }
    const value = try parse_expr(l, alloc);
    l.eat(.semicolon);
    return Stmt.create_return(value, location);
}

fn parse_no_var_decl_stmt(l: *Lexer, alloc: Allocator) !Stmt {
    const lhs = try parse_expr(l, alloc);
    if (l.token == .assign) {
        const location = make_location(l, l.previous_cursor);
        l.eat(.assign);
        const rhs = try parse_expr(l, alloc);
        return Stmt.create_assign(lhs, rhs, location);
    }
    return Stmt.create_expr(lhs, lhs.location);
}

fn parse_var_decl_stmt(l: *Lexer, alloc: Allocator) !Stmt {
    const location = make_location(l, l.previous_cursor);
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
    return Stmt.create_var_decl(name, type_, expr, location);
}

fn parse_if_stmt(l: *Lexer, alloc: Allocator) !Stmt {
    const location = make_location(l, l.previous_cursor);
    l.eat(.if_);
    const condition = try parse_expr(l, alloc);
    const then_body = try parse_block_stmt(l, alloc);
    var else_if_branches: std.ArrayList(ElseIfBranch) = .empty;

    while (l.token == .elseif) {
        l.eat(.elseif);
        const branch_condition = try parse_expr(l, alloc);
        const branch_body = try parse_block_stmt(l, alloc);
        try else_if_branches.append(alloc, .{
            .condition = branch_condition,
            .body = branch_body,
        });
    }

    var else_body: ?BlockStmt = null;
    if (l.token == .else_) {
        l.eat(.else_);
        else_body = try parse_block_stmt(l, alloc);
    }

    return Stmt.create_if(condition, then_body, else_if_branches, else_body, location);
}

fn parse_while_stmt(l: *Lexer, alloc: Allocator) !Stmt {
    const location = make_location(l, l.previous_cursor);
    l.eat(.while_);
    const condition = try parse_expr(l, alloc);
    const body = try parse_block_stmt(l, alloc);
    return Stmt.create_while(condition, body, location);
}

fn parse_break_stmt(l: *Lexer) Stmt {
    const location = make_location(l, l.previous_cursor);
    l.eat(.break_);
    return Stmt.create_break(location);
}

fn parse_continue_stmt(l: *Lexer) Stmt {
    const location = make_location(l, l.previous_cursor);
    l.eat(.continue_);
    return Stmt.create_continue(location);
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
    location: SourceLocation,
) error{OutOfMemory}!Expr {
    const left_expr = try alloc.create(Expr);
    left_expr.* = left;
    const right_expr = try alloc.create(Expr);
    right_expr.* = right;
    return Expr.create_binary(operator, left_expr, right_expr, location);
}

fn parse_expr(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Expr {
    return parse_or_expr(l, alloc);
}

fn parse_or_expr(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Expr {
    var left = try parse_and_expr(l, alloc);

    while (l.token == .or_) {
        const location = make_location(l, l.previous_cursor);
        l.eat(.or_);
        const right = try parse_and_expr(l, alloc);
        left = try create_binary_expr(alloc, .or_, left, right, location);
    }

    return left;
}

fn parse_and_expr(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Expr {
    var left = try parse_comparison_expr(l, alloc);

    while (l.token == .and_) {
        const location = make_location(l, l.previous_cursor);
        l.eat(.and_);
        const right = try parse_comparison_expr(l, alloc);
        left = try create_binary_expr(alloc, .and_, left, right, location);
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
        const location = make_location(l, l.previous_cursor);
        l.nexti();

        const right = try parse_additive_expr(l, alloc);
        left = try create_binary_expr(alloc, operator, left, right, location);
    }

    return left;
}

fn parse_additive_expr(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Expr {
    var left = try parse_multiplicative_expr(l, alloc);

    while (l.token == .plus or l.token == .minus) {
        const operator: BinaryOp = if (l.token == .plus) .add else .subtract;
        const location = make_location(l, l.previous_cursor);
        l.nexti();

        const right = try parse_multiplicative_expr(l, alloc);
        left = try create_binary_expr(alloc, operator, left, right, location);
    }

    return left;
}

fn parse_multiplicative_expr(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Expr {
    var left = try parse_cast_expr(l, alloc);

    while (true) {
        const operator: BinaryOp = switch (l.token) {
            .prod => .multiply,
            .div => .divide,
            .modulo => .modulo,
            else => break,
        };
        const location = make_location(l, l.previous_cursor);
        l.nexti();

        const right = try parse_cast_expr(l, alloc);
        left = try create_binary_expr(alloc, operator, left, right, location);
    }

    return left;
}

fn parse_cast_expr(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Expr {
    var expr = try parse_unary_expr(l, alloc);

    while (l.token == .as_) {
        const location = make_location(l, l.previous_cursor);
        l.eat(.as_);
        const target_type = try parse_type(l, alloc);

        const operand_expr = try alloc.create(Expr);
        operand_expr.* = expr;
        expr = Expr.create_cast(target_type, operand_expr, location);
    }

    return expr;
}

fn parse_unary_expr(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Expr {
    if (l.token == .ampersand) {
        const location = make_location(l, l.previous_cursor);
        l.eat(.ampersand);

        const operand_expr = try alloc.create(Expr);
        operand_expr.* = try parse_unary_expr(l, alloc);
        return Expr.create_address_of(operand_expr, location);
    }

    if (l.token == .minus or l.token == .not_) {
        const operator: UnaryOp = if (l.token == .minus) .negate else .not_;
        const location = make_location(l, l.previous_cursor);
        l.nexti();

        const operand_expr = try alloc.create(Expr);
        operand_expr.* = try parse_unary_expr(l, alloc);
        return Expr.create_unary(operator, operand_expr, location);
    }

    return parse_postfix_expr(l, alloc);
}

fn parse_postfix_expr(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Expr {
    var expr = try parse_primary_expr(l, alloc);

    while (l.token == .dot or l.token == .obracket) {
        if (l.token == .dot) {
            l.eat(.dot);
            if (l.token == .prod) {
                const location = make_location(l, l.previous_cursor);
                l.eat(.prod);

                const object_expr = try alloc.create(Expr);
                object_expr.* = expr;
                expr = Expr.create_deref(object_expr, location);
            } else {
                l.expect(.id);
                const field_name = l.name.as_str(l.content);
                const location = make_location(l, l.previous_cursor);
                l.eat(.id);

                const object_expr = try alloc.create(Expr);
                object_expr.* = expr;
                expr = Expr.create_field_access(object_expr, field_name, location);
            }
        } else {
            const location = make_location(l, l.previous_cursor);
            l.eat(.obracket);
            const index_expr = try alloc.create(Expr);
            index_expr.* = try parse_expr(l, alloc);
            l.eat(.cbracket);

            const object_expr = try alloc.create(Expr);
            object_expr.* = expr;
            expr = Expr.create_index_access(object_expr, index_expr, location);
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
        if (next_l.token == .oparen or (next_l.token == .lt and looks_like_generic_call(next_l))) {
            return parse_fn_call_expr(l, alloc);
        }
        const name = l.name.as_str(l.content);
        const location = make_location(l, l.previous_cursor);
        l.eat(.id);
        return Expr.create_identifier(name, location);
    } else if (l.token == .at) {
        const after_at = l.nextl();
        if (after_at.token == .id and after_at.nextl().token == .oparen) {
            const builtin_name = after_at.name.as_str(l.content);
            if (std.mem.eql(u8, builtin_name, "slice")) {
                return parse_slice_expr(l, alloc);
            }
            if (std.mem.eql(u8, builtin_name, "size_of")) {
                return parse_size_of_expr(l, alloc);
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
        const location = make_location(l, l.previous_cursor);
        l.eat(.int);
        return Expr.create_int(integer, location);
    } else if (l.token == .float) {
        const value = l.float_value.?;
        const location = make_location(l, l.previous_cursor);
        l.eat(.float);
        return Expr.create_float(value, location);
    } else if (l.token == .bool_) {
        const value = l.bool_value.?;
        const location = make_location(l, l.previous_cursor);
        l.eat(.bool_);
        return Expr.create_bool(value, location);
    }
    panic("parse_expr panics with {}, name: {s}", .{ l.token, l.name.as_str(l.content) });
}

fn parse_slice_expr(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Expr {
    const location = make_location(l, l.previous_cursor);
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

    return Expr.create_slice_expr(object_expr, start_expr, end_expr, location);
}

fn parse_size_of_expr(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Expr {
    const location = make_location(l, l.previous_cursor);
    l.eat(.at);
    l.eat(.id);
    l.eat(.oparen);
    const target_type = try parse_type(l, alloc);
    l.eat(.cparen);
    return Expr.create_size_of(target_type, location);
}

fn parse_struct_init_expr(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Expr {
    l.eat(.at);
    l.expect(.id);
    const type_name = l.name.as_str(l.content);
    const location = make_location(l, l.previous_cursor);
    l.eat(.id);
    var type_args: std.ArrayList(TypeExpr) = .empty;
    if (l.token == .lt) {
        type_args = try parse_type_args(l, alloc);
    }
    l.eat(.obrace);

    var fields: std.ArrayList(StructFieldInit) = .empty;
    while (l.token != .cbrace) {
        l.eat(.dot);
        l.expect(.id);
        const field_name = l.name.as_str(l.content);
        const field_location = make_location(l, l.previous_cursor);
        l.eat(.id);

        l.eat(.assign);
        const value = try parse_expr(l, alloc);

        try fields.append(alloc, .{
            .name = field_name,
            .value = value,
            .location = field_location,
        });

        if (l.token == .comma) {
            l.eat(.comma);
        } else {
            l.expect(.cbrace);
        }
    }
    l.eat(.cbrace);

    return Expr.create_struct_init(type_name, type_args, fields, location);
}

fn parse_array_init_expr(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Expr {
    const location = make_location(l, l.previous_cursor);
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

    return Expr.create_array_init(elements, location);
}

fn parse_str(l: *Lexer) !Expr {
    const raw_str = l.name.as_str(l.content);
    const location = make_location(l, l.previous_cursor);
    l.eat(.str);
    return Expr.create_string(raw_str, location);
}

fn parse_cstr(l: *Lexer) !Expr {
    const raw_str = l.name.as_str(l.content);
    const location = make_location(l, l.previous_cursor);
    l.eat(.cstr);
    return Expr.create_c_string(raw_str, location);
}

fn parse_syscall_expr(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Expr {
    const location = make_location(l, l.previous_cursor);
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

    return Expr.create_syscall(syscall_name, args, location);
}

fn parse_fn_call_expr(l: *Lexer, alloc: Allocator) error{OutOfMemory}!Expr {
    const fn_name = l.name.as_str(l.content);
    const location = make_location(l, l.previous_cursor);
    l.eat(.id);
    var type_args: std.ArrayList(TypeExpr) = .empty;
    if (l.token == .lt) {
        type_args = try parse_type_args(l, alloc);
    }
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

    return Expr.create_fn_call(fn_name, type_args, args, location);
}
