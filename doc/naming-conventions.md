# Naming Conventions

Follow these naming conventions across the compiler source code and `.sub` examples:

| Item | Convention | Examples |
| :--- | :--- | :--- |
| Functions & methods | `snake_case` | `parse_fn_decl`, `resolve_type_expr`, `get_field`, `gen_if_stmt` |
| Variables & parameters | `snake_case` | `file_path`, `current_offset`, `type_id`, `if_stmt` |
| Struct fields & enum/union tags | `snake_case` | `fn_sign`, `return_type`, `struct_decl`, `field_access` |
| Files & modules | `snake_case` | `functional_tests.zig`, `struct_basic.sub` |
| Types (`struct`, `enum`, `union`, error sets) | `PascalCase` | `TypeExpr`, `StructField`, `SemaResult`, `SemaErr`, `CodegenContext` |
| Constants | `SCREAMING_SNAKE_CASE` | `LIMIT`, `BUILD_DIR`, `I32_TYPE_ID`, `GREEN_TAG` |

## Additional Guidelines

- **Avoid abbreviations:** Use clear, full words for functions, variables, parameters, and types (e.g., `calculate_block_stack_size`, `register_for_size`, `destination_offset`, `field_index`, `struct_init`, `CodegenContext`) rather than cryptic shortenings (`calc_*`, `reg_*`, `dest_*`, `fidx`, `si`, `fa`, `ctx`). Only keep established language keywords and compiler phase names (`fn`, `var`, `ast`, `sema`, `gen`).
- **Consistent terminology across concepts:** Keep domain terminology consistent across related structs, fields, and helpers instead of mixing synonyms or narrower terms (e.g., if concrete definitions are stored in `types`, name the corresponding generic and instantiated counterparts `generic_types`, `type_instantiations`, `GenericTypeTemplate`, and `TypeInstantiation` rather than `generic_structs` / `struct_instantiations`).

- **Keyword collisions:** When a field, variable, or tag name collides with a Zig keyword, append a trailing underscore (`type_`, `var_`, `if_`, `struct_`, `bool_`).
- **Stage prefixes:** Prefix compiler phase helpers with their stage name for clarity:
  - Parser: `parse_*` (e.g., `parse_struct_decl`, `parse_expr`)
  - Semantic analysis: `sema_*` (e.g., `sema_fn_decl`, `sema_block`, `sema_expr`)
  - Code generation: `gen_*` (e.g., `gen_fn`, `gen_block`, `gen_if_stmt`)
- **AST constructors:** Name constructors on AST types `create` or `create_*` (e.g., `Expr.create_var`, `TypeExpr.create_named`, `ProgramDecl.create_struct`).
- **Error names:** Use concise `PascalCase` names in error sets (e.g., `UnknownType`, `DuplicateField`, `RecursiveStruct`).
- **Tests:** Name test helpers in `snake_case` (`test_run_sema`, `test_compile_to_assembly`) and use descriptive lowercase strings for `test "..."` blocks.
- **Top-of-file imports:** Import module packages with a `_pkg` suffix and alias types and free (non-struct) functions at the top of the file rather than qualifying calls inline:
  ```zig
  const sema_pkg = @import("sema.zig");

  const SemaResult = sema_pkg.SemaResult;

  const sema = sema_pkg.sema;
  ```
