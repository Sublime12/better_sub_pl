const std = @import("std");
const builtin = @import("builtin");

const eql = std.ascii.eqlIgnoreCase;
const panic = std.debug.panic;

const expectStrings = std.testing.expectEqualStrings;
const expectEqual = std.testing.expectEqual;

// A slice indexing where is the id
// in the content
const SliceId = struct {
    const Self = @This();
    pub const empty: Self = .{ .first = 0, .end = 0 };
    first: usize,
    end: usize,

    pub fn as_str(self: Self, content: []const u8) []const u8 {
        return content[self.first..self.end];
    }

    pub fn clear(self: *Self, pos: usize) void {
        self.first = pos;
        self.end = pos;
    }

    pub fn isEmpty(self: Self) bool {
        return self.first == self.end;
    }

    pub fn extend(self: *Self) void {
        self.end += 1;
    }
};

pub const Lexer = struct {
    file_path: []const u8,
    content: []const u8,
    token: TokenKind,
    tokenType: TokenType,
    integer_value: ?i128,
    float_value: ?f64,
    bool_value: ?bool,
    previous_cursor: Cursor,
    cursor: Cursor,
    name: SliceId,

    pub fn init(content: []const u8, file_path: []const u8) Lexer {
        return .{
            .file_path = file_path,
            .content = content,
            .token = .none,
            .cursor = .empty,
            .previous_cursor = .empty,
            .name = .empty,
            .integer_value = null,
            .float_value = null,
            .bool_value = null,
            .tokenType = .none,
        };
    }

    pub fn reset(l: *Lexer) void {
        l.* = Lexer.init(l.content, l.file_path);
    }

    pub fn eat(l: *Lexer, token: TokenKind) void {
        l.expect(token);
        l.nexti();
    }

    pub fn current_line(l: *Lexer) []const u8 {
        var begin: usize = l.cursor.pos;
        var end: usize = l.cursor.pos;

        while (begin > 0 and l.content[begin] != '\n') begin -= 1;
        while (end < l.content.len and l.content[end] != '\n') end += 1;

        return l.content[begin..end];
    }

    pub fn expect(l: *Lexer, expected: TokenKind) void {
        const GREEN_TAG = "\x1b[32m";
        const RED_TAG = "\x1b[31m";
        const END_TAG = "\x1b[0m";
        if (l.token != expected) {
            const panic_line = l.current_line();
            std.debug.print(
                "\n" ++ GREEN_TAG ++ "{s}:{}:{}" ++ END_TAG ++ " expected this `{s}`, found: `{s}` in line\n{s}\n",
                .{
                    l.file_path,
                    l.cursor.row + 1,
                    l.cursor.col,
                    expected.get_str(),
                    l.name.as_str(l.content),
                    panic_line,
                },
            );

            for (0..l.cursor.col - 1) |_| {
                std.debug.print(" ", .{});
            }
            std.debug.print(RED_TAG ++ "^" ++ END_TAG ++ "\n", .{});

            if (builtin.mode != .debug or false)
                std.process.exit(1)
            else
                panic("", .{});
        }
    }

    fn clear_append_symbol(l: *Lexer, x: u8) void {
        _ = x;
        // l.name.clearRetainingCapacity();
        // cursor.pos always return the position after the last
        // character that was processed
        l.name.clear(l.cursor.pos - 1);
        l.name.extend();
    }

    fn set_token(l: *Lexer, token: TokenKind) void {
        switch (token) {
            .minus, .prod, .div, .plus, .modulo => |t| {
                l.token = t;
                l.tokenType = .arith_op;
            },
            .eql, .neq, .ge, .gt, .le, .lt, .and_, .or_, .not_ => |t| {
                l.token = t;
                l.tokenType = .bool_op;
            },
            .else_, .if_, .elseif, .struct_, .var_, .fn_, .while_, .break_, .continue_, .return_, .import_, .as_ => |t| {
                l.token = t;
                l.tokenType = .keyword;
            },
            .oparen, .cparen, .obrace, .cbrace, .obracket, .cbracket => |t| {
                l.token = t;
                l.tokenType = .paren;
            },
            .assign, .comma, .dot, .semicolon, .colon, .none, .at, .hash, .ampersand, .end => |t| {
                l.token = t;
                l.tokenType = .other;
            },
            .id, .int, .float, .bool_, .str, .cstr => |t| {
                l.token = t;
                l.tokenType = .primary;
            },
            // else => |t| panic("set_token not implemented for {}", .{t}),
        }
    }

    /// like next but ignore the output
    pub fn nexti(l: *Lexer) void {
        const found = l.next();
        _ = found;
        // std.debug.assert(found);
    }

    /// Return a new lexer with the token set
    /// to the element in source code
    pub fn nextl(l: Lexer) Lexer {
        var new_l = l;
        new_l.nexti();
        return new_l;
    }

    pub fn next(l: *Lexer) bool {
        l.previous_cursor = l.cursor;

        while (true) {
            l.trim_left();
            if (l.start_with_comment()) l.drop_line() else break;
        }

        const x_opt = l.next_char();
        if (x_opt == null) {
            l.token = .end;
            return false;
        }

        const x = x_opt.?;

        switch (x) {
            '=' => {
                l.clear_append_symbol(x);
                const n_char = l.current_char();
                if (n_char == '=') {
                    _ = l.next_char();
                    l.name.extend();
                    l.set_token(.eql);
                    return true;
                }
                l.set_token(.assign);
                return true;
            },
            '!' => {
                l.clear_append_symbol(x);
                const n_char = l.current_char();
                if (n_char == '=') {
                    _ = l.next_char();
                    l.name.extend();
                    l.set_token(.neq);
                    return true;
                }
                l.set_token(.not_);
                return true;
            },
            '>' => {
                l.clear_append_symbol(x);
                const n_char = l.current_char();
                if (n_char == '=') {
                    _ = l.next_char();
                    l.name.extend();
                    l.set_token(.ge);
                    return true;
                }
                l.set_token(.gt);
                return true;
            },
            '<' => {
                l.clear_append_symbol(x);
                const n_char = l.current_char();
                if (n_char == '=') {
                    _ = l.next_char();
                    l.name.extend();
                    l.set_token(.le);
                    return true;
                }
                l.set_token(.lt);
                return true;
            },
            '-' => {
                l.clear_append_symbol(x);
                l.set_token(.minus);
                return true;
            },
            '(' => {
                l.clear_append_symbol(x);
                l.set_token(.oparen);
                return true;
            },
            ')' => {
                l.clear_append_symbol(x);
                l.set_token(.cparen);
                return true;
            },
            '{' => {
                l.clear_append_symbol(x);
                l.set_token(.obrace);
                return true;
            },
            '}' => {
                l.clear_append_symbol(x);
                l.set_token(.cbrace);
                return true;
            },
            '[' => {
                l.clear_append_symbol(x);
                l.set_token(.obracket);
                return true;
            },
            ']' => {
                l.clear_append_symbol(x);
                l.set_token(.cbracket);
                return true;
            },
            '*' => {
                l.clear_append_symbol(x);
                l.set_token(.prod);
                return true;
            },
            '/' => {
                l.clear_append_symbol(x);
                l.set_token(.div);
                return true;
            },
            '%' => {
                l.clear_append_symbol(x);
                l.set_token(.modulo);
                return true;
            },
            '+' => {
                l.clear_append_symbol(x);
                l.set_token(.plus);
                return true;
            },
            ',' => {
                l.clear_append_symbol(x);
                l.set_token(.comma);
                return true;
            },
            '.' => {
                l.clear_append_symbol(x);
                l.set_token(.dot);
                return true;
            },
            ';' => {
                l.clear_append_symbol(x);
                l.set_token(.semicolon);
                return true;
            },
            ':' => {
                l.clear_append_symbol(x);
                l.set_token(.colon);
                return true;
            },
            '@' => {
                l.clear_append_symbol(x);
                l.set_token(.at);
                return true;
            },
            '#' => {
                l.clear_append_symbol(x);
                l.set_token(.hash);
                return true;
            },
            '&' => {
                l.clear_append_symbol(x);
                l.set_token(.ampersand);
                return true;
            },
            '"' => {
                const nb = l.countDComma();
                l.name.clear(l.cursor.pos - 1);

                l.lexString(nb);
                l.set_token(.str);
                return true;
            },
            else => {},
        }

        if (x == 'c' and l.current_char() == '"') {
            _ = l.next_char();
            const nb = l.countDComma();
            l.name.clear(l.cursor.pos - 1);

            l.lexString(nb);
            l.set_token(.cstr);
            return true;
        }

        if (isSymbol(x)) {
            l.clear_append_symbol(x);
            while (l.current_char()) |c| {
                if (!isSymbol(c)) break;
                l.name.extend();
                _ = l.next_char();
            }

            if (eql("if", l.name.as_str(l.content))) {
                l.set_token(.if_);
                return true;
            } else if (eql("var", l.name.as_str(l.content))) {
                l.set_token(.var_);
                return true;
            } else if (eql("and", l.name.as_str(l.content))) {
                l.set_token(.and_);
                return true;
            } else if (eql("or", l.name.as_str(l.content))) {
                l.set_token(.or_);
                return true;
            } else if (eql("not", l.name.as_str(l.content))) {
                l.set_token(.not_);
                return true;
            } else if (eql("fn", l.name.as_str(l.content))) {
                l.set_token(.fn_);
                return true;
            } else if (eql("else", l.name.as_str(l.content))) {
                l.set_token(.else_);
                return true;
            } else if (eql("elseif", l.name.as_str(l.content))) {
                l.set_token(.elseif);
                return true;
            } else if (eql("struct", l.name.as_str(l.content))) {
                l.set_token(.struct_);
                return true;
            } else if (eql("while", l.name.as_str(l.content))) {
                l.set_token(.while_);
                return true;
            } else if (eql("break", l.name.as_str(l.content))) {
                l.set_token(.break_);
                return true;
            } else if (eql("continue", l.name.as_str(l.content))) {
                l.set_token(.continue_);
                return true;
            } else if (eql("return", l.name.as_str(l.content))) {
                l.set_token(.return_);
                return true;
            } else if (eql("import", l.name.as_str(l.content))) {
                l.set_token(.import_);
                return true;
            } else if (eql("as", l.name.as_str(l.content))) {
                l.set_token(.as_);
                return true;
            } else if (eql("true", l.name.as_str(l.content))) {
                l.set_token(.bool_);
                l.bool_value = true;
                return true;
            } else if (eql("false", l.name.as_str(l.content))) {
                l.set_token(.bool_);
                l.bool_value = false;
                return true;
            } else if (std.ascii.isDigit(l.name.as_str(l.content)[0])) {
                if (l.cursor.pos < l.content.len and l.content[l.cursor.pos] == '.') {
                    l.name.extend();
                    _ = l.next_char();
                    while (l.current_char()) |c| {
                        if (!isSymbol(c)) break;
                        _ = l.next_char();
                        l.name.extend();
                    }

                    const number = std.fmt.parseFloat(f64, l.name.as_str(l.content)) catch {
                        panic("Expected float, found {s}", .{l.name.as_str(l.content)});
                    };
                    l.float_value = number;
                    l.set_token(.float);
                    return true;
                }
                const number = std.fmt.parseInt(i128, l.name.as_str(l.content), 10) catch {
                    panic("Expected number, found: {s}", .{l.name.as_str(l.content)});
                };
                l.integer_value = number;
                l.set_token(.int);
                return true;
            } else {
                l.set_token(.id);
                return true;
            }
        }
        return false;
    }

    fn isSymbol(x: u8) bool {
        return std.ascii.isAlphanumeric(x) or x == '_';
    }

    fn lexString(l: *Lexer, nb_delimiter: usize) void {
        const MAX_COMMA_STR = 15;
        loop: while (true) {
            const c = l.next_char() orelse break;
            if (c == '"') {
                var count: usize = 1;
                for (0..MAX_COMMA_STR) |_| {
                    const c2 = l.current_char();
                    if (c2 == '"') {
                        count += 1;
                        _ = l.next_char();
                    } else {
                        break;
                    }
                }
                if (count < nb_delimiter) {
                    // This is not the end of the string
                    // so we account the "" as in the string
                    for (0..count) |_| {
                        l.name.extend();
                    }
                } else {
                    const nb_extend = count - nb_delimiter + 1;
                    for (0..nb_extend) |_|
                        l.name.extend();
                    break :loop;
                }
            } else l.name.extend();
        }
    }

    fn countDComma(l: *Lexer) usize {
        var count: usize = 1;
        while (l.next_char()) |c| {
            if (c != '"') break;
            count += 1;
        }
        return count;
    }

    pub fn trim_left(l: *Lexer) void {
        while (std.ascii.isWhitespace(l.current_char() orelse return)) {
            _ = l.next_char();
        }
    }

    fn next_char(l: *Lexer) ?u8 {
        if (l.cursor.pos >= l.content.len) return null;

        const x = l.current_char().?;
        l.cursor.pos += 1;
        l.cursor.col += 1;

        if (is_ln(x)) {
            l.cursor.bol = l.cursor.pos;
            l.cursor.row += 1;
            l.cursor.col = 0;
        }
        return x;
    }

    fn current_char(l: *Lexer) ?u8 {
        if (l.cursor.pos >= l.content.len) return null;
        return l.content[l.cursor.pos];
    }

    fn peek_next_char(l: *Lexer) ?u8 {
        if (l.cursor.pos + 1 >= l.content.len) return null;
        return l.content[l.cursor.pos + 1];
    }

    fn drop_line(l: *Lexer) void {
        while (l.cursor.pos < l.content.len and l.next_char() != '\n') {}
    }

    fn start_with_comment(l: *Lexer) bool {
        return l.current_char() == '/' and l.peek_next_char() == '/';
    }

    fn is_ln(c: u8) bool {
        return c == '\n';
    }
};

const TokenKind = enum {
    const Self = @This();

    // Cmp ops
    eql,
    neq,
    assign,
    gt,
    ge,
    lt,
    le,
    and_,
    or_,
    not_,

    // Arith ops
    minus,
    plus,
    prod,
    div,
    modulo,

    // parentheses
    oparen,
    cparen,
    obrace,
    cbrace,
    obracket,
    cbracket,

    // keywords
    var_,
    fn_,
    if_,
    elseif,
    else_,
    struct_,
    while_,
    break_,
    continue_,
    return_,
    import_,
    as_,

    // primary
    int,
    float,
    bool_,
    id,
    str,
    cstr,

    // others
    comma,
    dot,
    semicolon,
    colon,
    at,
    hash,
    ampersand,
    none,
    end,

    pub fn get_str(token: Self) []const u8 {
        return switch (token) {
            .eql => "==",
            .neq => "!=",
            .gt => ">",
            .ge => ">=",
            .lt => "<",
            .le => "<=",
            .and_ => "and",
            .or_ => "or",
            .not_ => "!",
            .assign => "=",
            .minus => "-",
            .plus => "+",
            .prod => "*",
            .div => "/",
            .modulo => "%",
            .oparen => "(",
            .cparen => ")",
            .obrace => "{",
            .cbrace => "}",
            .obracket => "[",
            .cbracket => "]",
            .fn_ => "fn",
            .else_ => "else",
            .elseif => "elseif",
            .if_ => "if",
            .var_ => "var",
            .struct_ => "struct",
            .while_ => "while",
            .break_ => "break",
            .continue_ => "continue",
            .return_ => "return",
            .import_ => "import",
            .as_ => "as",
            .int => "int",
            .float => "float",
            .bool_ => "bool",
            .id => "identifier",
            .str => "str",
            .cstr => "cstr",
            .comma => ",",
            .dot => ".",
            .semicolon => ";",
            .colon => ":",
            .at => "@",
            .hash => "#",
            .ampersand => "&",
            .none => "none",
            .end => "end",
        };
    }
};

const TokenType = enum {
    arith_op,
    bool_op,
    cmp_op,
    primary,
    paren,
    keyword,
    other,
    none,
};

pub const Cursor = struct {
    const Self = @This();

    // absolute position in str
    pos: usize,
    // beginning of the current line
    bol: usize,
    // what column the cursor is at
    col: usize,
    // what row the cursor is at (can also be (pos - bol)
    row: usize,

    pub const empty: Self = .{
        .pos = 0,
        .bol = 0,
        .col = 0,
        .row = 0,
    };
};

test "lex string" {
    const source_code =
        //       x                  x        x    x
        \\ """"""bon "abc" x"""""" "amis "
        \\ ""a""
        \\ // the lexer must ignore this line
        \\ "a\n"
    ;
    var l = Lexer.init(source_code, "test.zig");

    l.nexti();
    try expectStrings("bon \"abc\" x", l.name.as_str(l.content));
    l.nexti();
    try expectStrings("amis ", l.name.as_str(l.content));
    l.nexti();
    try expectStrings("a", l.name.as_str(l.content));
    l.nexti();
    try expectStrings("a\\n", l.name.as_str(l.content));

    l.nexti();
    try expectEqual(.end, l.token);
}

test "lex identifiers" {
    const source_code =
        \\ variable_name x123 _secret_id
    ;
    var l = Lexer.init(source_code, "test.zig");

    l.nexti();
    try expectStrings("variable_name", l.name.as_str(l.content));
    try expectEqual(.id, l.token);

    l.nexti();
    try expectStrings("x123", l.name.as_str(l.content));
    try expectEqual(.id, l.token);

    l.nexti();
    try expectStrings("_secret_id", l.name.as_str(l.content));
    try expectEqual(.id, l.token);

    l.nexti();
    try expectEqual(.end, l.token);
}

test "lex integers" {
    const source_code =
        \\ 123 0 4567
    ;
    var l = Lexer.init(source_code, "test.zig");

    l.nexti();
    try expectEqual(123, l.integer_value);
    try expectEqual(.int, l.token);

    l.nexti();
    try expectEqual(0, l.integer_value);
    try expectEqual(.int, l.token);

    l.nexti();
    try expectStrings("4567", l.name.as_str(l.content));
    try expectEqual(4567, l.integer_value);
    try expectEqual(.int, l.token);

    l.nexti();
    try expectEqual(.end, l.token);
}

test "lex floats" {
    const source_code =
        \\ 123.14 0.0 4567.35 3.141592653589793
    ;
    var l = Lexer.init(source_code, "test.zig");

    l.nexti();
    try expectEqual(@as(?f64, 123.14), l.float_value);
    try expectEqual(.float, l.token);

    l.nexti();
    try expectEqual(@as(?f64, 0.0), l.float_value);
    try expectEqual(.float, l.token);

    l.nexti();
    try expectStrings("4567.35", l.name.as_str(l.content));
    try expectEqual(@as(?f64, 4567.35), l.float_value);
    try expectEqual(.float, l.token);

    l.nexti();
    try expectEqual(@as(?f64, 3.141592653589793), l.float_value);
    try expectEqual(.float, l.token);

    l.nexti();
    try expectEqual(.end, l.token);
}

test "lex booleans" {
    const source_code =
        \\ true false
    ;
    var l = Lexer.init(source_code, "test.zig");

    l.nexti();
    try expectEqual(true, l.bool_value);
    try expectEqual(.bool_, l.token);

    l.nexti();
    try expectEqual(false, l.bool_value);
    try expectEqual(.bool_, l.token);

    l.nexti();
    try expectEqual(.end, l.token);
}

test "lex if expression" {
    const source_code =
        \\ if 1 + 3 = 7
        \\ print_str("" hello "world" "",)
        \\ elseif true bonjour
        \\ else double(7) ;
    ;
    var l = Lexer.init(source_code, "test.zig");

    l.nexti();
    try expectStrings("if", l.name.as_str(l.content));
    try expectEqual(.if_, l.token);

    l.nexti();
    try expectStrings("1", l.name.as_str(l.content));
    try expectEqual(1, l.integer_value);
    try expectEqual(.int, l.token);

    l.nexti();
    try expectStrings("+", l.name.as_str(l.content));
    try expectEqual(.plus, l.token);

    l.nexti();
    try expectStrings("3", l.name.as_str(l.content));
    try expectEqual(3, l.integer_value);
    try expectEqual(.int, l.token);

    l.nexti();
    try expectStrings("=", l.name.as_str(l.content));
    try expectEqual(.assign, l.token);

    l.nexti();
    try expectStrings("7", l.name.as_str(l.content));
    try expectEqual(7, l.integer_value);
    try expectEqual(.int, l.token);

    l.nexti();
    try expectStrings("print_str", l.name.as_str(l.content));
    try expectEqual(.id, l.token);

    l.nexti();
    try expectStrings("(", l.name.as_str(l.content));
    try expectEqual(.oparen, l.token);

    l.nexti();
    try expectStrings(" hello \"world\" ", l.name.as_str(l.content));
    try expectEqual(.str, l.token);

    l.nexti();
    try expectStrings(",", l.name.as_str(l.content));
    try expectEqual(.comma, l.token);

    l.nexti();
    try expectStrings(")", l.name.as_str(l.content));
    try expectEqual(.cparen, l.token);

    l.nexti();
    try expectStrings("elseif", l.name.as_str(l.content));
    try expectEqual(.elseif, l.token);

    l.nexti();
    try expectStrings("true", l.name.as_str(l.content));
    try expectEqual(.bool_, l.token);

    l.nexti();
    try expectStrings("bonjour", l.name.as_str(l.content));
    try expectEqual(.id, l.token);

    l.nexti();
    try expectStrings("else", l.name.as_str(l.content));
    try expectEqual(.else_, l.token);

    l.nexti();
    try expectStrings("double", l.name.as_str(l.content));
    try expectEqual(.id, l.token);

    l.nexti();
    try expectStrings("(", l.name.as_str(l.content));
    try expectEqual(.oparen, l.token);

    l.nexti();
    try expectStrings("7", l.name.as_str(l.content));
    try expectEqual(7, l.integer_value);
    try expectEqual(.int, l.token);

    l.nexti();
    try expectStrings(")", l.name.as_str(l.content));
    try expectEqual(.cparen, l.token);

    l.nexti();
    try expectStrings(";", l.name.as_str(l.content));
    try expectEqual(.semicolon, l.token);

    l.nexti();
    try expectEqual(.end, l.token);
}

test "lex bind and self_fn" {
    const source_code =
        \\ f = x;
    ;
    var l = Lexer.init(source_code, "test.zig");

    l.nexti();
    try expectStrings("f", l.name.as_str(l.content));
    try expectEqual(.id, l.token);

    l.nexti();
    try expectStrings("=", l.name.as_str(l.content));
    try expectEqual(.assign, l.token);

    l.nexti();
    try expectStrings("x", l.name.as_str(l.content));
    try expectEqual(.id, l.token);
}

test "lex false and equality" {
    const source_code =
        \\ false == true
    ;
    var l = Lexer.init(source_code, "test.zig");

    l.nexti();
    try expectStrings("false", l.name.as_str(l.content));
    try expectEqual(false, l.bool_value);
    try expectEqual(.bool_, l.token);

    l.nexti();
    try expectStrings("==", l.name.as_str(l.content));
    try expectEqual(.eql, l.token);

    l.nexti();
    try expectStrings("true", l.name.as_str(l.content));
    try expectEqual(true, l.bool_value);
    try expectEqual(.bool_, l.token);
}

test "lex empty input and end token" {
    const source_code = "   ";
    var l = Lexer.init(source_code, "test.zig");

    l.nexti();
    try expectEqual(.end, l.token);
}

test "lex arithmetic operators and punctuation" {
    const source_code =
        \\ (1 + 2) * 3 - 4 / 25,
    ;
    var l = Lexer.init(source_code, "test.zig");

    l.nexti();
    try expectStrings("(", l.name.as_str(l.content));
    try expectEqual(.oparen, l.token);

    l.nexti();
    try expectEqual(1, l.integer_value);
    try expectEqual(.int, l.token);

    l.nexti();
    try expectStrings("+", l.name.as_str(l.content));
    try expectEqual(.plus, l.token);

    l.nexti();
    try expectEqual(2, l.integer_value);
    try expectEqual(.int, l.token);

    l.nexti();
    try expectStrings(")", l.name.as_str(l.content));
    try expectEqual(.cparen, l.token);

    l.nexti();
    try expectStrings("*", l.name.as_str(l.content));
    try expectEqual(.prod, l.token);

    l.nexti();
    try expectEqual(3, l.integer_value);
    try expectEqual(.int, l.token);

    l.nexti();
    try expectStrings("-", l.name.as_str(l.content));
    try expectEqual(.minus, l.token);

    l.nexti();
    try expectEqual(4, l.integer_value);
    try expectEqual(.int, l.token);

    l.nexti();
    try expectStrings("/", l.name.as_str(l.content));
    try expectEqual(.div, l.token);

    l.nexti();
    try expectStrings("25", l.name.as_str(l.content));
    try expectEqual(25, l.integer_value);
    try expectEqual(.int, l.token);

    l.nexti();
    try expectStrings(",", l.name.as_str(l.content));
    try expectEqual(.comma, l.token);

    l.nexti();
    try expectEqual(.end, l.token);
}

test "lex core keywords" {
    const source_code =
        \\ fn if else @ . { } { struct @
    ;
    var l = Lexer.init(source_code, "test.zig");

    l.nexti();
    try expectStrings("fn", l.name.as_str(l.content));
    try expectEqual(.fn_, l.token);

    l.nexti();
    try expectStrings("if", l.name.as_str(l.content));
    try expectEqual(.if_, l.token);

    l.nexti();
    try expectStrings("else", l.name.as_str(l.content));
    try expectEqual(.else_, l.token);

    l.nexti();
    try expectStrings("@", l.name.as_str(l.content));
    try expectEqual(.at, l.token);

    l.nexti();
    try expectStrings(".", l.name.as_str(l.content));
    try expectEqual(.dot, l.token);

    l.nexti();
    try expectStrings("{", l.name.as_str(l.content));
    try expectEqual(.obrace, l.token);

    l.nexti();
    try expectStrings("}", l.name.as_str(l.content));
    try expectEqual(.cbrace, l.token);

    l.nexti();
    try expectStrings("{", l.name.as_str(l.content));
    try expectEqual(.obrace, l.token);

    l.nexti();
    try expectStrings("struct", l.name.as_str(l.content));
    try expectEqual(.struct_, l.token);

    l.nexti();
    try expectStrings("@", l.name.as_str(l.content));
    try expectEqual(.at, l.token);

    l.nexti();
    try expectEqual(.end, l.token);
}

test "lex brackets" {
    const source_code = "[11]u8 arr[0]";
    var l = Lexer.init(source_code, "test.zig");

    l.nexti();
    try expectStrings("[", l.name.as_str(l.content));
    try expectEqual(.obracket, l.token);

    l.nexti();
    try expectEqual(11, l.integer_value);
    try expectEqual(.int, l.token);

    l.nexti();
    try expectStrings("]", l.name.as_str(l.content));
    try expectEqual(.cbracket, l.token);

    l.nexti();
    try expectStrings("u8", l.name.as_str(l.content));
    try expectEqual(.id, l.token);

    l.nexti();
    try expectStrings("arr", l.name.as_str(l.content));
    try expectEqual(.id, l.token);

    l.nexti();
    try expectEqual(.obracket, l.token);

    l.nexti();
    try expectEqual(0, l.integer_value);
    try expectEqual(.int, l.token);

    l.nexti();
    try expectEqual(.cbracket, l.token);

    l.nexti();
    try expectEqual(.end, l.token);
}

test "lex while break continue" {
    const source_code =
        \\ while true { continue; break; } while_loop breaking continued
    ;
    var l = Lexer.init(source_code, "test.zig");

    l.nexti();
    try expectStrings("while", l.name.as_str(l.content));
    try expectEqual(.while_, l.token);

    l.nexti();
    try expectEqual(.bool_, l.token);
    try expectEqual(true, l.bool_value);

    l.nexti();
    try expectEqual(.obrace, l.token);

    l.nexti();
    try expectStrings("continue", l.name.as_str(l.content));
    try expectEqual(.continue_, l.token);

    l.nexti();
    try expectEqual(.semicolon, l.token);

    l.nexti();
    try expectStrings("break", l.name.as_str(l.content));
    try expectEqual(.break_, l.token);

    l.nexti();
    try expectEqual(.semicolon, l.token);

    l.nexti();
    try expectEqual(.cbrace, l.token);

    l.nexti();
    try expectStrings("while_loop", l.name.as_str(l.content));
    try expectEqual(.id, l.token);

    l.nexti();
    try expectStrings("breaking", l.name.as_str(l.content));
    try expectEqual(.id, l.token);

    l.nexti();
    try expectStrings("continued", l.name.as_str(l.content));
    try expectEqual(.id, l.token);

    l.nexti();
    try expectEqual(.end, l.token);
}

test "lex modulo, not equal, and logical not operators" {
    const source_code = "10 % 3 != !true and not false";
    var l = Lexer.init(source_code, "test.zig");

    l.nexti();
    try expectEqual(10, l.integer_value);
    try expectEqual(.int, l.token);

    l.nexti();
    try expectStrings("%", l.name.as_str(l.content));
    try expectEqual(.modulo, l.token);

    l.nexti();
    try expectEqual(3, l.integer_value);
    try expectEqual(.int, l.token);

    l.nexti();
    try expectStrings("!=", l.name.as_str(l.content));
    try expectEqual(.neq, l.token);

    l.nexti();
    try expectStrings("!", l.name.as_str(l.content));
    try expectEqual(.not_, l.token);

    l.nexti();
    try expectEqual(true, l.bool_value);
    try expectEqual(.bool_, l.token);

    l.nexti();
    try expectStrings("and", l.name.as_str(l.content));
    try expectEqual(.and_, l.token);

    l.nexti();
    try expectStrings("not", l.name.as_str(l.content));
    try expectEqual(.not_, l.token);

    l.nexti();
    try expectEqual(false, l.bool_value);
    try expectEqual(.bool_, l.token);

    l.nexti();
    try expectEqual(.end, l.token);
}

test "lex return keyword" {
    const source_code = "return; return x; return 42;";
    var l = Lexer.init(source_code, "test.zig");

    l.nexti();
    try expectStrings("return", l.name.as_str(l.content));
    try expectEqual(.return_, l.token);

    l.nexti();
    try expectEqual(.semicolon, l.token);

    l.nexti();
    try expectStrings("return", l.name.as_str(l.content));
    try expectEqual(.return_, l.token);

    l.nexti();
    try expectStrings("x", l.name.as_str(l.content));
    try expectEqual(.id, l.token);

    l.nexti();
    try expectEqual(.semicolon, l.token);

    l.nexti();
    try expectStrings("return", l.name.as_str(l.content));
    try expectEqual(.return_, l.token);

    l.nexti();
    try expectEqual(42, l.integer_value);
    try expectEqual(.int, l.token);

    l.nexti();
    try expectEqual(.semicolon, l.token);

    l.nexti();
    try expectEqual(.end, l.token);
}

test "lex ampersand, deref, and 64-bit integer literals" {
    const source_code = "&x ptr.* 5000000000";
    var l = Lexer.init(source_code, "test.zig");

    l.nexti();
    try expectStrings("&", l.name.as_str(l.content));
    try expectEqual(.ampersand, l.token);

    l.nexti();
    try expectStrings("x", l.name.as_str(l.content));
    try expectEqual(.id, l.token);

    l.nexti();
    try expectStrings("ptr", l.name.as_str(l.content));
    try expectEqual(.id, l.token);

    l.nexti();
    try expectEqual(.dot, l.token);

    l.nexti();
    try expectEqual(.prod, l.token);

    l.nexti();
    try expectEqual(@as(?i128, 5000000000), l.integer_value);
    try expectEqual(.int, l.token);

    l.nexti();
    try expectEqual(.end, l.token);
}

test "lex slice type and @slice expression" {
    const source_code = "[]u8 @slice(arr, 0, 5)";
    var l = Lexer.init(source_code, "test.zig");

    l.nexti();
    try expectEqual(.obracket, l.token);
    l.nexti();
    try expectEqual(.cbracket, l.token);
    l.nexti();
    try expectStrings("u8", l.name.as_str(l.content));
    try expectEqual(.id, l.token);

    l.nexti();
    try expectEqual(.at, l.token);
    l.nexti();
    try expectStrings("slice", l.name.as_str(l.content));
    try expectEqual(.id, l.token);
    l.nexti();
    try expectEqual(.oparen, l.token);
    l.nexti();
    try expectStrings("arr", l.name.as_str(l.content));
    try expectEqual(.id, l.token);
    l.nexti();
    try expectEqual(.comma, l.token);
    l.nexti();
    try expectEqual(@as(?i128, 0), l.integer_value);
    try expectEqual(.int, l.token);
    l.nexti();
    try expectEqual(.comma, l.token);
    l.nexti();
    try expectEqual(@as(?i128, 5), l.integer_value);
    try expectEqual(.int, l.token);
    l.nexti();
    try expectEqual(.cparen, l.token);

    l.nexti();
    try expectEqual(.end, l.token);
}

test "lex // comments, division, and #syscall tokens" {
    const source_code =
        \\// comment line
        \\10 / 2 // trailing comment
        \\#write(1, buf, len)
    ;
    var l = Lexer.init(source_code, "test.zig");

    l.nexti();
    try expectEqual(@as(?i128, 10), l.integer_value);
    try expectEqual(.int, l.token);
    l.nexti();
    try expectEqual(.div, l.token);
    l.nexti();
    try expectEqual(@as(?i128, 2), l.integer_value);
    try expectEqual(.int, l.token);

    l.nexti();
    try expectStrings("#", l.name.as_str(l.content));
    try expectEqual(.hash, l.token);
    l.nexti();
    try expectStrings("write", l.name.as_str(l.content));
    try expectEqual(.id, l.token);
    l.nexti();
    try expectEqual(.oparen, l.token);
    l.nexti();
    try expectEqual(@as(?i128, 1), l.integer_value);
    try expectEqual(.int, l.token);
    l.nexti();
    try expectEqual(.comma, l.token);
    l.nexti();
    try expectStrings("buf", l.name.as_str(l.content));
    try expectEqual(.id, l.token);
    l.nexti();
    try expectEqual(.comma, l.token);
    l.nexti();
    try expectStrings("len", l.name.as_str(l.content));
    try expectEqual(.id, l.token);
    l.nexti();
    try expectEqual(.cparen, l.token);

    l.nexti();
    try expectEqual(.end, l.token);
}

test "lex c-string literals without colliding with c identifiers" {
    const source_code =
        \\c"hello.txt" c count
    ;
    var l = Lexer.init(source_code, "test.zig");

    l.nexti();
    try expectStrings("hello.txt", l.name.as_str(l.content));
    try expectEqual(.cstr, l.token);

    l.nexti();
    try expectStrings("c", l.name.as_str(l.content));
    try expectEqual(.id, l.token);

    l.nexti();
    try expectStrings("count", l.name.as_str(l.content));
    try expectEqual(.id, l.token);

    l.nexti();
    try expectEqual(.end, l.token);
}

test "lex import statement" {
    const source_code =
        \\import "lib/math.sub";
    ;
    var l = Lexer.init(source_code, "test.zig");

    l.nexti();
    try expectStrings("import", l.name.as_str(l.content));
    try expectEqual(.import_, l.token);

    l.nexti();
    try expectStrings("lib/math.sub", l.name.as_str(l.content));
    try expectEqual(.str, l.token);

    l.nexti();
    try expectEqual(.semicolon, l.token);

    l.nexti();
    try expectEqual(.end, l.token);
}

test "lex u64 max and i64 min magnitude literals" {
    const source_code = "18446744073709551615 9223372036854775808";
    var l = Lexer.init(source_code, "test.zig");

    l.nexti();
    try expectEqual(@as(?i128, 18446744073709551615), l.integer_value);
    try expectEqual(.int, l.token);

    l.nexti();
    try expectEqual(@as(?i128, 9223372036854775808), l.integer_value);
    try expectEqual(.int, l.token);

    l.nexti();
    try expectEqual(.end, l.token);
}
