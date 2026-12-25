const std = @import("std");

const lexer_pkg = @import("lexer.zig");

const Cursor = lexer_pkg.Cursor;
const Writer = std.Io.Writer;

const panic = std.debug.panic;
const assert = std.debug.assert;

//////////// TypeExpr structs

pub const TypeExprTag = enum {
    named,
    array,
    slice,
    pointer,
};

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

pub const TypeExprAs = union(TypeExprTag) {
    named: []const u8,
    array: ArrayTypeExpr,
    slice: SliceTypeExpr,
    pointer: PointerTypeExpr,
};

pub const TypeExpr = struct {
    const Self = @This();

    cursor: Cursor = .empty,
    file_path: []const u8 = "",
    file_content: []const u8 = "",
    as: TypeExprAs,

    pub fn create_named(
        name: []const u8,
        file_path: []const u8,
        cursor: Cursor,
        file_content: []const u8,
    ) TypeExpr {
        return .{
            .as = .{ .named = name },
            .file_path = file_path,
            .cursor = cursor,
            .file_content = file_content,
        };
    }

    pub fn create_array(
        element_type: *TypeExpr,
        length: usize,
        file_path: []const u8,
        cursor: Cursor,
        file_content: []const u8,
    ) TypeExpr {
        return .{
            .as = .{ .array = .{
                .element_type = element_type,
                .length = length,
            } },
            .file_path = file_path,
            .cursor = cursor,
            .file_content = file_content,
        };
    }

    pub fn create_slice(
        element_type: *TypeExpr,
        file_path: []const u8,
        cursor: Cursor,
        file_content: []const u8,
    ) TypeExpr {
        return .{
            .as = .{ .slice = .{
                .element_type = element_type,
            } },
            .file_path = file_path,
            .cursor = cursor,
            .file_content = file_content,
        };
    }

    pub fn create_pointer(
        pointee_type: *TypeExpr,
        file_path: []const u8,
        cursor: Cursor,
        file_content: []const u8,
    ) TypeExpr {
        return .{
            .as = .{ .pointer = .{
                .pointee_type = pointee_type,
            } },
            .file_path = file_path,
            .cursor = cursor,
            .file_content = file_content,
        };
    }

    pub fn create_builtin(name: []const u8) TypeExpr {
        return .{
            .as = .{ .named = name },
        };
    }

    pub fn print(self: Self, w: *Writer) void {
        switch (self.as) {
            .named => |name| w.print("{s}", .{name}) catch unreachable,
            .array => |array_type| {
                w.print("[{}]", .{array_type.length}) catch unreachable;
                array_type.element_type.print(w);
            },
            .slice => |slice_type| {
                w.print("[]", .{}) catch unreachable;
                slice_type.element_type.print(w);
            },
            .pointer => |pointer_type| {
                w.print("*", .{}) catch unreachable;
                pointer_type.pointee_type.print(w);
            },
        }
    }
};

//////////// Program Block

pub const Ast = struct {
    decls: std.ArrayList(ProgramDecl),

    pub fn create(decls: std.ArrayList(ProgramDecl)) Ast {
        return .{ .decls = decls };
    }

    pub fn print(ast: Ast, w: *Writer) void {
        for (ast.decls.items) |decl| {
            decl.print(w, 0);
            w.print("\n\n", .{}) catch unreachable;
        }
    }
};

const ProgramDeclTag = enum {
    import_decl,
    struct_decl,
    fn_decl,
};

pub const ProgramDecl = union(ProgramDeclTag) {
    const Self = @This();

    import_decl: ImportDecl,
    struct_decl: StructDecl,
    fn_decl: FnDecl,

    pub fn create_import(
        path: []const u8,
        file_path: []const u8,
        cursor: Cursor,
        file_content: []const u8,
    ) ProgramDecl {
        return .{ .import_decl = .{
            .path = path,
            .file_path = file_path,
            .cursor = cursor,
            .file_content = file_content,
        } };
    }

    pub fn create_struct(
        name: []const u8,
        fields: std.ArrayList(StructFieldDecl),
        file_path: []const u8,
        cursor: Cursor,
        file_content: []const u8,
    ) ProgramDecl {
        return .{ .struct_decl = .{
            .name = name,
            .fields = fields,
            .file_path = file_path,
            .cursor = cursor,
            .file_content = file_content,
        } };
    }

    pub fn create_fn(
        name: []const u8,
        args: std.ArrayList(Arg),
        body: BlockStmt,
        return_type: ?TypeExpr,
        file_path: []const u8,
        cursor: Cursor,
        file_content: []const u8,
    ) ProgramDecl {
        return .{ .fn_decl = .{
            .fn_sign = .{
                .name = name,
                .args = args,
                .return_type = return_type,
                .file_path = file_path,
                .cursor = cursor,
                .file_content = file_content,
            },
            .body = body,
        } };
    }

    pub fn print(self: Self, w: *Writer, nindent: usize) void {
        switch (self) {
            .import_decl => |import_decl| import_decl.print(w, nindent),
            .struct_decl => |struct_decl| struct_decl.print(w, nindent),
            .fn_decl => |fn_decl| fn_decl.print(w, nindent),
        }
    }
};

pub const ImportDecl = struct {
    const Self = @This();

    path: []const u8,
    cursor: Cursor,
    file_path: []const u8,
    file_content: []const u8,

    pub fn print(self: Self, w: *Writer, indent: usize) void {
        print_nindent(w, indent);
        w.print("import \"{s}\";", .{self.path}) catch unreachable;
    }
};

pub const StructFieldDecl = struct {
    name: []const u8,
    type_: TypeExpr,
    cursor: Cursor,
    file_path: []const u8,
    file_content: []const u8,
};

pub const StructDecl = struct {
    const Self = @This();

    name: []const u8,
    fields: std.ArrayList(StructFieldDecl),
    cursor: Cursor,
    file_path: []const u8,
    file_content: []const u8,

    pub fn print(self: Self, w: *Writer, indent: usize) void {
        print_nindent(w, indent);
        w.print("struct {s} {{\n", .{self.name}) catch unreachable;
        for (self.fields.items) |field| {
            print_nindent(w, indent + 1);
            w.print("{s}: ", .{field.name}) catch unreachable;
            field.type_.print(w);
            w.print(",\n", .{}) catch unreachable;
        }
        print_nindent(w, indent);
        w.print("}}", .{}) catch unreachable;
    }
};

pub const FnSignDecl = struct {
    name: []const u8,
    args: std.ArrayList(Arg),
    return_type: ?TypeExpr,
    cursor: Cursor = .empty,
    file_path: []const u8 = "",
    file_content: []const u8 = "",
};

pub const FnDecl = struct {
    const Self = @This();

    fn_sign: FnSignDecl,
    body: BlockStmt,

    pub fn print(self: Self, w: *Writer, indent: usize) void {
        print_nindent(w, indent);
        w.print("fn {s}(", .{self.fn_sign.name}) catch unreachable;
        for (self.fn_sign.args.items, 0..) |arg, i| {
            w.print("{s}: ", .{arg.name}) catch unreachable;
            arg.type_.print(w);
            if (i < self.fn_sign.args.items.len - 1) w.print(", ", .{}) catch unreachable;
        }

        if (self.fn_sign.return_type) |return_type| {
            w.print(") ", .{}) catch unreachable;
            return_type.print(w);
            w.print(" {{\n", .{}) catch unreachable;
        } else {
            w.print(") {{\n", .{}) catch unreachable;
        }

        for (self.body.stmts.items) |stmt| {
            stmt.print(w, indent + 1);
        }

        print_nindent(w, indent);
        w.print("}}", .{}) catch unreachable;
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

const ExprTag = enum {
    arith,
    bool_,
    unary,
    binary,
    fn_call,
    syscall,
    str,
    cstr,
    var_,
    struct_init,
    field_access,
    array_init,
    index_access,
    slice_expr,
    cast,
    address_of,
    deref,
};

pub const Expr = struct {
    const Self = @This();

    cursor: Cursor,
    file_path: []const u8,
    file_content: []const u8,
    as: ExprAs,

    pub fn create_fn_call(
        name: []const u8,
        args: std.ArrayList(Expr),
        file_path: []const u8,
        cursor: Cursor,
        file_content: []const u8,
    ) Expr {
        return .{
            .as = .{ .fn_call = .{
                .name = name,
                .args = args,
            } },
            .file_path = file_path,
            .cursor = cursor,
            .file_content = file_content,
        };
    }

    pub fn create_syscall(
        name: []const u8,
        args: std.ArrayList(Expr),
        file_path: []const u8,
        cursor: Cursor,
        file_content: []const u8,
    ) Expr {
        return .{
            .as = .{ .syscall = .{
                .name = name,
                .args = args,
            } },
            .file_path = file_path,
            .cursor = cursor,
            .file_content = file_content,
        };
    }

    pub fn create_str(
        content: []const u8,
        file_path: []const u8,
        cursor: Cursor,
        file_content: []const u8,
    ) Expr {
        return .{
            .as = .{ .str = content },
            .file_path = file_path,
            .cursor = cursor,
            .file_content = file_content,
        };
    }

    pub fn create_cstr(
        content: []const u8,
        file_path: []const u8,
        cursor: Cursor,
        file_content: []const u8,
    ) Expr {
        return .{
            .as = .{ .cstr = content },
            .file_path = file_path,
            .cursor = cursor,
            .file_content = file_content,
        };
    }

    pub fn create_var(
        name: []const u8,
        file_path: []const u8,
        cursor: Cursor,
        file_content: []const u8,
    ) Expr {
        return .{
            .as = .{ .var_ = name },
            .file_path = file_path,
            .cursor = cursor,
            .file_content = file_content,
        };
    }

    pub fn create_int(
        integer: i128,
        file_path: []const u8,
        cursor: Cursor,
        file_content: []const u8,
    ) Expr {
        return .{
            .as = .{ .arith = .{ .int_value = integer } },
            .file_path = file_path,
            .cursor = cursor,
            .file_content = file_content,
        };
    }

    pub fn create_bool(
        value: bool,
        file_path: []const u8,
        cursor: Cursor,
        file_content: []const u8,
    ) Expr {
        return .{
            .as = .{ .bool_ = .{ .value = value } },
            .file_path = file_path,
            .cursor = cursor,
            .file_content = file_content,
        };
    }

    pub fn create_unary(
        operator: UnaryOp,
        operand: *Expr,
        file_path: []const u8,
        cursor: Cursor,
        file_content: []const u8,
    ) Expr {
        return .{
            .as = .{ .unary = .{
                .operator = operator,
                .operand = operand,
            } },
            .file_path = file_path,
            .cursor = cursor,
            .file_content = file_content,
        };
    }

    pub fn create_binary(
        operator: BinaryOp,
        left: *Expr,
        right: *Expr,
        file_path: []const u8,
        cursor: Cursor,
        file_content: []const u8,
    ) Expr {
        return .{
            .as = .{ .binary = .{
                .operator = operator,
                .left = left,
                .right = right,
            } },
            .file_path = file_path,
            .cursor = cursor,
            .file_content = file_content,
        };
    }

    pub fn create_struct_init(
        type_name: []const u8,
        fields: std.ArrayList(StructFieldInit),
        file_path: []const u8,
        cursor: Cursor,
        file_content: []const u8,
    ) Expr {
        return .{
            .as = .{ .struct_init = .{
                .type_name = type_name,
                .fields = fields,
            } },
            .file_path = file_path,
            .cursor = cursor,
            .file_content = file_content,
        };
    }

    pub fn create_field_access(
        object: *Expr,
        field: []const u8,
        file_path: []const u8,
        cursor: Cursor,
        file_content: []const u8,
    ) Expr {
        return .{
            .as = .{ .field_access = .{
                .object = object,
                .field = field,
            } },
            .file_path = file_path,
            .cursor = cursor,
            .file_content = file_content,
        };
    }

    pub fn create_array_init(
        elements: std.ArrayList(Expr),
        file_path: []const u8,
        cursor: Cursor,
        file_content: []const u8,
    ) Expr {
        return .{
            .as = .{ .array_init = .{
                .elements = elements,
            } },
            .file_path = file_path,
            .cursor = cursor,
            .file_content = file_content,
        };
    }

    pub fn create_index_access(
        object: *Expr,
        index: *Expr,
        file_path: []const u8,
        cursor: Cursor,
        file_content: []const u8,
    ) Expr {
        return .{
            .as = .{ .index_access = .{
                .object = object,
                .index = index,
            } },
            .file_path = file_path,
            .cursor = cursor,
            .file_content = file_content,
        };
    }

    pub fn create_slice_expr(
        object: *Expr,
        start: *Expr,
        end: *Expr,
        file_path: []const u8,
        cursor: Cursor,
        file_content: []const u8,
    ) Expr {
        return .{
            .as = .{ .slice_expr = .{
                .object = object,
                .start = start,
                .end = end,
            } },
            .file_path = file_path,
            .cursor = cursor,
            .file_content = file_content,
        };
    }

    pub fn create_cast(
        target_type: TypeExpr,
        operand: *Expr,
        file_path: []const u8,
        cursor: Cursor,
        file_content: []const u8,
    ) Expr {
        return .{
            .as = .{ .cast = .{
                .target_type = target_type,
                .operand = operand,
            } },
            .file_path = file_path,
            .cursor = cursor,
            .file_content = file_content,
        };
    }

    pub fn create_address_of(
        operand: *Expr,
        file_path: []const u8,
        cursor: Cursor,
        file_content: []const u8,
    ) Expr {
        return .{
            .as = .{ .address_of = .{
                .operand = operand,
            } },
            .file_path = file_path,
            .cursor = cursor,
            .file_content = file_content,
        };
    }

    pub fn create_deref(
        operand: *Expr,
        file_path: []const u8,
        cursor: Cursor,
        file_content: []const u8,
    ) Expr {
        return .{
            .as = .{ .deref = .{
                .operand = operand,
            } },
            .file_path = file_path,
            .cursor = cursor,
            .file_content = file_content,
        };
    }

    pub fn print(self: Self, w: *Writer) void {
        switch (self.as) {
            .str => |str| w.print("\"{s}\"", .{str}) catch unreachable,
            .cstr => |cstr| w.print("c\"{s}\"", .{cstr}) catch unreachable,
            .fn_call => |fn_call| fn_call.print(w),
            .syscall => |syscall_expr| syscall_expr.print(w),
            .var_ => |var_| w.print("{s}", .{var_}) catch unreachable,
            .arith => |arith| {
                w.print("{}", .{arith.int_value}) catch unreachable;
            },
            .bool_ => |bool_expr| w.print("{}", .{bool_expr.value}) catch unreachable,
            .unary => |unary| unary.print(w),
            .binary => |binary| binary.print(w),
            .struct_init => |struct_init| struct_init.print(w),
            .field_access => |field_access| field_access.print(w),
            .array_init => |array_init| array_init.print(w),
            .index_access => |index_access| index_access.print(w),
            .slice_expr => |slice_expr| slice_expr.print(w),
            .cast => |cast_expr| cast_expr.print(w),
            .address_of => |address_of| address_of.print(w),
            .deref => |deref| deref.print(w),
        }
    }
};

pub const ExprAs = union(ExprTag) {
    const Self = @This();

    arith: ArithExpr,
    bool_: BoolExpr,
    unary: UnaryExpr,
    binary: BinaryExpr,
    fn_call: FnCallExpr,
    syscall: SyscallExpr,
    str: []const u8,
    cstr: []const u8,
    var_: []const u8,
    struct_init: StructInitExpr,
    field_access: FieldAccessExpr,
    array_init: ArrayInitExpr,
    index_access: IndexAccessExpr,
    slice_expr: SliceExpr,
    cast: CastExpr,
    address_of: AddressOfExpr,
    deref: DerefExpr,
};

pub const UnaryOp = enum {
    negate,
    not_,
};

pub const UnaryExpr = struct {
    const Self = @This();

    operator: UnaryOp,
    operand: *Expr,

    pub fn print(self: Self, w: *Writer) void {
        const operator_symbol = switch (self.operator) {
            .negate => "-",
            .not_ => "!",
        };
        w.print("({s}", .{operator_symbol}) catch unreachable;
        self.operand.print(w);
        w.print(")", .{}) catch unreachable;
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

    pub fn print(self: Self, w: *Writer) void {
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
        w.print("(", .{}) catch unreachable;
        self.left.print(w);
        w.print(" {s} ", .{operator_symbol}) catch unreachable;
        self.right.print(w);
        w.print(")", .{}) catch unreachable;
    }
};

const ArithTag = enum {
    int_value,
    u8_t,
};

const ArithExpr = union(ArithTag) {
    int_value: i128,
    u8_t: u8,
};

pub const AddressOfExpr = struct {
    const Self = @This();

    operand: *Expr,

    pub fn print(self: Self, w: *Writer) void {
        w.print("(&", .{}) catch unreachable;
        self.operand.print(w);
        w.print(")", .{}) catch unreachable;
    }
};

pub const DerefExpr = struct {
    const Self = @This();

    operand: *Expr,

    pub fn print(self: Self, w: *Writer) void {
        self.operand.print(w);
        w.print(".*", .{}) catch unreachable;
    }
};

const BoolExpr = struct {
    value: bool,
};

pub const StructFieldInit = struct {
    name: []const u8,
    value: Expr,
    cursor: Cursor,
    file_path: []const u8,
    file_content: []const u8,
};

pub const StructInitExpr = struct {
    const Self = @This();

    type_name: []const u8,
    fields: std.ArrayList(StructFieldInit),

    pub fn print(self: Self, w: *Writer) void {
        w.print("@{s}{{ ", .{self.type_name}) catch unreachable;
        for (self.fields.items, 0..) |field, i| {
            w.print(".{s} = ", .{field.name}) catch unreachable;
            field.value.print(w);
            if (i < self.fields.items.len - 1) {
                w.print(", ", .{}) catch unreachable;
            }
        }
        w.print(" }}", .{}) catch unreachable;
    }
};

pub const FieldAccessExpr = struct {
    const Self = @This();

    object: *Expr,
    field: []const u8,

    pub fn print(self: Self, w: *Writer) void {
        self.object.print(w);
        w.print(".{s}", .{self.field}) catch unreachable;
    }
};

pub const ArrayInitExpr = struct {
    const Self = @This();

    elements: std.ArrayList(Expr),

    pub fn print(self: Self, w: *Writer) void {
        w.print("[", .{}) catch unreachable;
        for (self.elements.items, 0..) |element, index| {
            element.print(w);
            if (index < self.elements.items.len - 1) {
                w.print(", ", .{}) catch unreachable;
            }
        }
        w.print("]", .{}) catch unreachable;
    }
};

pub const IndexAccessExpr = struct {
    const Self = @This();

    object: *Expr,
    index: *Expr,

    pub fn print(self: Self, w: *Writer) void {
        self.object.print(w);
        w.print("[", .{}) catch unreachable;
        self.index.print(w);
        w.print("]", .{}) catch unreachable;
    }
};

pub const SliceExpr = struct {
    const Self = @This();

    object: *Expr,
    start: *Expr,
    end: *Expr,

    pub fn print(self: Self, w: *Writer) void {
        w.print("@slice(", .{}) catch unreachable;
        self.object.print(w);
        w.print(", ", .{}) catch unreachable;
        self.start.print(w);
        w.print(", ", .{}) catch unreachable;
        self.end.print(w);
        w.print(")", .{}) catch unreachable;
    }
};

pub const CastExpr = struct {
    const Self = @This();

    target_type: TypeExpr,
    operand: *Expr,

    pub fn print(self: Self, w: *Writer) void {
        w.print("@cast(", .{}) catch unreachable;
        self.target_type.print(w);
        w.print(", ", .{}) catch unreachable;
        self.operand.print(w);
        w.print(")", .{}) catch unreachable;
    }
};

pub const FnCallExpr = struct {
    const Self = @This();

    name: []const u8,
    args: std.ArrayList(Expr),

    pub fn print(self: Self, w: *Writer) void {
        w.print("{s}(", .{self.name}) catch unreachable;
        for (self.args.items, 0..) |arg, i| {
            arg.print(w);
            if (i < self.args.items.len - 1) {
                w.print(", ", .{}) catch unreachable;
            }
        }
        w.print(")", .{}) catch unreachable;
    }
};

pub const SyscallExpr = struct {
    const Self = @This();

    name: []const u8,
    args: std.ArrayList(Expr),

    pub fn print(self: Self, w: *Writer) void {
        w.print("#{s}(", .{self.name}) catch unreachable;
        for (self.args.items, 0..) |arg, index| {
            arg.print(w);
            if (index < self.args.items.len - 1) {
                w.print(", ", .{}) catch unreachable;
            }
        }
        w.print(")", .{}) catch unreachable;
    }
};

const StmtTag = enum {
    declare_and_assign,
    assign,
    no_assign,
    if_,
    while_,
    break_,
    continue_,
    return_,
};

//////////// Stmt structs
pub const Stmt = union(StmtTag) {
    const Self = @This();

    declare_and_assign: DeclareAndAssignStmt,
    assign: AssignStmt,
    no_assign: NoAssignStmt,
    if_: IfStmt,
    while_: WhileStmt,
    break_: BreakStmt,
    continue_: ContinueStmt,
    return_: ReturnStmt,

    pub fn create_declare_and_assign(
        var_: []const u8,
        type_: TypeExpr,
        value: ?Expr,
    ) Stmt {
        return .{ .declare_and_assign = .{
            .var_ = var_,
            .type_ = type_,
            .value = value,
        } };
    }

    pub fn create_assign(lvalue: Expr, rvalue: Expr) Stmt {
        return .{ .assign = .{
            .lvalue = lvalue,
            .rvalue = rvalue,
        } };
    }

    pub fn create_no_assign(rvalue: Expr) Stmt {
        return .{ .no_assign = .{
            .rvalue = rvalue,
        } };
    }

    pub fn create_if(
        if_eval: Expr,
        if_body: BlockStmt,
        elseif_evals: std.ArrayList(Expr),
        elseif_thens: std.ArrayList(BlockStmt),
        else_then: ?BlockStmt,
    ) Stmt {
        return .{ .if_ = .{
            .if_eval = if_eval,
            .if_body = if_body,
            .elseif_evals = elseif_evals,
            .elseif_thens = elseif_thens,
            .else_then = else_then,
        } };
    }

    pub fn create_while(condition: Expr, body: BlockStmt) Stmt {
        return .{ .while_ = .{
            .condition = condition,
            .body = body,
        } };
    }

    pub fn create_break(file_path: []const u8, cursor: Cursor, file_content: []const u8) Stmt {
        return .{ .break_ = .{
            .cursor = cursor,
            .file_path = file_path,
            .file_content = file_content,
        } };
    }

    pub fn create_continue(file_path: []const u8, cursor: Cursor, file_content: []const u8) Stmt {
        return .{ .continue_ = .{
            .cursor = cursor,
            .file_path = file_path,
            .file_content = file_content,
        } };
    }

    pub fn create_return(
        value: ?Expr,
        file_path: []const u8,
        cursor: Cursor,
        file_content: []const u8,
    ) Stmt {
        return .{ .return_ = .{
            .value = value,
            .cursor = cursor,
            .file_path = file_path,
            .file_content = file_content,
        } };
    }

    pub fn print(self: Self, w: *Writer, indent: usize) void {
        switch (self) {
            .declare_and_assign => |assign| assign.print(w, indent),
            .no_assign => |no_assign| no_assign.print(w, indent),
            .assign => |assign| assign.print(w, indent),
            .if_ => |if_| if_.print(w, indent),
            .while_ => |while_stmt| while_stmt.print(w, indent),
            .break_ => |break_stmt| break_stmt.print(w, indent),
            .continue_ => |continue_stmt| continue_stmt.print(w, indent),
            .return_ => |return_stmt| return_stmt.print(w, indent),
        }
        w.print("\n", .{}) catch unreachable;
    }
};

const AssignStmt = struct {
    const Self = @This();

    lvalue: Expr,
    rvalue: Expr,

    pub fn print(self: Self, w: *Writer, indent: usize) void {
        print_nindent(w, indent);
        self.lvalue.print(w);
        w.print(" = ", .{}) catch unreachable;
        self.rvalue.print(w);
        w.print(";", .{}) catch unreachable;
    }
};

const DeclareAndAssignStmt = struct {
    const Self = @This();

    var_: []const u8,
    type_: TypeExpr,
    value: ?Expr,

    pub fn print(self: Self, w: *Writer, indent: usize) void {
        print_nindent(w, indent);
        w.print("var {s}: ", .{self.var_}) catch unreachable;
        self.type_.print(w);
        if (self.value) |value| {
            w.print(" = ", .{}) catch unreachable;
            value.print(w);
        }
        w.print(";", .{}) catch unreachable;
    }
};

const NoAssignStmt = struct {
    const Self = @This();
    rvalue: Expr,

    pub fn print(self: Self, w: *Writer, indent: usize) void {
        print_nindent(w, indent);
        self.rvalue.print(w);
        w.print(";", .{}) catch unreachable;
    }
};

pub const IfStmt = struct {
    const Self = @This();

    if_eval: Expr,
    if_body: BlockStmt,

    elseif_evals: std.ArrayList(Expr),
    elseif_thens: std.ArrayList(BlockStmt),

    else_then: ?BlockStmt,

    pub fn print(self: Self, w: *Writer, indent: usize) void {
        print_nindent(w, indent);
        w.print("if ", .{}) catch unreachable;
        self.if_eval.print(w);
        w.print(" {{\n", .{}) catch unreachable;
        for (self.if_body.stmts.items) |stmt| {
            stmt.print(w, indent + 1);
        }
        print_nindent(w, indent);
        w.print("}}", .{}) catch unreachable;

        assert(self.elseif_evals.items.len == self.elseif_thens.items.len);
        for (0..self.elseif_evals.items.len) |i| {
            const eval = self.elseif_evals.items[i];
            const then = self.elseif_thens.items[i];

            w.print(" elseif ", .{}) catch unreachable;
            eval.print(w);
            w.print(" {{\n", .{}) catch unreachable;

            for (then.stmts.items) |then_stmt| {
                then_stmt.print(w, indent + 1);
            }
            print_nindent(w, indent);
            w.print("}}", .{}) catch unreachable;
        }

        if (self.else_then != null) {
            const else_then = self.else_then.?;

            w.print(" else {{\n", .{}) catch unreachable;
            for (else_then.stmts.items) |then_stmt| {
                then_stmt.print(w, indent + 1);
            }
            print_nindent(w, indent);
            w.print("}}", .{}) catch unreachable;
        }
    }
};

pub const WhileStmt = struct {
    const Self = @This();

    condition: Expr,
    body: BlockStmt,

    pub fn print(self: Self, w: *Writer, indent: usize) void {
        print_nindent(w, indent);
        w.print("while ", .{}) catch unreachable;
        self.condition.print(w);
        w.print(" {{\n", .{}) catch unreachable;
        for (self.body.stmts.items) |stmt| {
            stmt.print(w, indent + 1);
        }
        print_nindent(w, indent);
        w.print("}}", .{}) catch unreachable;
    }
};

pub const BreakStmt = struct {
    const Self = @This();

    cursor: Cursor,
    file_path: []const u8,
    file_content: []const u8,

    pub fn print(self: Self, w: *Writer, indent: usize) void {
        _ = self;
        print_nindent(w, indent);
        w.print("break;", .{}) catch unreachable;
    }
};

pub const ContinueStmt = struct {
    const Self = @This();

    cursor: Cursor,
    file_path: []const u8,
    file_content: []const u8,

    pub fn print(self: Self, w: *Writer, indent: usize) void {
        _ = self;
        print_nindent(w, indent);
        w.print("continue;", .{}) catch unreachable;
    }
};

pub const ReturnStmt = struct {
    const Self = @This();

    value: ?Expr,
    cursor: Cursor,
    file_path: []const u8,
    file_content: []const u8,

    pub fn print(self: Self, w: *Writer, indent: usize) void {
        print_nindent(w, indent);
        if (self.value) |value| {
            w.print("return ", .{}) catch unreachable;
            value.print(w);
            w.print(";", .{}) catch unreachable;
        } else {
            w.print("return;", .{}) catch unreachable;
        }
    }
};

fn print_nindent(w: *Writer, n: usize) void {
    for (0..n) |_| {
        w.print("    ", .{}) catch unreachable;
    }
}
