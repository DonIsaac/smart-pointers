const std = @import("std");
const builtin = @import("builtin");

/// Store extra data in a pointer's unused bits.
///
/// `TaggedPtr` supports mutable and `const` pointers, as well as nullable
/// pointer types. It does not support slices or C pointers.
///
/// A pointer's `Tag` must have a well-defined bit layout (a packed struct,
/// enum, integer, etc) that is small enough to fit within the least-significant
/// bits left unused by the pointer's alignment. Any sufficiently-small type
/// allowed as a field within a `packed struct` works.
///
/// Specifically, this must hold:
///
/// ```
/// @bitSizeOf(Tag) <= log2(Ptr's alignment)
/// ```
///
/// If you need more space for your `Tag`, simply increase your pointer's
/// alignment.
///
/// ```
/// const WidePtr = TaggedPtr(*align(8) u32, u3);
/// ```
///
/// ### Strings
///
/// Since `TaggedPtr` requires pointers to be one word wide, slices are not
/// supported. However, it is possible to tag string pointers if you use a
/// many-item pointer. Unfortunately Zig does not allow directly specifying
/// alignment for static strings, so the ergonomics are a little clunky. If you
/// really want to do this, here's an example to get you started.
///
/// ```zig
/// const CStr = TaggedPtr([*:0]align(8) const u8, i3);
///
/// const hello align(8) = "hello".*;
/// const ptr: CStr = .init(&hello, -1);
///
/// // get the sentinel's position at runtime to convert back to a slice
/// const len = std.mem.indexOfSentinel(u8, 0, ptr.ref());
/// const slice:[]const u8 = ptr.ref()[0..len];
/// ```
pub fn TaggedPtr(
    /// Pointer type, e.g. `*u32`. May be optional
    Ptr: type,
    Tag: type,
) type {
    const is_optional, const pointer = switch (@typeInfo(Ptr)) {
        .pointer => |p| .{ false, p },
        .optional => |opt| .{ true, @typeInfo(opt.child).pointer },
        else => @compileError("Ptr must be a pointer or optional pointer, got " ++ @typeName(Ptr)),
    };
    _ = is_optional;
    const alignment = pointer.attrs.@"align" orelse @alignOf(pointer.child);

    std.debug.assert(@sizeOf(Ptr) == @sizeOf(usize)); // Fat pointers are not supported.
    std.debug.assert(std.math.log2(alignment) >= @bitSizeOf(Tag)); // Tag must fit in unused bits

    const PtrBits = @Int(.unsigned, @bitSizeOf(usize) - @bitSizeOf(Tag));
    const TagBits = @Int(.unsigned, @bitSizeOf(Tag));

    const tag_mask: usize = std.math.maxInt(TagBits);

    return packed struct(usize) {
        tag: Tag,
        bits: PtrBits,

        const Self = @This();
        pub const Child = pointer.child;

        /// Tag `ptr` with some data. `ptr`, `tag`, and the memory addressed by
        /// `ptr` are not modified.
        ///
        /// Providing a misaligned `ptr` is checked illegal behavior.
        pub fn init(ptr: Ptr, tag: Tag) Self {
            if (comptime builtin.mode == .debug) {
                // note: mostly enforced by the above bitsize assertion. Because
                // the guarantee is enforced elsewhere, this assertion gets
                // removed in ReleaseSafe builds.
                std.debug.assert(@intFromPtr(ptr) & tag_mask == 0);
            }
            var tagged: Self = @fromBackingInt(@intFromPtr(ptr));
            tagged.tag = tag;
            return tagged;
        }

        /// Get the original untagged pointer for dereferencing.
        pub fn ref(self: Self) Ptr {
            const raw: usize = @backingInt(self);
            return @ptrFromInt(raw & ~tag_mask);
        }
    };
}

test TaggedPtr {
    const Payload = packed struct {
        a: bool = false,
        b: bool = false,
        pub fn eql(self: @This(), other: @This()) bool {
            return self.a == other.a and self.b == other.b;
        }
    };
    const Ptr = TaggedPtr(*usize, Payload);

    var data: usize = 0;
    const ptr: Ptr = .init(&data, .{});
    try std.testing.expectEqual(Payload{ .a = false, .b = false }, ptr.tag);
    try std.testing.expectEqual(0, ptr.ref().*);

    ptr.ref().* = 1;
    try std.testing.expectEqual(1, data);
}

test "optional pointers" {
    const Payload = enum(u1) { foo = 0, bar };
    const Ptr = TaggedPtr(?*usize, Payload);

    var ptr: Ptr = .init(null, .foo);
    try std.testing.expectEqual(
        @as(usize, 0),
        @as(usize, @backingInt(ptr)),
    );
    try std.testing.expectEqual(null, ptr.ref());

    ptr.tag = .bar;
    try std.testing.expectEqual(
        @as(usize, 1),
        @as(usize, @backingInt(ptr)),
    );
    try std.testing.expectEqual(null, ptr.ref());
}

test "C strings" {
    const CStr = TaggedPtr(
        [*:0]align(8) const u8,
        packed struct(u2) { a: u1, b: bool },
    );

    const hello align(8) = "hello".*;
    const ptr: CStr = .init(&hello, .{ .a = 0, .b = true });

    const len = std.mem.indexOfSentinel(u8, 0, ptr.ref());
    try std.testing.expectEqualStrings("hello", ptr.ref()[0..len]);
    try std.testing.expect(ptr.tag.b);
    try std.testing.expectEqual(0, ptr.tag.a);
}

test "undefined tags" {
    const Payload = enum(u1) { foo = 0, bar };
    const Ptr = TaggedPtr(*usize, Payload);

    var data: usize = 10;
    const ptr: Ptr = .init(&data, undefined);
    try std.testing.expectEqual(10, ptr.ref().*);
}
