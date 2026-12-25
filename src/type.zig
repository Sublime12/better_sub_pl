const std = @import("std");

pub const TypeId = usize;

pub const PrimitiveKind = enum {
    i8,
    u8,
    i16,
    u16,
    i32,
    u32,
    i64,
    u64,
    f32,
    f64,
    bool,
};

pub const StructField = struct {
    name: []const u8,
    type_id: TypeId,
    offset: usize,
};

pub const StructType = struct {
    name: []const u8,
    fields: std.ArrayList(StructField),

    pub fn get_field(self: StructType, field_name: []const u8) ?StructField {
        for (self.fields.items) |field| {
            if (std.mem.eql(u8, field.name, field_name)) return field;
        }
        return null;
    }
};

pub const ArrayType = struct {
    element_type_id: TypeId,
    length: usize,
};

pub const SliceType = struct {
    element_type_id: TypeId,
};

pub const PointerType = struct {
    pointee_type_id: TypeId,
};

pub const TypeKind = union(enum) {
    primitive: PrimitiveKind,
    struct_: StructType,
    array: ArrayType,
    slice: SliceType,
    pointer: PointerType,
};

pub const Type = struct {
    name: []const u8,
    size: usize,
    alignment: usize,
    kind: TypeKind,
};
