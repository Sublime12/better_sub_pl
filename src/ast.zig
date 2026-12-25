const std = @import("std");

const lexer_pkg = @import("lexer.zig");

const Cursor = lexer_pkg.Cursor;
const Writer = std.Io.Writer;

pub const SourceLocation = struct {
    cursor: Cursor = .empty,
    file_path: []const u8 = "",
    file_content: []const u8 = "",

    pub const empty: SourceLocation = .{};
};

//////////// TypeExpr structs

pub const ArrayTypeExpr = struct {
    element_type: *TypeExpr,
    length: usize,
};

pub const SliceTypeExpr = struct {
    element_type: *TypeExpr,
};

pub const PointerTypeExpr = struct {
    pointee_type: *TypeExpr,
};

pub const GenericTypeExpr = struct {
    name: []const u8,
    type_args: std.ArrayList(TypeExpr),
};

pub const TypeExprKind = union(enum) {
    named: []const u8,
    array: ArrayTypeExpr,
    slice: SliceTypeExpr,
    pointer: PointerTypeExpr,
    generic_instance: GenericTypeExpr,
};

pub const TypeExpr = struct {
    const Self = @This();

    location: SourceLocation = .empty,
    kind: TypeExprKind,

    pub fn create_named(name: []const u8, location: SourceLocation) TypeExpr {
        return .{
            .location = location,
            .kind = .{ .named = name },
        };
    }

    pub fn create_array(element_type: *TypeExpr, length: usize, location: SourceLocation) TypeExpr {
        return .{
            .location = location,
            .kind = .{ .array = .{
                .element_type = element_type,
                .length = length,
            } },
        };
    }

    pub fn create_slice(element_type: *TypeExpr, location: SourceLocation) TypeExpr {
        return .{
            .location = location,
            .kind = .{ .slice = .{
                .element_type = element_type,
            } },
        };
    }

    pub fn create_pointer(pointee_type: *TypeExpr, location: SourceLocation) TypeExpr {
        return .{
            .location = location,
            .kind = .{ .pointer = .{
                .pointee_type = pointee_type,
            } },
        };
    }

    pub fn create_generic(
        name: []const u8,
        type_args: std.ArrayList(TypeExpr),
        location: SourceLocation,
    ) TypeExpr {
        return .{
            .location = location,
            .kind = .{ .generic_instance = .{
                .name = name,
                .type_args = type_args,
            } },
        };
    }

    pub fn create_builtin(name: []const u8) TypeExpr {
        return .{
            .kind = .{ .named = name },
        };
    }

    pub fn print(self: Self, writer: *Writer) Writer.Error!void {
        switch (self.kind) {
            .named => |name| try writer.print("{s}", .{name}),
            .array => |array_type| {
                try writer.print("[{}]", .{array_type.length});
                try array_type.element_type.print(writer);
            },
            .slice => |slice_type| {
                try writer.print("[]", .{});
                try slice_type.element_type.print(writer);
            },
            .pointer => |pointer_type| {
                try writer.print("*", .{});
                try pointer_type.pointee_type.print(writer);
            },
            .generic_instance => |generic_type| {
                try writer.print("{s}<", .{generic_type.name});
                for (generic_type.type_args.items, 0..) |type_arg, index| {
                    try type_arg.print(writer);
                    if (index < generic_type.type_args.items.len - 1) {
                        try writer.print(", ", .{});
                    }
                }
                try writer.print(">", .{});
            },
        }
    }
};

//////////// Program declarations

pub const Ast = struct {
    const Self = @This();

    decls: std.ArrayList(ProgramDecl),

    pub fn create(decls: std.ArrayList(ProgramDecl)) Ast {
        return .{ .decls = decls };
    }

    pub fn print(self: Self, writer: *Writer) Writer.Error!void {
        for (self.decls.items) |decl| {
            try decl.print(writer, 0);
            try writer.print("\n\n", .{});
        }
    }
};

pub const ProgramDeclKind = union(enum) {
    import_decl: ImportDecl,
    struct_decl: StructDecl,
    fn_decl: FnDecl,
};

pub const ProgramDecl = struct {
    const Self = @This();

    location: SourceLocation = .empty,
    kind: ProgramDeclKind,

    pub fn create_import(path: []const u8, location: SourceLocation) ProgramDecl {
        return .{
            .location = location,
            .kind = .{ .import_decl = .{ .path = path } },
        };
    }

    pub fn create_struct(
        name: []const u8,
        type_params: std.ArrayList([]const u8),
        fields: std.ArrayList(StructFieldDecl),
        location: SourceLocation,
    ) ProgramDecl {
        return .{
            .location = location,
            .kind = .{ .struct_decl = .{
                .name = name,
                .type_params = type_params,
                .fields = fields,
            } },
        };
    }

    pub fn create_fn(
        name: []const u8,
        type_params: std.ArrayList([]const u8),
        args: std.ArrayList(Arg),
        body: BlockStmt,
        return_type: ?TypeExpr,
        location: SourceLocation,
    ) ProgramDecl {
        return .{
            .location = location,
            .kind = .{ .fn_decl = .{
                .signature = .{
                    .name = name,
                    .type_params = type_params,
                    .args = args,
                    .return_type = return_type,
                    .location = location,
                },
                .body = body,
            } },
        };
    }

    pub fn print(self: Self, writer: *Writer, indent: usize) Writer.Error!void {
        switch (self.kind) {
            .import_decl => |import_decl| try import_decl.print(writer, indent),
            .struct_decl => |struct_decl| try struct_decl.print(writer, indent),
            .fn_decl => |fn_decl| try fn_decl.print(writer, indent),
        }
    }
};

pub const ImportDecl = struct {
    const Self = @This();

    path: []const u8,

    pub fn print(self: Self, writer: *Writer, indent: usize) Writer.Error!void {
        try print_indent(writer, indent);
        try writer.print("import \"{s}\";", .{self.path});
    }
};

pub const StructFieldDecl = struct {
    name: []const u8,
    type_: TypeExpr,
    location: SourceLocation = .empty,
};

pub const StructDecl = struct {
    const Self = @This();

    name: []const u8,
    type_params: std.ArrayList([]const u8) = .empty,
    fields: std.ArrayList(StructFieldDecl),

    pub fn print(self: Self, writer: *Writer, indent: usize) Writer.Error!void {
        try print_indent(writer, indent);
        try writer.print("struct {s}", .{self.name});
        if (self.type_params.items.len > 0) {
            try writer.print("<", .{});
            for (self.type_params.items, 0..) |type_param, index| {
                try writer.print("{s}", .{type_param});
                if (index < self.type_params.items.len - 1) {
                    try writer.print(", ", .{});
                }
            }
            try writer.print(">", .{});
        }
        try writer.print(" {{\n", .{});
        for (self.fields.items) |field| {
            try print_indent(writer, indent + 1);
            try writer.print("{s}: ", .{field.name});
            try field.type_.print(writer);
            try writer.print(",\n", .{});
        }
        try print_indent(writer, indent);
        try writer.print("}}", .{});
    }
};

pub const FnSignature = struct {
    name: []const u8,
    type_params: std.ArrayList([]const u8) = .empty,
    args: std.ArrayList(Arg),
    return_type: ?TypeExpr,
    location: SourceLocation = .empty,
};

pub const FnDecl = struct {
    const Self = @This();

    signature: FnSignature,
    body: BlockStmt,

    pub fn print(self: Self, writer: *Writer, indent: usize) Writer.Error!void {
        try print_indent(writer, indent);
        try writer.print("fn {s}", .{self.signature.name});
        if (self.signature.type_params.items.len > 0) {
            try writer.print("<", .{});
            for (self.signature.type_params.items, 0..) |type_param, index| {
                try writer.print("{s}", .{type_param});
                if (index < self.signature.type_params.items.len - 1) {
                    try writer.print(", ", .{});
                }
            }
            try writer.print(">", .{});
        }
        try writer.print("(", .{});
        for (self.signature.args.items, 0..) |arg, index| {
            try writer.print("{s}: ", .{arg.name});
            try arg.type_.print(writer);
            if (index < self.signature.args.items.len - 1) {
                try writer.print(", ", .{});
            }
        }

        if (self.signature.return_type) |return_type| {
            try writer.print(") ", .{});
            try return_type.print(writer);
            try writer.print(" {{\n", .{});
        } else {
            try writer.print(") {{\n", .{});
        }

        for (self.body.stmts.items) |stmt| {
            try stmt.print(writer, indent + 1);
        }

        try print_indent(writer, indent);
        try writer.print("}}", .{});
    }
};

pub const Arg = struct {
    name: []const u8,
    type_: TypeExpr,
};

pub const BlockStmt = struct {
    stmts: std.ArrayList(Stmt),
};

//////////// Expr structs

pub const ExprKind = union(enum) {
    int_literal: i128,
    float_literal: f64,
    bool_literal: bool,
    string_literal: []const u8,
    c_string_literal: []const u8,
    identifier: []const u8,
    unary: UnaryExpr,
    binary: BinaryExpr,
    fn_call: FnCallExpr,
    syscall: SyscallExpr,
    struct_init: StructInitExpr,
    field_access: FieldAccessExpr,
    array_init: ArrayInitExpr,
    index_access: IndexAccessExpr,
    slice_expr: SliceExpr,
    cast: CastExpr,
    size_of: SizeOfExpr,
    address_of: AddressOfExpr,
    deref: DerefExpr,
};

pub const Expr = struct {
    const Self = @This();

    location: SourceLocation = .empty,
    kind: ExprKind,

    pub fn create_int(value: i128, location: SourceLocation) Expr {
        return .{
            .location = location,
            .kind = .{ .int_literal = value },
        };
    }

    pub fn create_float(value: f64, location: SourceLocation) Expr {
        return .{
            .location = location,
            .kind = .{ .float_literal = value },
        };
    }

    pub fn create_bool(value: bool, location: SourceLocation) Expr {
        return .{
            .location = location,
            .kind = .{ .bool_literal = value },
        };
    }

    pub fn create_string(content: []const u8, location: SourceLocation) Expr {
        return .{
            .location = location,
            .kind = .{ .string_literal = content },
        };
    }

    pub fn create_c_string(content: []const u8, location: SourceLocation) Expr {
        return .{
            .location = location,
            .kind = .{ .c_string_literal = content },
        };
    }

    pub fn create_identifier(name: []const u8, location: SourceLocation) Expr {
        return .{
            .location = location,
            .kind = .{ .identifier = name },
        };
    }

    pub fn create_unary(operator: UnaryOp, operand: *Expr, location: SourceLocation) Expr {
        return .{
            .location = location,
            .kind = .{ .unary = .{
                .operator = operator,
                .operand = operand,
            } },
        };
    }

    pub fn create_binary(operator: BinaryOp, left: *Expr, right: *Expr, location: SourceLocation) Expr {
        return .{
            .location = location,
            .kind = .{ .binary = .{
                .operator = operator,
                .left = left,
                .right = right,
            } },
        };
    }

    pub fn create_fn_call(
        name: []const u8,
        type_args: std.ArrayList(TypeExpr),
        args: std.ArrayList(Expr),
        location: SourceLocation,
    ) Expr {
        return .{
            .location = location,
            .kind = .{ .fn_call = .{
                .name = name,
                .type_args = type_args,
                .args = args,
            } },
        };
    }

    pub fn create_syscall(name: []const u8, args: std.ArrayList(Expr), location: SourceLocation) Expr {
        return .{
            .location = location,
            .kind = .{ .syscall = .{
                .name = name,
                .args = args,
            } },
        };
    }

    pub fn create_struct_init(
        type_name: []const u8,
        type_args: std.ArrayList(TypeExpr),
        fields: std.ArrayList(StructFieldInit),
        location: SourceLocation,
    ) Expr {
        return .{
            .location = location,
            .kind = .{ .struct_init = .{
                .type_name = type_name,
                .type_args = type_args,
                .fields = fields,
            } },
        };
    }

    pub fn create_field_access(object: *Expr, field: []const u8, location: SourceLocation) Expr {
        return .{
            .location = location,
            .kind = .{ .field_access = .{
                .object = object,
                .field = field,
            } },
        };
    }

    pub fn create_array_init(elements: std.ArrayList(Expr), location: SourceLocation) Expr {
        return .{
            .location = location,
            .kind = .{ .array_init = .{
                .elements = elements,
            } },
        };
    }

    pub fn create_index_access(object: *Expr, index: *Expr, location: SourceLocation) Expr {
        return .{
            .location = location,
            .kind = .{ .index_access = .{
                .object = object,
                .index = index,
            } },
        };
    }

    pub fn create_slice_expr(object: *Expr, start: *Expr, end: *Expr, location: SourceLocation) Expr {
        return .{
            .location = location,
            .kind = .{ .slice_expr = .{
                .object = object,
                .start = start,
                .end = end,
            } },
        };
    }

    pub fn create_cast(target_type: TypeExpr, operand: *Expr, location: SourceLocation) Expr {
        return .{
            .location = location,
            .kind = .{ .cast = .{
                .target_type = target_type,
                .operand = operand,
            } },
        };
    }

    pub fn create_size_of(target_type: TypeExpr, location: SourceLocation) Expr {
        return .{
            .location = location,
            .kind = .{ .size_of = .{
                .target_type = target_type,
            } },
        };
    }

    pub fn create_address_of(operand: *Expr, location: SourceLocation) Expr {
        return .{
            .location = location,
            .kind = .{ .address_of = .{
                .operand = operand,
            } },
        };
    }

    pub fn create_deref(operand: *Expr, location: SourceLocation) Expr {
        return .{
            .location = location,
            .kind = .{ .deref = .{
                .operand = operand,
            } },
        };
    }

    pub fn print(self: Self, writer: *Writer) Writer.Error!void {
        switch (self.kind) {
            .int_literal => |value| try writer.print("{}", .{value}),
            .float_literal => |value| try writer.print("{d}", .{value}),
            .bool_literal => |value| try writer.print("{}", .{value}),
            .string_literal => |value| try writer.print("\"{s}\"", .{value}),
            .c_string_literal => |value| try writer.print("c\"{s}\"", .{value}),
            .identifier => |name| try writer.print("{s}", .{name}),
            .unary => |unary| try unary.print(writer),
            .binary => |binary| try binary.print(writer),
            .fn_call => |fn_call| try fn_call.print(writer),
            .syscall => |syscall_expr| try syscall_expr.print(writer),
            .struct_init => |struct_init| try struct_init.print(writer),
            .field_access => |field_access| try field_access.print(writer),
            .array_init => |array_init| try array_init.print(writer),
            .index_access => |index_access| try index_access.print(writer),
            .slice_expr => |slice_expr| try slice_expr.print(writer),
            .cast => |cast_expr| try cast_expr.print(writer),
            .size_of => |size_of_expr| try size_of_expr.print(writer),
            .address_of => |address_of| try address_of.print(writer),
            .deref => |deref| try deref.print(writer),
        }
    }
};

pub const UnaryOp = enum {
    negate,
    not_,
};

pub const UnaryExpr = struct {
    const Self = @This();

    operator: UnaryOp,
    operand: *Expr,

    pub fn print(self: Self, writer: *Writer) Writer.Error!void {
        const operator_symbol = switch (self.operator) {
            .negate => "-",
            .not_ => "!",
        };
        try writer.print("({s}", .{operator_symbol});
        try self.operand.print(writer);
        try writer.print(")", .{});
    }
};

pub const BinaryOp = enum {
    add,
    subtract,
    multiply,
    divide,
    modulo,
    equal,
    not_equal,
    less,
    less_equal,
    greater,
    greater_equal,
    and_,
    or_,
};

pub const BinaryExpr = struct {
    const Self = @This();

    operator: BinaryOp,
    left: *Expr,
    right: *Expr,

    pub fn print(self: Self, writer: *Writer) Writer.Error!void {
        const operator_symbol = switch (self.operator) {
            .add => "+",
            .subtract => "-",
            .multiply => "*",
            .divide => "/",
            .modulo => "%",
            .equal => "==",
            .not_equal => "!=",
            .less => "<",
            .less_equal => "<=",
            .greater => ">",
            .greater_equal => ">=",
            .and_ => "and",
            .or_ => "or",
        };
        try writer.print("(", .{});
        try self.left.print(writer);
        try writer.print(" {s} ", .{operator_symbol});
        try self.right.print(writer);
        try writer.print(")", .{});
    }
};

pub const AddressOfExpr = struct {
    const Self = @This();

    operand: *Expr,

    pub fn print(self: Self, writer: *Writer) Writer.Error!void {
        try writer.print("(&", .{});
        try self.operand.print(writer);
        try writer.print(")", .{});
    }
};

pub const DerefExpr = struct {
    const Self = @This();

    operand: *Expr,

    pub fn print(self: Self, writer: *Writer) Writer.Error!void {
        try self.operand.print(writer);
        try writer.print(".*", .{});
    }
};

pub const StructFieldInit = struct {
    name: []const u8,
    value: Expr,
    location: SourceLocation = .empty,
};

pub const StructInitExpr = struct {
    const Self = @This();

    type_name: []const u8,
    type_args: std.ArrayList(TypeExpr) = .empty,
    fields: std.ArrayList(StructFieldInit),

    pub fn print(self: Self, writer: *Writer) Writer.Error!void {
        try writer.print("@{s}", .{self.type_name});
        if (self.type_args.items.len > 0) {
            try writer.print("<", .{});
            for (self.type_args.items, 0..) |type_arg, index| {
                try type_arg.print(writer);
                if (index < self.type_args.items.len - 1) {
                    try writer.print(", ", .{});
                }
            }
            try writer.print(">", .{});
        }
        try writer.print("{{ ", .{});
        for (self.fields.items, 0..) |field, index| {
            try writer.print(".{s} = ", .{field.name});
            try field.value.print(writer);
            if (index < self.fields.items.len - 1) {
                try writer.print(", ", .{});
            }
        }
        try writer.print(" }}", .{});
    }
};

pub const FieldAccessExpr = struct {
    const Self = @This();

    object: *Expr,
    field: []const u8,

    pub fn print(self: Self, writer: *Writer) Writer.Error!void {
        try self.object.print(writer);
        try writer.print(".{s}", .{self.field});
    }
};

pub const ArrayInitExpr = struct {
    const Self = @This();

    elements: std.ArrayList(Expr),

    pub fn print(self: Self, writer: *Writer) Writer.Error!void {
        try writer.print("[", .{});
        for (self.elements.items, 0..) |element, index| {
            try element.print(writer);
            if (index < self.elements.items.len - 1) {
                try writer.print(", ", .{});
            }
        }
        try writer.print("]", .{});
    }
};

pub const IndexAccessExpr = struct {
    const Self = @This();

    object: *Expr,
    index: *Expr,

    pub fn print(self: Self, writer: *Writer) Writer.Error!void {
        try self.object.print(writer);
        try writer.print("[", .{});
        try self.index.print(writer);
        try writer.print("]", .{});
    }
};

pub const SliceExpr = struct {
    const Self = @This();

    object: *Expr,
    start: *Expr,
    end: *Expr,

    pub fn print(self: Self, writer: *Writer) Writer.Error!void {
        try writer.print("@slice(", .{});
        try self.object.print(writer);
        try writer.print(", ", .{});
        try self.start.print(writer);
        try writer.print(", ", .{});
        try self.end.print(writer);
        try writer.print(")", .{});
    }
};

pub const CastExpr = struct {
    const Self = @This();

    target_type: TypeExpr,
    operand: *Expr,

    pub fn print(self: Self, writer: *Writer) Writer.Error!void {
        try writer.print("(", .{});
        try self.operand.print(writer);
        try writer.print(" as ", .{});
        try self.target_type.print(writer);
        try writer.print(")", .{});
    }
};

pub const SizeOfExpr = struct {
    const Self = @This();

    target_type: TypeExpr,

    pub fn print(self: Self, writer: *Writer) Writer.Error!void {
        try writer.print("@size_of(", .{});
        try self.target_type.print(writer);
        try writer.print(")", .{});
    }
};

pub const FnCallExpr = struct {
    const Self = @This();

    name: []const u8,
    type_args: std.ArrayList(TypeExpr) = .empty,
    args: std.ArrayList(Expr),

    pub fn print(self: Self, writer: *Writer) Writer.Error!void {
        try writer.print("{s}", .{self.name});
        if (self.type_args.items.len > 0) {
            try writer.print("<", .{});
            for (self.type_args.items, 0..) |type_arg, index| {
                try type_arg.print(writer);
                if (index < self.type_args.items.len - 1) {
                    try writer.print(", ", .{});
                }
            }
            try writer.print(">", .{});
        }
        try writer.print("(", .{});
        for (self.args.items, 0..) |arg, index| {
            try arg.print(writer);
            if (index < self.args.items.len - 1) {
                try writer.print(", ", .{});
            }
        }
        try writer.print(")", .{});
    }
};

pub const SyscallExpr = struct {
    const Self = @This();

    name: []const u8,
    args: std.ArrayList(Expr),

    pub fn print(self: Self, writer: *Writer) Writer.Error!void {
        try writer.print("#{s}(", .{self.name});
        for (self.args.items, 0..) |arg, index| {
            try arg.print(writer);
            if (index < self.args.items.len - 1) {
                try writer.print(", ", .{});
            }
        }
        try writer.print(")", .{});
    }
};

//////////// Stmt structs

pub const StmtKind = union(enum) {
    var_decl: VarDeclStmt,
    assign: AssignStmt,
    expr_stmt: Expr,
    if_: IfStmt,
    while_: WhileStmt,
    break_,
    continue_,
    return_: ?Expr,
};

pub const Stmt = struct {
    const Self = @This();

    location: SourceLocation = .empty,
    kind: StmtKind,

    pub fn create_var_decl(
        name: []const u8,
        type_: TypeExpr,
        value: ?Expr,
        location: SourceLocation,
    ) Stmt {
        return .{
            .location = location,
            .kind = .{ .var_decl = .{
                .name = name,
                .type_ = type_,
                .value = value,
            } },
        };
    }

    pub fn create_assign(lvalue: Expr, rvalue: Expr, location: SourceLocation) Stmt {
        return .{
            .location = location,
            .kind = .{ .assign = .{
                .lvalue = lvalue,
                .rvalue = rvalue,
            } },
        };
    }

    pub fn create_expr(expr: Expr, location: SourceLocation) Stmt {
        return .{
            .location = location,
            .kind = .{ .expr_stmt = expr },
        };
    }

    pub fn create_if(
        condition: Expr,
        then_body: BlockStmt,
        else_if_branches: std.ArrayList(ElseIfBranch),
        else_body: ?BlockStmt,
        location: SourceLocation,
    ) Stmt {
        return .{
            .location = location,
            .kind = .{ .if_ = .{
                .condition = condition,
                .then_body = then_body,
                .else_if_branches = else_if_branches,
                .else_body = else_body,
            } },
        };
    }

    pub fn create_while(condition: Expr, body: BlockStmt, location: SourceLocation) Stmt {
        return .{
            .location = location,
            .kind = .{ .while_ = .{
                .condition = condition,
                .body = body,
            } },
        };
    }

    pub fn create_break(location: SourceLocation) Stmt {
        return .{
            .location = location,
            .kind = .break_,
        };
    }

    pub fn create_continue(location: SourceLocation) Stmt {
        return .{
            .location = location,
            .kind = .continue_,
        };
    }

    pub fn create_return(value: ?Expr, location: SourceLocation) Stmt {
        return .{
            .location = location,
            .kind = .{ .return_ = value },
        };
    }

    pub fn print(self: Self, writer: *Writer, indent: usize) Writer.Error!void {
        switch (self.kind) {
            .var_decl => |var_decl| try var_decl.print(writer, indent),
            .assign => |assign| try assign.print(writer, indent),
            .expr_stmt => |expr| {
                try print_indent(writer, indent);
                try expr.print(writer);
                try writer.print(";", .{});
            },
            .if_ => |if_| try if_.print(writer, indent),
            .while_ => |while_stmt| try while_stmt.print(writer, indent),
            .break_ => {
                try print_indent(writer, indent);
                try writer.print("break;", .{});
            },
            .continue_ => {
                try print_indent(writer, indent);
                try writer.print("continue;", .{});
            },
            .return_ => |maybe_value| {
                try print_indent(writer, indent);
                if (maybe_value) |value| {
                    try writer.print("return ", .{});
                    try value.print(writer);
                    try writer.print(";", .{});
                } else {
                    try writer.print("return;", .{});
                }
            },
        }
        try writer.print("\n", .{});
    }
};

pub const AssignStmt = struct {
    const Self = @This();

    lvalue: Expr,
    rvalue: Expr,

    pub fn print(self: Self, writer: *Writer, indent: usize) Writer.Error!void {
        try print_indent(writer, indent);
        try self.lvalue.print(writer);
        try writer.print(" = ", .{});
        try self.rvalue.print(writer);
        try writer.print(";", .{});
    }
};

pub const VarDeclStmt = struct {
    const Self = @This();

    name: []const u8,
    type_: TypeExpr,
    value: ?Expr,

    pub fn print(self: Self, writer: *Writer, indent: usize) Writer.Error!void {
        try print_indent(writer, indent);
        try writer.print("var {s}: ", .{self.name});
        try self.type_.print(writer);
        if (self.value) |value| {
            try writer.print(" = ", .{});
            try value.print(writer);
        }
        try writer.print(";", .{});
    }
};

pub const ElseIfBranch = struct {
    condition: Expr,
    body: BlockStmt,
};

pub const IfStmt = struct {
    const Self = @This();

    condition: Expr,
    then_body: BlockStmt,
    else_if_branches: std.ArrayList(ElseIfBranch),
    else_body: ?BlockStmt,

    pub fn print(self: Self, writer: *Writer, indent: usize) Writer.Error!void {
        try print_indent(writer, indent);
        try writer.print("if ", .{});
        try self.condition.print(writer);
        try writer.print(" {{\n", .{});
        for (self.then_body.stmts.items) |stmt| {
            try stmt.print(writer, indent + 1);
        }
        try print_indent(writer, indent);
        try writer.print("}}", .{});

        for (self.else_if_branches.items) |branch| {
            try writer.print(" elseif ", .{});
            try branch.condition.print(writer);
            try writer.print(" {{\n", .{});
            for (branch.body.stmts.items) |branch_stmt| {
                try branch_stmt.print(writer, indent + 1);
            }
            try print_indent(writer, indent);
            try writer.print("}}", .{});
        }

        if (self.else_body) |else_body| {
            try writer.print(" else {{\n", .{});
            for (else_body.stmts.items) |else_stmt| {
                try else_stmt.print(writer, indent + 1);
            }
            try print_indent(writer, indent);
            try writer.print("}}", .{});
        }
    }
};

pub const WhileStmt = struct {
    const Self = @This();

    condition: Expr,
    body: BlockStmt,

    pub fn print(self: Self, writer: *Writer, indent: usize) Writer.Error!void {
        try print_indent(writer, indent);
        try writer.print("while ", .{});
        try self.condition.print(writer);
        try writer.print(" {{\n", .{});
        for (self.body.stmts.items) |stmt| {
            try stmt.print(writer, indent + 1);
        }
        try print_indent(writer, indent);
        try writer.print("}}", .{});
    }
};

fn print_indent(writer: *Writer, indent: usize) Writer.Error!void {
    for (0..indent) |_| {
        try writer.print("    ", .{});
    }
}

test "ast print formats literals, var_decl, if/elseif/else, and return" {
    const parser_pkg = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const source =
        \\struct Box<T> {
        \\    value: T,
        \\}
        \\fn check<T>(x: T) i32 {
        \\    var uninit: [4]u8;
        \\    var flag: bool = true;
        \\    var size: u64 = @size_of(Box<T>);
        \\    var big: i64 = size as i64;
        \\    if big < 0 {
        \\        return -1;
        \\    } elseif big == 0 {
        \\        return 0;
        \\    } else {
        \\        return 1;
        \\    }
        \\}
    ;

    var lexer = lexer_pkg.Lexer.init(source, "test.sub");
    const ast = try parser_pkg.parse(&lexer, alloc);

    var output: std.Io.Writer.Allocating = .init(alloc);
    try ast.print(&output.writer);
    const printed = output.toArrayList().items;

    try std.testing.expect(std.mem.indexOf(u8, printed, "struct Box<T>") != null);
    try std.testing.expect(std.mem.indexOf(u8, printed, "fn check<T>(x: T) i32") != null);
    try std.testing.expect(std.mem.indexOf(u8, printed, "var uninit: [4]u8;") != null);
    try std.testing.expect(std.mem.indexOf(u8, printed, "var flag: bool = true;") != null);
    try std.testing.expect(std.mem.indexOf(u8, printed, "var size: u64 = @size_of(Box<T>);") != null);
    try std.testing.expect(std.mem.indexOf(u8, printed, "var big: i64 = (size as i64);") != null);
    try std.testing.expect(std.mem.indexOf(u8, printed, "elseif (big == 0)") != null);
    try std.testing.expect(std.mem.indexOf(u8, printed, "return (-1);") != null);
}
