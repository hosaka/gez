//! Just enough of D-Bus to ask the desktop a question and hear when its answer changes: the
//! session bus, method calls with string arguments, and the replies and signals that come back,
//! read without blocking. https://dbus.freedesktop.org/doc/dbus-specification.html

const std = @import("std");

pub const MessageType = enum(u8) {
    method_call = 1,
    method_return = 2,
    @"error" = 3,
    signal = 4,
    _,
};

/// A message that's come in. Its strings and body are in the connection's buffer, they last until
/// the next one's read.
pub const Message = struct {
    type: MessageType,
    /// the call it answers, for a reply or an error
    reply_serial: ?u32 = null,
    path: ?[]const u8 = null,
    interface: ?[]const u8 = null,
    member: ?[]const u8 = null,
    error_name: ?[]const u8 = null,
    signature: []const u8 = "",
    body: []const u8 = "",
    endian: std.builtin.Endian = .little,

    pub fn reader(self: Message) Body {
        return .{ .bytes = self.body, .endian = self.endian };
    }
};

/// Reads a message's body, its values one after another
pub const Body = struct {
    bytes: []const u8,
    endian: std.builtin.Endian,
    at: usize = 0,

    pub fn string(self: *Body) ![]const u8 {
        const len: usize = try self.uint32();
        if (self.bytes.len - self.at < len + 1) return error.Truncated;
        defer self.at += len + 1;
        return self.bytes[self.at..][0..len];
    }

    pub fn uint32(self: *Body) !u32 {
        try self.alignTo(4);
        if (self.bytes.len - self.at < 4) return error.Truncated;
        defer self.at += 4;
        return std.mem.readInt(u32, self.bytes[self.at..][0..4], self.endian);
    }

    /// A variant's uint32, through as many variants as it's wrapped in
    pub fn variantUint32(self: *Body) !u32 {
        const kind = try self.signature();
        if (std.mem.eql(u8, kind, "u")) return self.uint32();
        if (std.mem.eql(u8, kind, "v")) return self.variantUint32();
        return error.UnexpectedType;
    }

    fn signature(self: *Body) ![]const u8 {
        if (self.at >= self.bytes.len) return error.Truncated;
        const len: usize = self.bytes[self.at];
        if (self.bytes.len - self.at < len + 2) return error.Truncated;
        defer self.at += len + 2;
        return self.bytes[self.at + 1 ..][0..len];
    }

    fn alignTo(self: *Body, alignment: usize) !void {
        self.at = std.mem.alignForward(usize, self.at, alignment);
        if (self.at > self.bytes.len) return error.Truncated;
    }
};

/// A connection to the session bus
pub const Connection = struct {
    stream: std.Io.net.Stream,
    io: std.Io,
    /// the last call's serial, the bus wants each one different
    serial: u32 = 0,
    /// what's been read and not taken yet
    buffer: [8192]u8 = undefined,
    len: usize = 0,
    /// the message `next` returned last, it's dropped from the buffer when the next one's read
    taken: usize = 0,

    /// Connects to the session bus, and says hello to it as it wants first. It's quick: the bus
    /// answers straight away, and nothing waits for anything else.
    pub fn open(io: std.Io, environ: *const std.process.Environ.Map) !Connection {
        var path_buffer: [std.Io.net.UnixAddress.max_len]u8 = undefined;
        const address = try sessionBus(environ, &path_buffer);
        const stream = try address.connect(io);
        errdefer stream.close(io);

        var connection: Connection = .{ .stream = stream, .io = io };
        try connection.authenticate();
        _ = try connection.call("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "Hello", &.{});
        return connection;
    }

    pub fn close(self: *Connection) void {
        self.stream.close(self.io);
    }

    /// Sends a call with string arguments, without waiting for its answer. Its serial, for
    /// matching the answer that comes back from `next`.
    pub fn call(self: *Connection, destination: []const u8, path: []const u8, interface: []const u8, member: []const u8, args: []const []const u8) !u32 {
        self.serial +%= 1;
        if (self.serial == 0) self.serial = 1;
        var bytes: [1024]u8 = undefined;
        const message = try methodCall(&bytes, self.serial, destination, path, interface, member, args);
        try self.send(message);
        return self.serial;
    }

    /// A message that's come in, if one has, never waiting for one
    pub fn next(self: *Connection) !?Message {
        // the last one's done with
        std.mem.copyForwards(u8, self.buffer[0 .. self.len - self.taken], self.buffer[self.taken..self.len]);
        self.len -= self.taken;
        self.taken = 0;

        while (true) {
            if (try parse(self.buffer[0..self.len])) |parsed| {
                self.taken = parsed.len;
                return parsed.message;
            }
            if (self.len == self.buffer.len) return error.MessageTooBig;
            if (!try self.readable()) return null;
            var data = [_][]u8{self.buffer[self.len..]};
            const count = try self.stream.read(self.io, &data);
            if (count == 0) return error.EndOfStream;
            self.len += count;
        }
    }

    /// Whether there's something to read, without waiting
    fn readable(self: *Connection) !bool {
        var fds = [_]std.posix.pollfd{.{ .fd = self.stream.socket.handle, .events = std.posix.POLL.IN, .revents = 0 }};
        return try std.posix.poll(&fds, 0) > 0;
    }

    fn send(self: *Connection, bytes: []const u8) !void {
        var buffer: [256]u8 = undefined;
        var writer = self.stream.writer(self.io, &buffer);
        try writer.interface.writeAll(bytes);
        try writer.interface.flush();
    }

    /// SASL's EXTERNAL, the bus knows who's on the other end of the socket. BEGIN goes with the
    /// first call.
    fn authenticate(self: *Connection) !void {
        var line_buffer: [64]u8 = undefined;
        try self.send(try authLine(&line_buffer, std.posix.system.getuid()));

        // OK and the bus's id, or REJECTED
        var reply: [128]u8 = undefined;
        var len: usize = 0;
        while (std.mem.indexOf(u8, reply[0..len], "\r\n") == null) {
            if (len == reply.len) return error.AuthenticationFailed;
            var data = [_][]u8{reply[len..]};
            const count = try self.stream.read(self.io, &data);
            if (count == 0) return error.EndOfStream;
            len += count;
        }
        if (!std.mem.startsWith(u8, reply[0..len], "OK ")) return error.AuthenticationFailed;
        try self.send("BEGIN\r\n");
    }
};

/// The bus wants the uid in decimal, each of its digits in hex
fn authLine(buffer: []u8, uid: u32) ![]const u8 {
    var digits_buffer: [10]u8 = undefined;
    const digits = try std.fmt.bufPrint(&digits_buffer, "{d}", .{uid});
    var writer: std.Io.Writer = .fixed(buffer);
    try writer.writeAll("\x00AUTH EXTERNAL ");
    for (digits) |digit| try writer.print("{x:0>2}", .{digit});
    try writer.writeAll("\r\n");
    return writer.buffered();
}

/// The session bus's socket from DBUS_SESSION_BUS_ADDRESS, or where it usually is in the runtime
/// directory. An abstract one's name starts with a 0 byte.
fn sessionBus(environ: *const std.process.Environ.Map, buffer: []u8) !std.Io.net.UnixAddress {
    if (environ.get("DBUS_SESSION_BUS_ADDRESS")) |addresses| {
        var each = std.mem.splitScalar(u8, addresses, ';');
        while (each.next()) |address| {
            const options = std.mem.cutPrefix(u8, address, "unix:") orelse continue;
            var keys = std.mem.splitScalar(u8, options, ',');
            while (keys.next()) |pair| {
                if (std.mem.cutPrefix(u8, pair, "path=")) |path| return .init(try copy(buffer, "", path));
                if (std.mem.cutPrefix(u8, pair, "abstract=")) |name| return .init(try copy(buffer, "\x00", name));
            }
        }
    }
    const runtime = environ.get("XDG_RUNTIME_DIR") orelse return error.NoSessionBus;
    return .init(try std.fmt.bufPrint(buffer, "{s}/bus", .{runtime}));
}

fn copy(buffer: []u8, prefix: []const u8, text: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buffer, "{s}{s}", .{ prefix, text });
}

const HeaderField = enum(u8) {
    path = 1,
    interface = 2,
    member = 3,
    error_name = 4,
    reply_serial = 5,
    destination = 6,
    sender = 7,
    signature = 8,
    _,
};

/// A method call in `buffer`, little-endian, with string arguments
fn methodCall(buffer: []u8, serial: u32, destination: []const u8, path: []const u8, interface: []const u8, member: []const u8, args: []const []const u8) ![]const u8 {
    var body: Marshal = .{ .bytes = buffer[buffer.len / 2 ..] };
    for (args) |arg| try body.string(arg);
    var signature_buffer: [16]u8 = undefined;
    if (args.len > signature_buffer.len) return error.TooManyArguments;
    const signature = signature_buffer[0..args.len];
    @memset(signature, 's');

    var message: Marshal = .{ .bytes = buffer[0 .. buffer.len / 2] };
    try message.byte('l');
    try message.byte(@backingInt(MessageType.method_call));
    try message.byte(0);
    try message.byte(1);
    try message.uint32(@intCast(body.len));
    try message.uint32(serial);
    // the fields' length, filled in once they're there
    try message.uint32(0);
    const fields_start = message.len;
    try message.field(.path, "o", path);
    try message.field(.interface, "s", interface);
    try message.field(.member, "s", member);
    try message.field(.destination, "s", destination);
    if (args.len > 0) try message.field(.signature, "g", signature);
    std.mem.writeInt(u32, message.bytes[12..16], @intCast(message.len - fields_start), .little);
    try message.pad(8);

    if (message.bytes.len - message.len < body.len) return error.NoSpaceLeft;
    @memcpy(message.bytes[message.len..][0..body.len], body.bytes[0..body.len]);
    return message.bytes[0 .. message.len + body.len];
}

/// Writes D-Bus's values, each lined up as the spec has it, from the start of the bytes
const Marshal = struct {
    bytes: []u8,
    len: usize = 0,

    fn byte(self: *Marshal, value: u8) !void {
        if (self.len == self.bytes.len) return error.NoSpaceLeft;
        self.bytes[self.len] = value;
        self.len += 1;
    }

    fn pad(self: *Marshal, alignment: usize) !void {
        while (self.len % alignment != 0) try self.byte(0);
    }

    fn uint32(self: *Marshal, value: u32) !void {
        try self.pad(4);
        if (self.bytes.len - self.len < 4) return error.NoSpaceLeft;
        std.mem.writeInt(u32, self.bytes[self.len..][0..4], value, .little);
        self.len += 4;
    }

    fn string(self: *Marshal, value: []const u8) !void {
        try self.uint32(@intCast(value.len));
        try self.raw(value);
        try self.byte(0);
    }

    fn signature(self: *Marshal, value: []const u8) !void {
        try self.byte(@intCast(value.len));
        try self.raw(value);
        try self.byte(0);
    }

    fn raw(self: *Marshal, value: []const u8) !void {
        if (self.bytes.len - self.len < value.len) return error.NoSpaceLeft;
        @memcpy(self.bytes[self.len..][0..value.len], value);
        self.len += value.len;
    }

    /// A header field: its code, and its value in a variant
    fn field(self: *Marshal, code: HeaderField, comptime kind: []const u8, value: []const u8) !void {
        try self.pad(8);
        try self.byte(@backingInt(code));
        try self.signature(kind);
        if (comptime std.mem.eql(u8, kind, "g")) try self.signature(value) else try self.string(value);
    }
};

/// The first whole message in `bytes` and how long it is, or null until all of it's there
fn parse(bytes: []const u8) !?struct { message: Message, len: usize } {
    if (bytes.len < 16) return null;
    const endian: std.builtin.Endian = switch (bytes[0]) {
        'l' => .little,
        'B' => .big,
        else => return error.BadMessage,
    };
    const body_len = std.mem.readInt(u32, bytes[4..8], endian);
    const fields_len = std.mem.readInt(u32, bytes[12..16], endian);
    const body_start = std.mem.alignForward(usize, 16 + @as(usize, fields_len), 8);
    const len = body_start + @as(usize, body_len);
    if (bytes.len < len) return null;

    var message: Message = .{
        .type = @fromBackingInt(@intCast(bytes[1])),
        .body = bytes[body_start..len],
        .endian = endian,
    };
    // the fields are a(yv), each one lined up on 8 from the start of the message
    var fields: Body = .{ .bytes = bytes[0 .. 16 + fields_len], .endian = endian, .at = 16 };
    while (true) {
        fields.alignTo(8) catch break;
        if (fields.at >= fields.bytes.len) break;
        const code: HeaderField = @fromBackingInt(@intCast(fields.bytes[fields.at]));
        fields.at += 1;
        const kind = try fields.signature();
        if (kind.len != 1) return error.BadMessage;
        switch (kind[0]) {
            's', 'o' => {
                const value = try fields.string();
                switch (code) {
                    .path => message.path = value,
                    .interface => message.interface = value,
                    .member => message.member = value,
                    .error_name => message.error_name = value,
                    else => {},
                }
            },
            'g' => {
                const value = try fields.signature();
                if (code == .signature) message.signature = value;
            },
            'u' => {
                const value = try fields.uint32();
                if (code == .reply_serial) message.reply_serial = value;
            },
            else => return error.BadMessage,
        }
    }
    return .{ .message = message, .len = len };
}

test "a method call is laid out the way the spec has it" {
    var buffer: [512]u8 = undefined;
    const bytes = try methodCall(&buffer, 7, "org.example.Dest", "/org/example", "org.example.Iface", "Method", &.{ "ab", "c" });
    // little-endian, a method call, version 1, a body of "ab" and "c" as strings, serial 7
    try std.testing.expectEqualSlices(u8, &.{ 'l', 1, 0, 1 }, bytes[0..4]);
    try std.testing.expectEqual(@as(u32, 4 + 3 + 1 + 4 + 2), std.mem.readInt(u32, bytes[4..8], .little));
    try std.testing.expectEqual(@as(u32, 7), std.mem.readInt(u32, bytes[8..12], .little));
    // the path's field first, lined up on 8 from the start
    try std.testing.expectEqualSlices(u8, &.{ 1, 1, 'o', 0 }, bytes[16..20]);
    try std.testing.expectEqual(@as(u32, "/org/example".len), std.mem.readInt(u32, bytes[20..24], .little));
    // the body starts on 8
    const body = bytes[bytes.len - 14 ..];
    try std.testing.expectEqual(@as(usize, 0), (bytes.len - 14) % 8);
    try std.testing.expectEqualSlices(u8, &.{ 2, 0, 0, 0, 'a', 'b', 0, 0, 1, 0, 0, 0, 'c', 0 }, body);
}

test "a message reads back as it was written" {
    var buffer: [512]u8 = undefined;
    const bytes = try methodCall(&buffer, 3, "org.example.Dest", "/org/example", "org.example.Iface", "Method", &.{"arg"});
    const parsed = (try parse(bytes)).?;
    try std.testing.expectEqual(bytes.len, parsed.len);
    try std.testing.expectEqual(MessageType.method_call, parsed.message.type);
    try std.testing.expectEqualStrings("/org/example", parsed.message.path.?);
    try std.testing.expectEqualStrings("org.example.Iface", parsed.message.interface.?);
    try std.testing.expectEqualStrings("Method", parsed.message.member.?);
    try std.testing.expectEqualStrings("s", parsed.message.signature);
    var body = parsed.message.reader();
    try std.testing.expectEqualStrings("arg", try body.string());
}

test "a message isn't read until all of it's there" {
    var buffer: [512]u8 = undefined;
    const bytes = try methodCall(&buffer, 3, "org.example.Dest", "/org/example", "org.example.Iface", "Method", &.{"arg"});
    try std.testing.expectEqual(null, try parse(bytes[0 .. bytes.len - 1]));
    try std.testing.expectEqual(null, try parse(bytes[0..10]));
}

test "a uint32 is read through the variants it's wrapped in" {
    // v holding v holding u 2, as the portal's old Read answers
    const bytes = [_]u8{ 1, 'v', 0, 1, 'u', 0, 0, 0, 2, 0, 0, 0 };
    var body: Body = .{ .bytes = &bytes, .endian = .little };
    try std.testing.expectEqual(@as(u32, 2), try body.variantUint32());

    const wrong = [_]u8{ 1, 's', 0 };
    var other: Body = .{ .bytes = &wrong, .endian = .little };
    try std.testing.expectError(error.UnexpectedType, other.variantUint32());
}

test "the session bus is found from its address, or in the runtime directory" {
    var environ: std.process.Environ.Map = .init(std.testing.allocator);
    defer environ.deinit();
    var buffer: [std.Io.net.UnixAddress.max_len]u8 = undefined;

    try environ.put("DBUS_SESSION_BUS_ADDRESS", "tcp:host=x;unix:path=/run/user/1000/bus,guid=abc");
    try std.testing.expectEqualStrings("/run/user/1000/bus", (try sessionBus(&environ, &buffer)).path);

    try environ.put("DBUS_SESSION_BUS_ADDRESS", "unix:abstract=/tmp/dbus-x,guid=abc");
    try std.testing.expectEqualStrings("\x00/tmp/dbus-x", (try sessionBus(&environ, &buffer)).path);

    _ = environ.swapRemove("DBUS_SESSION_BUS_ADDRESS");
    try environ.put("XDG_RUNTIME_DIR", "/run/user/1000");
    try std.testing.expectEqualStrings("/run/user/1000/bus", (try sessionBus(&environ, &buffer)).path);
}

test "the uid's sent as hex digits of its decimal" {
    var buffer: [64]u8 = undefined;
    try std.testing.expectEqualStrings("\x00AUTH EXTERNAL 31303030\r\n", try authLine(&buffer, 1000));
}
