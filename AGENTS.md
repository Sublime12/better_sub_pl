# Project Guidelines

## Naming Conventions

Follow these naming conventions throughout this codebase (see `doc/naming-conventions.md` for full details):

- **Functions, methods, variables, parameters, struct fields, enum/union tags, and files:** `snake_case` (e.g., `parse_fn_decl`, `get_field`, `lookup_type_by_name`, `current_offset`). Do **not** use `camelCase` for function or method names.
- **Types (`struct`, `enum`, `union`, error sets):** `PascalCase` (e.g., `TypeExpr`, `SemaResult`, `SemaErr`).
- **Constants:** `SCREAMING_SNAKE_CASE` (e.g., `LIMIT`, `BUILD_DIR`, `I32_TYPE_ID`).
- **Avoid abbreviations:** Prefer full, descriptive words (`calculate_block_stack_size`, `register_for_size`, `destination_offset`, `field_index`, `struct_init`, `CodegenContext`) over shortenings (`calc`, `reg`, `dest`, `fidx`, `si`, `fa`, `ctx`). Only use established language keywords and phase names (`fn`, `var`, `ast`, `sema`, `gen`).
- **Consistent terminology across concepts:** Use the same domain term across related fields, types, and functions rather than mixing synonyms or narrower terms (e.g., pair `types` with `generic_types` and `type_instantiations`, not `generic_structs` and `struct_instantiations`; pair `fn_*` consistently across signatures, templates, and instantiations).
- **Keyword collisions:** Append a trailing underscore (`type_`, `var_`, `if_`, `struct_`, `bool_`).
- **Phase prefixes:** Use `parse_*`, `sema_*`, `gen_*`, and `create_*` for parser, semantic analysis, codegen, and AST constructor functions.
- **Top-of-file imports:** Alias imported types and free (non-struct) functions at the top of the file (e.g. `const parse = parser_pkg.parse;`, `const sema = sema_pkg.sema;`) instead of calling `*_pkg.fn_name(...)` inline.

## Code Safety & Exhaustive Dispatch

- **Never assume a fallback `else` case represents a specific type or variant.** Explicitly check every expected case (e.g., `if (type_id == F32_TYPE_ID) { ... } else if (type_id == F64_TYPE_ID) { ... } else { unreachable; }`, or an exhaustive `switch` with `else => unreachable` / `panic`) so unexpected cases fail loudly instead of silently falling through.

## Documentation

- Always keep `README.md` and `doc/` up to date whenever adding, modifying, or removing language features, syntax, types, or CLI options.

## Testing & CI

Run all checks locally before pushing:
- `zig fmt --check .`
- `zig build`
- `./zig-out/bin/test`
- `zig build test`
- `zig build functional-test`
