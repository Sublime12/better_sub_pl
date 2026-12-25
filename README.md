# sub2_lang (`better_sub_pl`)

A statically typed compiled programming language written in Zig (0.17.1) targeting Linux x86-64 assembly (`as` + `ld`).

## Language Features

### Comments
Single-line comments start with `//`:
```sub
// this is a comment
```

### Multi-File Imports & Standard Library (`@std.sub`)
Source files can import other `.sub` files with top-level `import` statements:
```sub
import "@std.sub";      // compiler standard library (resolved under std/)
import "lib/math.sub";  // user file (resolved relative to the importing file)
```

- Paths starting with `@` resolve inside the compiler's `std/` directory (paths escaping `std/` are rejected).
- User import paths are resolved relative to the importing file's directory; absolute import paths (e.g. `"/etc/passwd"`) are disallowed.
- Imports share a flat global scope (all imported `struct` and `fn` declarations are merged into the program).
- Imported files are deduplicated by resolved path, so diamond and circular imports are handled automatically without duplicate declarations.

#### Standard Library (`std/std.sub`)
- `args() [][]u8` — reads `/proc/self/cmdline` and returns all CLI arguments as a slice of `[]u8` slices (each slice is also NUL-terminated at `arg.ptr[arg.len]`).

### Primitive Types & Strict Typing
- `i8`, `u8` (1-byte signed / unsigned integers)
- `i16`, `u16` (2-byte signed / unsigned integers)
- `i32`, `u32` (4-byte signed / unsigned integers)
- `i64`, `u64` (8-byte signed / unsigned integers)
- `f32`, `f64` (4-byte / 8-byte IEEE-754 floating-point numbers)
- `bool` (1-byte boolean, literals `true` / `false`)

Implicit numeric conversions between typed expressions are forbidden (including `f32` <-> `f64` and integer <-> float). Untyped integer literals (such as `0`, `65`, `5000000000`, `18446744073709551615`) adapt to the expected or peer integer type when their value fits in range, and untyped float literals (such as `1.5`, `-3.7`) adapt to `f32` or `f64`; otherwise use `expr as DestType`.

### Safe Explicit Casts (`as`)
```sub
var a: i32 = 65;
var b: u8 = a as u8;
var index: u64 = a as u64;
var ratio: f64 = a as f64;
var truncated: i32 = -3.7 as i32; // -3 (truncates toward zero)
```

- `value as DestType` converts between any numeric types (`i8`, `u8`, `i16`, `u16`, `i32`, `u32`, `i64`, `u64`, `f32`, `f64`) with runtime range checking, or between pointer types (`*T` -> `*U`) with runtime alignment checking.
- Float-to-integer casts truncate toward zero (C convention: `3.7` -> `3`, `-3.7` -> `-3`) and fail on `NaN`, `±inf`, or out-of-range values.
- If the runtime value cannot be represented in `DestType` (e.g. negative value cast to an unsigned type, overflow/underflow, `NaN`/`±inf` to integer, or misaligned pointer), the program prints `invalid cast` to `stderr` and exits with code `1`.

### Variables and Reassignment
```sub
var count: i32 = 10;
count = count + 1;
var buffer: [64]u8;  // zero-initialized when no initializer is provided
```
Local variables declared with `var` are mutable within their lexical scope. Declarations without `= expr` are zero-initialized.

### Operators and Precedence
- **Unary:** `-x`, `!x`, `not x`, `&lvalue`
- **Cast:** `value as Type`
- **Postfix:** `value.field`, `value[index]`, `pointer.*`
- **Multiplicative:** `*`, `/`, `%`
- **Additive:** `+`, `-`
- **Comparisons:** `<`, `<=`, `>`, `>=`, `==`, `!=`
- **Logical (short-circuiting):** `and`, `or`
- **Grouping:** `(expr)`

### Control Flow
- `if` / `elseif` / `else` blocks
- `while` loops with `break` and `continue`

```sub
var i: i32 = 0;
while i < 10 {
    if i == 5 {
        break;
    }
    i = i + 1;
}
```

### Functions
Functions can take typed parameters and optionally specify a return type:

```sub
fn add(a: i32, b: i32) i32 {
    return a + b;
}
```

- **Parameters** are passed by **immutable const reference** (`const ref`) by default. Reassigning a parameter binding or mutating fields/elements of a non-pointer parameter is rejected during semantic analysis.
- **Return values** use a caller-provided destination pointer in `rdi`, allowing both primitives and aggregates (`struct`, `[N]T`, `[]T`) to be written directly into the caller's target storage.

### Structs
User-defined structs support forward references, nesting, natural field alignment, and `@StructName{ ... }` initialization:

```sub
struct Point {
    x: i32,
    y: i32,
}

var p: Point = @Point{ .x = 1, .y = 2 };
p.x = 10;
```

### Generics & `@size_of`
Structs and functions can be parameterized with `<T, ...>` and are monomorphized at compile time:

```sub
struct Node<T> {
    element: T,
    next: *Node<T>,
}

fn swap<T>(a: *T, b: *T) {
    var tmp: T = a.*;
    a.* = b.*;
    b.* = tmp;
}

var a: i32 = 1;
var b: i32 = 2;
swap(&a, &b);                 // type inference
swap<i32>(&a, &b);            // explicit type argument
var n: Node<i32> = @Node<i32>{ .element = 10, .next = &n };
var bytes: u64 = @size_of(Node<i32>); // 16
```

- Generic structs are instantiated with `@StructName<Type, ...>{ ... }` and support self-referential pointer fields (`*Node<T>`).
- Generic functions support both explicit type arguments (`fn_name<T>(...)`) and argument-based type inference (`fn_name(...)`).
- `@size_of(Type)` evaluates at compile time to the byte size of `Type` as `u64` (including generic type parameters like `@size_of(T)`).

### Fixed-Size Arrays (`[N]T`)
Fixed-size arrays support array literals, string-literal initialization for `[N]u8`, static and dynamic indexing, and a read-only `.len` (`u64`) property:

```sub
var message: [5]u8 = "Hello";
var numbers: [3]i32 = [10, 20, 30];
var length: u64 = message.len;
```

- Array, slice, and pointer indexing (`arr[i]`, `s[i]`, `ptr[i]`) and `@slice(base, start, end)` bounds strictly require `u64` (or non-negative integer literals).
- Out-of-bounds constant indices are rejected at compile time.
- Dynamic array accesses perform runtime bounds checks and print `index out of bounds` to `stderr` and exit with code `1` on violation.

### Slices (`[]T`)
Slices are fat pointers (`{ ptr: *T, len: u64 }`, 16 bytes, alignment 8) written `[]T` (array syntax without a fixed length):

```sub
var buffer: [5]u8 = "Hello";
var full: []u8 = buffer;                // array-to-slice coercion
var sub: []u8 = @slice(buffer, 1, 4);   // slice from array, slice, or pointer
var lit: []u8 = "World";                // string literal coercion
var nums: []i32 = [1, 2, 3];            // array literal coercion
var ptr: *u8 = sub.ptr;
var len: u64 = sub.len;
sub[0] = 65;                            // elements are mutable
```

- `@slice(base, start, end)` creates a slice from a `[N]T` array, `[]T` slice, or `*T` pointer with compile-time (for constants) and runtime bounds assertions.
- String literals coerced to `[]u8` (`var s: []u8 = "Hello";`) store a trailing NUL (`0`) byte at `s.ptr[s.len]` while keeping `s.len == 5`.
- C-string literals (`c"examples/helloworld.sub"`) produce a NUL-terminated `*u8` directly, convenient for Linux syscalls like `#open(c"file.txt", 0, 0)`.
- All slice element accesses (`s[i]`) perform runtime bounds assertions (`index out of bounds` to `stderr`, exit code `1`).
- A slice parameter binding itself is immutable, while elements accessed through it (`s[i] = ...`) are mutable.

### Mutable Pointers (`*T`)
Mutable pointers support address-of (`&expr`), dereference (`ptr.*`), pointer indexing (`ptr[i]`), pointer equality (`==` / `!=`), and self-referential structs:

```sub
fn increment(value: *i32) {
    value.* = value.* + 1;
}

var x: i32 = 41;
increment(&x);
```

- Taking `&param` of an immutable const-ref parameter is rejected.
- Passing a `*T` parameter keeps the pointer binding itself immutable while allowing mutation through `ptr.*` and `ptr[i]`.

### Linux x86-64 Syscalls (`#name(...)`)
Built-in Linux x86-64 syscall intrinsics are invoked with `#name(args...)`, matching Linux syscall signatures directly (no hardcoded `put_char` builtin):

| Syscall | # | Signature |
|---|---:|---|
| `#read` | 0 | `(fd: i32, buffer: *u8, count: u64) i64` |
| `#write` | 1 | `(fd: i32, buffer: *u8, count: u64) i64` |
| `#open` | 2 | `(pathname: *u8, flags: i32, mode: i32) i32` |
| `#close` | 3 | `(fd: i32) i32` |
| `#mmap` | 9 | `(addr: u64, length: u64, prot: i32, flags: i32, fd: i32, offset: i64) *u8` |
| `#munmap` | 11 | `(addr: *u8, length: u64) i32` |
| `#exit` | 60 | `(status: i32)` |

```sub
fn write_slice(fd: i32, data: []u8) i64 {
    return #write(fd, data.ptr, data.len);
}

fn main() {
    var msg: []u8 = "Hello!";
    write_slice(1, msg);
    #exit(0);
}
```

## Building and Running

Requires Zig 0.17.1, GNU `as`, and `ld` on Linux x86-64.

```bash
# Build the compiler
zig build

# Compile and assemble/link a program (outputs ./build/output)
./zig-out/bin/sub2_lang --gen examples/slices.sub
./build/output

# Optional compiler flags
./zig-out/bin/sub2_lang --ast examples/slices.sub   # print parsed AST
./zig-out/bin/sub2_lang --sema examples/slices.sub  # run semantic analysis
```

## Running Tests

```bash
zig fmt --check .
zig build
./zig-out/bin/test
zig build test
zig build functional-test
```

## Project Conventions

See [AGENTS.md](AGENTS.md) and [doc/naming-conventions.md](doc/naming-conventions.md) for codebase naming conventions and guidelines.
