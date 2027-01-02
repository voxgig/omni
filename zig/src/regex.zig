//! The pattern subset: its gate, and the engine that matches a pattern
//! inside it.
//!
//! A source and a text are read by UTF-16 unit, as a RegExp with no flag
//! reads them. DOCS.md gives the grammar.

const std = @import("std");

const Allocator = std.mem.Allocator;

const MAXCOUNT: usize = 1000;
const MAXDEPTH: usize = 50;

const Range = struct { u16, u16 };

const DIGIT = [_]Range{.{ 0x30, 0x39 }};
const WORD = [_]Range{ .{ 0x30, 0x39 }, .{ 0x41, 0x5a }, .{ 0x5f, 0x5f }, .{ 0x61, 0x7a } };
const SPACE = [_]Range{
    .{ 0x09, 0x0d },     .{ 0x20, 0x20 },     .{ 0xa0, 0xa0 },     .{ 0x1680, 0x1680 },
    .{ 0x2000, 0x200a }, .{ 0x2028, 0x2029 }, .{ 0x202f, 0x202f }, .{ 0x205f, 0x205f },
    .{ 0x3000, 0x3000 }, .{ 0xfeff, 0xfeff },
};
const LINEEND = [_]Range{ .{ 0x0a, 0x0a }, .{ 0x0d, 0x0d }, .{ 0x2028, 0x2029 } };

const SYNTAX = "^$\\.*+?()[]{}|/";

const NOCOUNT = "a { that opens no count (write \\{)";
const PASTCOUNT = std.fmt.comptimePrint("a count past {d}", .{MAXCOUNT});
const PASTDEPTH = std.fmt.comptimePrint("groups nested past {d}", .{MAXDEPTH});
const PASTPRODUCT = std.fmt.comptimePrint("counts that multiply past {d}", .{MAXCOUNT});

fn ishigh(unit: u16) bool {
    return 0xd800 <= unit and unit <= 0xdbff;
}

fn islow(unit: u16) bool {
    return 0xdc00 <= unit and unit <= 0xdfff;
}

fn among(unit: u16, letters: []const u8) bool {
    for (letters) |letter| {
        if (letter == unit) return true;
    }
    return false;
}

fn inranges(ranges: []const Range, unit: u16) bool {
    for (ranges) |range| {
        if (range[0] <= unit and unit <= range[1]) return true;
    }
    return false;
}

fn setof(name: u16) []const Range {
    return switch (name) {
        'd', 'D' => &DIGIT,
        'w', 'W' => &WORD,
        else => &SPACE,
    };
}

// A text held as bytes, read by UTF-16 unit under the WHATWG decoder's rule:
// an ill-formed run is one U+FFFD, and the byte that ended it is read again.
fn units(alloc: Allocator, text: []const u8) error{OutOfMemory}![]const u16 {
    var out: std.ArrayList(u16) = .empty;
    try out.ensureTotalCapacity(alloc, text.len);
    var at: usize = 0;

    while (at < text.len) {
        const lead = text[at];
        at += 1;
        var low: u8 = 0x80;
        var high: u8 = 0xbf;
        var point: u32 = 0;
        var more: usize = 0;

        switch (lead) {
            0x00...0x7f => {
                try out.append(alloc, lead);
                continue;
            },
            0xc2...0xdf => {
                more = 1;
                point = lead & 0x1f;
            },
            0xe0...0xef => {
                more = 2;
                point = lead & 0x0f;
                if (0xe0 == lead) low = 0xa0;
                if (0xed == lead) high = 0x9f;
            },
            0xf0...0xf4 => {
                more = 3;
                point = lead & 0x07;
                if (0xf0 == lead) low = 0x90;
                if (0xf4 == lead) high = 0x8f;
            },
            else => {
                try out.append(alloc, 0xfffd);
                continue;
            },
        }

        while (0 < more and at < text.len) : (more -= 1) {
            const next = text[at];
            if (next < low or high < next) break;
            point = (point << 6) | (next & 0x3f);
            low = 0x80;
            high = 0xbf;
            at += 1;
        }

        if (0 < more) {
            try out.append(alloc, 0xfffd);
        } else if (std.math.cast(u16, point)) |unit| {
            try out.append(alloc, unit);
        } else {
            const past = point -| 0x10000;
            try out.append(alloc, 0xd800 | @as(u16, @truncate(past >> 10)));
            try out.append(alloc, 0xdc00 | @as(u16, @truncate(past & 0x3ff)));
        }
    }

    return out.items;
}

const Class = struct { ranges: []const Range, negated: bool };
const Count = struct { min: usize, max: ?usize };
const Repeat = struct { inner: *const Node, min: usize, max: ?usize };

const Node = union(enum) {
    char: u16,
    class: Class,
    start,
    end,
    boundary: bool,
    group: *const Node,
    seq: []const Node,
    alt: []const Node,
    repeat: Repeat,
};

const Fault = error{ Outside, OutOfMemory };

// The gate. It reads a source into its tree, and for one that is not in the
// subset holds why, and the unit it is outside at.
const Reader = struct {
    alloc: Allocator,
    src: []const u16,
    pos: usize = 0,
    depth: usize = 0,
    what: []const u8 = "",
    at: usize = 0,

    fn out(self: *Reader, what: []const u8, at: usize) error{Outside} {
        self.what = what;
        self.at = at;
        return error.Outside;
    }

    fn unitat(self: *const Reader, index: usize) ?u16 {
        return if (index < self.src.len) self.src[index] else null;
    }

    fn isat(self: *const Reader, index: usize, want: u8) bool {
        return if (self.unitat(index)) |unit| want == unit else false;
    }

    fn is(self: *const Reader, want: u8, offset: usize) bool {
        return self.isat(self.pos +| offset, want);
    }

    fn isany(self: *const Reader, wants: []const u8) bool {
        for (wants) |want| {
            if (self.is(want, 0)) return true;
        }
        return false;
    }

    // The value of `count` hex digits at `index`, read digit by digit.
    fn hexval(self: *const Reader, index: usize, count: usize) ?u16 {
        var val: u16 = 0;
        var step: usize = 0;

        while (step < count) : (step += 1) {
            const unit = self.unitat(index +| step) orelse return null;
            const digit: u16 = switch (unit) {
                '0'...'9' => unit - '0',
                'A'...'F' => unit - 'A' + 10,
                'a'...'f' => unit - 'a' + 10,
                else => return null,
            };
            val = (val << 4) | digit;
        }

        return val;
    }

    // The unit an escape stands for, or null for a set or a boundary, which
    // is left unread.
    fn escaped(self: *Reader, inclass: bool) Fault!?u16 {
        const at = self.pos -| 1;
        const unit = self.unitat(self.pos) orelse return self.out("a backslash at the end", at);

        const control: ?u16 = switch (unit) {
            't' => 0x09,
            'n' => 0x0a,
            'v' => 0x0b,
            'f' => 0x0c,
            'r' => 0x0d,
            else => null,
        };
        if (control) |val| {
            self.pos += 1;
            return val;
        }

        if ('x' == unit) {
            const val = self.hexval(self.pos + 1, 2) orelse
                return self.out("\\x without two hex digits", at);
            self.pos += 3;
            return val;
        }

        if ('u' == unit) {
            const val = self.hexval(self.pos + 1, 4) orelse
                return self.out("\\u without four hex digits", at);
            if (ishigh(val) or islow(val)) {
                return self.out("half of a character past the BMP", at);
            }
            self.pos += 5;
            return val;
        }

        if (among(unit, SYNTAX) or (inclass and '-' == unit)) {
            self.pos += 1;
            return unit;
        }
        if (among(unit, "dDwWsS") or (!inclass and among(unit, "bB"))) {
            return null;
        }
        if (inclass and 'b' == unit) {
            self.pos += 1;
            return 0x08;
        }

        // A character past the BMP is named whole.
        var point: u21 = unit;
        if (self.unitat(self.pos + 1)) |low| {
            if (ishigh(unit) and islow(low)) {
                point = 0x10000 + (@as(u21, unit - 0xd800) << 10) + (low - 0xdc00);
            }
        }
        var named: [4]u8 = undefined;
        const len = std.unicode.utf8Encode(point, &named) catch 0;
        const what = try std.fmt.allocPrint(self.alloc, "the escape \\{s}", .{named[0..len]});
        return self.out(what, at);
    }

    // One member of a class: its unit, or null after adding the ranges of
    // the set it names.
    fn member(self: *Reader, open: usize, ranges: *std.ArrayList(Range)) Fault!?u16 {
        const at = self.pos;
        const unit = self.unitat(at) orelse return self.out("a class that does not end", open);
        if ('[' == unit) {
            return self.out("a [ in a class (write \\[)", at);
        }
        if (ishigh(unit)) {
            return self.out("a character past the BMP in a class", at);
        }
        self.pos += 1;
        if ('\\' != unit) {
            return unit;
        }

        if (try self.escaped(true)) |val| {
            return val;
        }

        const name = self.unitat(self.pos) orelse 's';
        self.pos += 1;
        if (among(name, "dws")) {
            try ranges.appendSlice(self.alloc, setof(name));
            return null;
        }

        // The other letter of the pair names what the set leaves out.
        var gap: ?u16 = 0;
        for (setof(name)) |range| {
            if (gap) |from| {
                if (from < range[0]) try ranges.append(self.alloc, .{ from, range[0] - 1 });
            }
            gap = if (0xffff == range[1]) null else range[1] + 1;
        }
        if (gap) |from| {
            try ranges.append(self.alloc, .{ from, 0xffff });
        }
        return null;
    }

    fn parseclass(self: *Reader) Fault!Node {
        const open = self.pos;
        var ranges: std.ArrayList(Range) = .empty;

        self.pos += 1;
        const negated = self.is('^', 0);
        if (negated) {
            self.pos += 1;
        }
        if (self.is(']', 0)) {
            return self.out("a class with no member, or with ] as its first", open);
        }

        var first = true;
        while (!self.is(']', 0)) {
            if (self.src.len <= self.pos) {
                return self.out("a class that does not end", open);
            }
            if (self.is('-', 0)) {
                // A hyphen stands for itself only as the first member or the last.
                if (!first and !self.is(']', 1)) {
                    return self.out(
                        "a hyphen in a class that is neither first, last nor between two characters",
                        self.pos,
                    );
                }
                self.pos += 1;
                try ranges.append(self.alloc, .{ '-', '-' });
                first = false;
                continue;
            }
            first = false;

            const at = self.pos;
            const from = try self.member(open, &ranges);
            if (!self.is('-', 0) or self.is(']', 1)) {
                if (from) |unit| {
                    try ranges.append(self.alloc, .{ unit, unit });
                }
                continue;
            }

            const lo = from orelse return self.out("a range from a class escape", at);
            self.pos += 1;
            if (self.src.len <= self.pos) {
                return self.out("a class that does not end", open);
            }
            if (self.is('-', 0)) {
                return self.out("a range to an unescaped hyphen", self.pos);
            }
            const toat = self.pos;
            const hi = try self.member(open, &ranges) orelse
                return self.out("a range to a class escape", toat);
            if (hi < lo) {
                return self.out("a range out of order", at);
            }
            try ranges.append(self.alloc, .{ lo, hi });
            // What follows a range starts a new member, so a hyphen there
            // would be a third end.
            if (self.is('-', 0) and !self.is(']', 1)) {
                return self.out("a hyphen after a range", self.pos);
            }
        }
        self.pos += 1;

        return .{ .class = .{ .ranges = ranges.items, .negated = negated } };
    }

    // The number at `scan`, read digit by digit and refused past its fourth
    // digit. Null where no digit stands.
    fn number(self: *Reader, scan: *usize, at: usize) error{Outside}!?usize {
        var val: usize = 0;
        var digits: usize = 0;

        while (self.unitat(scan.*)) |unit| : (scan.* += 1) {
            if (unit < '0' or '9' < unit) break;
            digits += 1;
            if (4 < digits) {
                return self.out(PASTCOUNT, at);
            }
            val = val * 10 + (unit - '0');
        }

        return if (0 == digits) null else val;
    }

    fn parsecount(self: *Reader) error{Outside}!Count {
        const at = self.pos;
        var scan = self.pos + 1;

        const min = try self.number(&scan, at) orelse return self.out(NOCOUNT, at);
        var max: ?usize = min;
        if (self.isat(scan, ',')) {
            scan += 1;
            if (self.isat(scan, '}')) {
                max = null;
            } else {
                max = try self.number(&scan, at) orelse return self.out(NOCOUNT, at);
            }
        }
        if (!self.isat(scan, '}')) {
            return self.out(NOCOUNT, at);
        }

        const most = max orelse min;
        if (most < min) {
            return self.out("a count out of order", at);
        }
        if (MAXCOUNT < min or MAXCOUNT < most) {
            return self.out(PASTCOUNT, at);
        }
        self.pos = scan + 1;

        return .{ .min = min, .max = max };
    }

    fn parseatom(self: *Reader) Fault!Node {
        const at = self.pos;
        const unit = self.unitat(at) orelse return .{ .seq = &.{} };

        switch (unit) {
            '(' => {
                self.pos += 1;
                if (self.is('?', 0)) {
                    if (!self.is(':', 1)) {
                        return self.out("a group that opens with (? and is not (?:", at);
                    }
                    self.pos += 2;
                }
                self.depth += 1;
                if (MAXDEPTH < self.depth) {
                    return self.out(PASTDEPTH, at);
                }
                const inner = try self.alloc.create(Node);
                inner.* = try self.parsealt();
                self.depth -= 1;
                if (!self.is(')', 0)) {
                    return self.out("a group that does not close", at);
                }
                self.pos += 1;
                return .{ .group = inner };
            },
            '[' => return self.parseclass(),
            '.' => {
                self.pos += 1;
                return .{ .class = .{ .ranges = &LINEEND, .negated = true } };
            },
            '^' => {
                self.pos += 1;
                return .start;
            },
            '$' => {
                self.pos += 1;
                return .end;
            },
            '\\' => {
                self.pos += 1;
                if (try self.escaped(false)) |val| {
                    return .{ .char = val };
                }
                const name = self.unitat(self.pos) orelse 's';
                self.pos += 1;
                return switch (name) {
                    'b' => .{ .boundary = false },
                    'B' => .{ .boundary = true },
                    else => .{ .class = .{ .ranges = setof(name), .negated = among(name, "DWS") } },
                };
            },
            '*', '+', '?' => return self.out("a quantifier with nothing to repeat", at),
            '{' => return self.out("a { with nothing to repeat (write \\{)", at),
            '}' => return self.out("a } that closes nothing (write it with a backslash)", at),
            ']' => return self.out("a ] that closes nothing (write it with a backslash)", at),
            else => {},
        }

        self.pos += 1;
        if (!ishigh(unit)) {
            return .{ .char = unit };
        }

        // Both units of a character past the BMP, in order. A quantifier here
        // would repeat the second alone.
        const low = self.unitat(self.pos) orelse return .{ .char = unit };
        self.pos += 1;
        if (self.isany("*+?{")) {
            return self.out("a quantifier on a character past the BMP (group it)", self.pos);
        }
        const pair = try self.alloc.alloc(Node, 2);
        pair[0] = .{ .char = unit };
        pair[1] = .{ .char = low };
        return .{ .seq = pair };
    }

    fn parseterm(self: *Reader) Fault!Node {
        const atom = try self.parseatom();
        const at = self.pos;
        var count: Count = .{ .min = 0, .max = null };

        if (self.is('*', 0)) {
            self.pos += 1;
        } else if (self.is('+', 0)) {
            self.pos += 1;
            count.min = 1;
        } else if (self.is('?', 0)) {
            self.pos += 1;
            count.max = 1;
        } else if (self.is('{', 0)) {
            count = try self.parsecount();
        } else {
            return atom;
        }

        switch (atom) {
            .start, .end, .boundary => return self.out("a quantifier on an assertion", at),
            else => {},
        }
        if (self.is('?', 0)) {
            return self.out("a lazy quantifier (the greedy one matches the same texts)", self.pos);
        }
        if (self.isany("*+{")) {
            return self.out("a quantifier on a quantifier", self.pos);
        }

        const inner = try self.alloc.create(Node);
        inner.* = atom;
        return .{ .repeat = .{ .inner = inner, .min = count.min, .max = count.max } };
    }

    fn parseseq(self: *Reader) Fault!Node {
        var nodes: std.ArrayList(Node) = .empty;

        while (self.pos < self.src.len and !self.isany("|)")) {
            try nodes.append(self.alloc, try self.parseterm());
        }

        return .{ .seq = nodes.items };
    }

    fn parsealt(self: *Reader) Fault!Node {
        const first = try self.parseseq();
        if (!self.is('|', 0)) {
            return first;
        }

        var branches: std.ArrayList(Node) = .empty;
        try branches.append(self.alloc, first);
        while (self.is('|', 0)) {
            self.pos += 1;
            try branches.append(self.alloc, try self.parseseq());
        }

        return .{ .alt = branches.items };
    }

    // Counts multiply through nesting, and the product has a ceiling of its own.
    fn weigh(self: *Reader, node: *const Node, room: usize) error{Outside}!void {
        switch (node.*) {
            .repeat => |repeat| {
                const most = repeat.max orelse repeat.min;
                if (room < most) {
                    return self.out(PASTPRODUCT, 0);
                }
                try self.weigh(repeat.inner, if (0 < most) room / most else room);
            },
            .group => |inner| try self.weigh(inner, room),
            .seq, .alt => |kids| for (kids) |*kid| {
                try self.weigh(kid, room);
            },
            else => {},
        }
    }

    fn parse(self: *Reader) Fault!Node {
        if (0 == self.src.len) {
            return self.out("an empty pattern", 0);
        }
        const root = try self.parsealt();
        if (self.pos < self.src.len) {
            return self.out("a ) that closes nothing", self.pos);
        }
        try self.weigh(&root, MAXCOUNT);

        return root;
    }
};

const Read = union(enum) { tree: Node, outside: []const u8 };

// The tree of a source, held by `scratch`, or the sentence that says why the
// source is outside the subset, held by `alloc`.
fn read(scratch: Allocator, alloc: Allocator, source: []const u8) error{OutOfMemory}!Read {
    var reader = Reader{ .alloc = scratch, .src = try units(scratch, source) };

    const root = reader.parse() catch |fault| switch (fault) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Outside => return .{ .outside = try std.fmt.allocPrint(
            alloc,
            "pattern outside the subset: {s} at {d}: /{s}/",
            .{ reader.what, reader.at, source },
        ) },
    };

    return .{ .tree = root };
}

const Step = union(enum) {
    char: u16,
    class: Class,
    split: [2]usize,
    jump: usize,
    start,
    end,
    boundary: bool,
    match,
};

// A pattern as a list of steps.
const Program = struct {
    alloc: Allocator,
    steps: std.ArrayList(Step) = .empty,

    fn emit(self: *Program, step: Step) error{OutOfMemory}!usize {
        try self.steps.append(self.alloc, step);
        return self.steps.items.len - 1;
    }

    fn split(self: *Program) error{OutOfMemory}!usize {
        return self.emit(.{ .split = .{ self.steps.items.len + 1, 0 } });
    }

    // Point the way out of a split, or a jump, at the next step to be written.
    fn land(self: *Program, at: usize) void {
        const next = self.steps.items.len;
        if (next <= at) return;
        switch (self.steps.items[at]) {
            .split => |*ways| ways[1] = next,
            .jump => |*to| to.* = next,
            else => {},
        }
    }

    // The tree as steps. A count is written out: its least turns in a row,
    // then each further turn behind a split, or one loop where it has no
    // upper end.
    fn build(self: *Program, node: *const Node) error{OutOfMemory}!void {
        switch (node.*) {
            .char => |unit| _ = try self.emit(.{ .char = unit }),
            .class => |class| _ = try self.emit(.{ .class = class }),
            .start => _ = try self.emit(.start),
            .end => _ = try self.emit(.end),
            .boundary => |negated| _ = try self.emit(.{ .boundary = negated }),
            .group => |inner| try self.build(inner),
            .seq => |kids| for (kids) |*kid| {
                try self.build(kid);
            },
            .alt => |branches| {
                // Each branch but the last is behind a split, and ends in a
                // jump past the rest.
                var jumps: std.ArrayList(usize) = .empty;
                for (branches, 0..) |*branch, index| {
                    if (index + 1 == branches.len) {
                        try self.build(branch);
                        break;
                    }
                    const fork = try self.split();
                    try self.build(branch);
                    try jumps.append(self.alloc, try self.emit(.{ .jump = 0 }));
                    self.land(fork);
                }
                for (jumps.items) |jump| {
                    self.land(jump);
                }
            },
            .repeat => |repeat| {
                var turn: usize = 0;
                while (turn < repeat.min) : (turn += 1) {
                    try self.build(repeat.inner);
                }

                const max = repeat.max orelse {
                    const fork = try self.split();
                    try self.build(repeat.inner);
                    _ = try self.emit(.{ .jump = fork });
                    self.land(fork);
                    return;
                };

                var forks: std.ArrayList(usize) = .empty;
                while (turn < max) : (turn += 1) {
                    try forks.append(self.alloc, try self.split());
                    try self.build(repeat.inner);
                }
                for (forks.items) |fork| {
                    self.land(fork);
                }
            },
        }
    }

    // Is the pattern found anywhere in the text? The text is read once from
    // left to right, holding the steps that are alive.
    fn run(self: *const Program, text: []const u16) error{OutOfMemory}!bool {
        const steps = self.steps.items;
        const mark = try self.alloc.alloc(usize, steps.len);
        @memset(mark, std.math.maxInt(usize));

        var pass = Pass{ .alloc = self.alloc, .steps = steps, .text = text, .mark = mark };
        var live: std.ArrayList(usize) = .empty;
        var next: std.ArrayList(usize) = .empty;
        try pass.stack.ensureTotalCapacity(self.alloc, 2 * steps.len + 2);
        try live.ensureTotalCapacity(self.alloc, steps.len);
        try next.ensureTotalCapacity(self.alloc, steps.len);

        var pos: usize = 0;
        while (true) : (pos += 1) {
            if (try pass.add(&live, 0, pos)) {
                return true;
            }
            if (text.len <= pos) {
                return false;
            }

            // A step added for the next position is marked with it, so one
            // mark serves both lists.
            const unit = text[pos];
            next.clearRetainingCapacity();
            for (live.items) |pc| {
                const takes = switch (steps[pc]) {
                    .char => |want| want == unit,
                    .class => |class| inranges(class.ranges, unit) != class.negated,
                    else => false,
                };
                if (takes and try pass.add(&next, pc + 1, pos + 1)) {
                    return true;
                }
            }
            std.mem.swap(std.ArrayList(usize), &live, &next);
        }
    }
};

// One pass over a text: the steps alive at a position, each visited once.
const Pass = struct {
    alloc: Allocator,
    steps: []const Step,
    text: []const u16,
    mark: []usize,
    stack: std.ArrayList(usize) = .empty,

    fn isword(self: *const Pass, at: usize) bool {
        return at < self.text.len and inranges(&WORD, self.text[at]);
    }

    // Add a step at a position, following the steps that take no unit. True
    // when the pattern is found.
    fn add(self: *Pass, list: *std.ArrayList(usize), first: usize, pos: usize) error{OutOfMemory}!bool {
        self.stack.clearRetainingCapacity();
        try self.stack.append(self.alloc, first);

        while (self.stack.pop()) |pc| {
            if (self.steps.len <= pc or pos == self.mark[pc]) continue;
            self.mark[pc] = pos;

            switch (self.steps[pc]) {
                .jump => |to| try self.stack.append(self.alloc, to),
                .split => |ways| {
                    try self.stack.append(self.alloc, ways[1]);
                    try self.stack.append(self.alloc, ways[0]);
                },
                .start => if (0 == pos) try self.stack.append(self.alloc, pc + 1),
                .end => if (self.text.len == pos) try self.stack.append(self.alloc, pc + 1),
                .boundary => |negated| {
                    const before = 0 < pos and self.isword(pos - 1);
                    if ((before != self.isword(pos)) != negated) {
                        try self.stack.append(self.alloc, pc + 1);
                    }
                },
                .match => return true,
                .char, .class => try list.append(self.alloc, pc),
            }
        }

        return false;
    }
};

/// Null when `source` is in the pattern subset, otherwise one sentence that
/// says why not. The sentence is the caller's, from `alloc`.
pub fn checkpattern(alloc: Allocator, source: []const u8) error{OutOfMemory}!?[]const u8 {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();

    return switch (try read(arena.allocator(), alloc, source)) {
        .tree => null,
        .outside => |said| said,
    };
}

/// What a pattern says of a text: found or not, or the sentence that says
/// why its source is outside the subset.
pub const Answer = union(enum) { found: bool, outside: []const u8 };

pub fn match(alloc: Allocator, source: []const u8, text: []const u8) error{OutOfMemory}!Answer {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const scratch = arena.allocator();

    const root = switch (try read(scratch, alloc, source)) {
        .tree => |root| root,
        .outside => |said| return .{ .outside = said },
    };

    var program = Program{ .alloc = scratch };
    try program.build(&root);
    _ = try program.emit(.match);

    return .{ .found = try program.run(try units(scratch, text)) };
}

/// Is the pattern found anywhere in the text? No for a source outside the
/// subset.
pub fn find(alloc: Allocator, pattern: []const u8, text: []const u8) bool {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();

    const answer = match(arena.allocator(), pattern, text) catch return false;
    return switch (answer) {
        .found => |hit| hit,
        .outside => false,
    };
}
