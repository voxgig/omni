//! RUN: make test
//! RUN-SOME: ./build/omnitest basic
//!
//! The Fibonacci conformance suite: every omni port runs this same set of
//! groups, from the same spec/fib.json, against the same fib library.
//!
//! No third-party test framework: a failing omni check returns a message,
//! which this harness reports. `zig test` can do the same.

const std = @import("std");
const omni = @import("omni");
const fib = @import("fib.zig");

const Json = omni.Json;

var ALLOC: std.mem.Allocator = undefined;
var ONLY: ?[]const u8 = null;
var PASSCOUNT: usize = 0;
var FAILCOUNT: usize = 0;

// Find the shared spec directory by walking up from the working directory.
fn specfile(alloc: std.mem.Allocator, io: std.Io, name: []const u8) ![]const u8 {
    var dir: []const u8 = ".";

    var step: usize = 0;
    while (step < 8) : (step += 1) {
        const cand = try std.fmt.allocPrint(alloc, "{s}/spec/{s}", .{ dir, name });
        const file = std.Io.Dir.cwd().openFile(io, cand, .{}) catch {
            dir = try std.fmt.allocPrint(alloc, "{s}/..", .{dir});
            continue;
        };
        file.close(io);
        return cand;
    }

    return error.SpecNotFound;
}

// ---- subjects --------------------------------------------------------

const ShiftData = struct { shift: f64 };

fn callFib(self: *const omni.Subject, args: []const Json) omni.SubjectResult {
    var val: omni.Maybe = if (0 < args.len) args[0] else null;

    if (self.data) |raw| {
        const data: *const ShiftData = @ptrCast(@alignCast(raw));
        if (omni.asnum(val)) |num| {
            val = omni.jnum(num + data.shift);
        }
    }

    const result = fib.fib(ALLOC, val) catch return .{ .err = "omni: out of memory" };
    return switch (result) {
        .ok => |value| .{ .ok = value },
        .err => |message| .{ .err = message },
    };
}

fn callFibSeq(_: *const omni.Subject, args: []const Json) omni.SubjectResult {
    const result = fib.fibseq(ALLOC, if (0 < args.len) args[0] else null) catch
        return .{ .err = "omni: out of memory" };
    return switch (result) {
        .ok => |value| .{ .ok = value },
        .err => |message| .{ .err = message },
    };
}

fn callFibRange(_: *const omni.Subject, args: []const Json) omni.SubjectResult {
    const result = fib.fibrange(
        ALLOC,
        if (0 < args.len) args[0] else null,
        if (1 < args.len) args[1] else null,
    ) catch return .{ .err = "omni: out of memory" };
    return switch (result) {
        .ok => |value| .{ .ok = value },
        .err => |message| .{ .err = message },
    };
}

fn callFibInfo(_: *const omni.Subject, args: []const Json) omni.SubjectResult {
    const result = fib.fibinfo(ALLOC, if (0 < args.len) args[0] else null) catch
        return .{ .err = "omni: out of memory" };
    return switch (result) {
        .ok => |value| .{ .ok = value },
        .err => |message| .{ .err = message },
    };
}

const FIB = omni.Subject{ .call = callFib };
const FIBSEQ = omni.Subject{ .call = callFibSeq };
const FIBRANGE = omni.Subject{ .call = callFibRange };
const FIBINFO = omni.Subject{ .call = callFibInfo };

// The context-group subject: reports what the runner delivered - the
// contextify mark and the attached client - as plain data, so the spec
// can pin both with an ordinary `out` comparison.
fn callFibCtx(_: *const omni.Subject, args: []const Json) omni.SubjectResult {
    const ctx: omni.Maybe = if (0 < args.len) args[0] else null;
    const n = omni.jget(ctx, "n");

    const result = fib.fib(ALLOC, n) catch return .{ .err = "omni: out of memory" };
    const val = switch (result) {
        .ok => |value| value,
        .err => |message| return .{ .err = message },
    };

    const out = omni.jmap(ALLOC, &.{
        .{ "n", n orelse Json{ .null = {} } },
        .{ "val", val },
        .{ "mark", omni.jget(ctx, "mark") orelse Json{ .null = {} } },
        .{ "hasclient", omni.jbool(!omni.isnone(omni.jget(ctx, "client"))) },
    }) catch return .{ .err = "omni: out of memory" };

    return .{ .ok = out };
}

const FIBCTX = omni.Subject{ .call = callFibCtx };

// Returns the UNDEFMARK string as ordinary data. The __UNDEF__ sentinel
// asserts a key is absent, so it must reject this - otherwise two mutually
// exclusive states (absent, and present-with-that-text) pass one check.
fn callFibUndefLit(_: *const omni.Subject, _: []const Json) omni.SubjectResult {
    const out = omni.jmap(ALLOC, &.{
        .{ "a", omni.jstr(omni.UNDEFMARK) },
    }) catch return .{ .err = "omni: out of memory" };

    return .{ .ok = out };
}

const FIBUNDEFLIT = omni.Subject{ .call = callFibUndefLit };

// The pattern pins reach matchval and checkpattern through these subjects,
// which count their calls so that the suite can tell a skipped entry.
var PATTERNCALLS: usize = 0;

fn callMatchval(_: *const omni.Subject, args: []const Json) omni.SubjectResult {
    PATTERNCALLS += 1;

    if (2 != args.len) {
        return .{ .err = "matchval: not a want and a value" };
    }
    const hit = omni.matchval(ALLOC, args[0], args[1]) catch return .{ .err = "omni: out of memory" };
    return .{ .ok = omni.jbool(hit) };
}

fn callCheckpattern(_: *const omni.Subject, args: []const Json) omni.SubjectResult {
    PATTERNCALLS += 1;

    const source = omni.asstr(if (1 == args.len) args[0] else null) orelse
        return .{ .err = "checkpattern: not a source" };
    const said = omni.checkpattern(ALLOC, source) catch return .{ .err = "omni: out of memory" };
    return .{ .ok = omni.jstr(said orelse "") };
}

const MATCHVAL = omni.Subject{ .call = callMatchval };
const CHECKPATTERN = omni.Subject{ .call = callCheckpattern };

// ---- provider --------------------------------------------------------

// The provider hosts the system under test. `shift` offsets the Fibonacci
// index, so that a client-specific subject is observably different.
fn providerSubject(self: *const omni.Provider, name: []const u8) ?*const omni.Subject {
    if (std.mem.eql(u8, "fib", name)) {
        const subject = ALLOC.create(omni.Subject) catch return null;
        subject.* = .{ .call = callFib, .data = self.data };
        return subject;
    }
    if (std.mem.eql(u8, "fibseq", name)) return &FIBSEQ;
    if (std.mem.eql(u8, "fibrange", name)) return &FIBRANGE;
    if (std.mem.eql(u8, "fibinfo", name)) return &FIBINFO;
    if (std.mem.eql(u8, "matchval", name)) return &MATCHVAL;
    if (std.mem.eql(u8, "checkpattern", name)) return &CHECKPATTERN;
    return null;
}

fn providerClient(_: *const omni.Provider, options: omni.Maybe) *const omni.Provider {
    const shift = omni.asnum(omni.jget(options, "shift")) orelse 0;
    return fibprovider(shift);
}

// Marks the ctx map, so the context group can prove this hook ran.
fn providerContextify(_: *const omni.Provider, val: Json) Json {
    if (.object != val) return val;

    var out: std.json.ObjectMap = .{};
    var it = val.object.iterator();
    while (it.next()) |field| {
        out.put(ALLOC, field.key_ptr.*, field.value_ptr.*) catch unreachable;
    }
    out.put(ALLOC, "mark", omni.jstr("CTX")) catch unreachable;

    return .{ .object = out };
}

/// Derive fib's error code from its message.
fn fiberrcode(message: []const u8) []const u8 {
    if (null != std.mem.indexOf(u8, message, "negative index")) return "fib_negative";
    if (null != std.mem.indexOf(u8, message, "non-integer")) return "fib_noninteger";
    if (null != std.mem.indexOf(u8, message, "not a number")) return "fib_notanumber";
    return "fib_unknown";
}

fn providerErrify(
    self: *const omni.Provider,
    alloc: std.mem.Allocator,
    message: []const u8,
) anyerror!omni.Json {
    _ = self;
    return omni.jmap(alloc, &.{
        .{ "name", omni.jstr("Error") },
        .{ "message", omni.jstr(message) },
        .{ "code", omni.jstr(fiberrcode(message)) },
    });
}

/// The same provider, plus the errify hook: fib's errors gain a CODE.
///
/// A SECOND runner rather than a hook on `fibprovider`, so that the
/// `error` group keeps exercising the DEFAULT errify.
fn fibcodedprovider() *const omni.Provider {
    const provider = ALLOC.create(omni.Provider) catch unreachable;
    provider.* = .{
        .subject = providerSubject,
        .client = providerClient,
        .contextify = providerContextify,
        .errify = providerErrify,
        .data = null,
    };
    return provider;
}

fn fibprovider(shift: f64) *const omni.Provider {
    const data = ALLOC.create(ShiftData) catch unreachable;
    data.* = .{ .shift = shift };

    const provider = ALLOC.create(omni.Provider) catch unreachable;
    provider.* = .{
        .subject = providerSubject,
        .client = providerClient,
        .contextify = providerContextify,
        .data = if (0 == shift) null else data,
    };

    return provider;
}

// ---- harness ---------------------------------------------------------

fn report(name: []const u8, failure: ?[]const u8) void {
    if (failure) |message| {
        FAILCOUNT += 1;
        std.debug.print("FAIL - {s}\n{s}\n", .{ name, message });
    } else {
        PASSCOUNT += 1;
        std.debug.print("ok   - {s}\n", .{name});
    }
}

fn wanted(name: []const u8) bool {
    const only = ONLY orelse return true;
    return std.mem.eql(u8, only, name);
}

fn rungroup(pack: *const omni.RunPack, name: []const u8, subject: *const omni.Subject, flags: omni.Flags) !void {
    if (!wanted(name)) {
        return;
    }
    report(name, try pack.runsetflags(pack.set(name), flags, subject));
}

// An args-subject: it hands back the arguments it was given, so a consumer
// that converts into its own value model can show the runner what it did with
// them. This one rewrites the argument to prove the runner reads the RETURNED
// list rather than the one it passed in - `match.args` is the assertion that
// depends on it.
const ARGSMARK = "argsmark";

fn fibargs(_: *const omni.SubjectArgs, args: []const omni.Json) omni.SubjectArgsResult {
    const value = switch (FIB.call(&FIB, args)) {
        .ok => |found| found,
        .err => |message| return .{ .err = message },
    };

    const back = ALLOC.alloc(omni.Json, args.len) catch return .{ .err = "out of memory" };
    for (args, 0..) |_, at| {
        back[at] = omni.jstr(ARGSMARK);
    }

    return .{ .ok = .{ .args = back, .res = value } };
}

const FIBARGS = omni.SubjectArgs{ .call = fibargs };

// `runsetflagsargs` runs the same entries the plain subject does, and the
// arguments the subject hands back are the ones `match.args` sees.
fn checkargssubject() !void {
    const label = "an args-subject replaces what match.args sees";
    if (!wanted(label)) {
        return;
    }

    const spec = try omni.jmap(ALLOC, &.{
        .{ "fib", try omni.jmap(ALLOC, &.{
            .{ "g", try omni.jmap(ALLOC, &.{
                .{ "set", try omni.jlist(ALLOC, &.{
                    try omni.jmap(ALLOC, &.{
                        .{ "in", omni.jnum(6) },
                        .{ "out", omni.jnum(8) },
                        .{ "match", try omni.jmap(ALLOC, &.{
                            .{ "args", try omni.jlist(ALLOC, &.{omni.jstr(ARGSMARK)}) },
                        }) },
                    }),
                }) },
            }) },
        }) },
    });

    const runner = try omni.makeRunnerSpec(ALLOC, spec, &omni.Provider{});
    const pack = try runner.runner("fib", null);
    report(label, try pack.runsetflagsargs(pack.set("g"), .{}, &FIBARGS));
}

// The runner must fail when the subject is wrong - otherwise a green suite
// means nothing.
fn badspec(alloc: std.mem.Allocator) !Json {
    return omni.jmap(alloc, &.{
        .{
            "fib",
            try omni.jmap(alloc, &.{
                .{ "wrongout", try omni.jmap(alloc, &.{
                    .{ "set", try omni.jlist(alloc, &.{
                        try omni.jmap(alloc, &.{
                            .{ "in", omni.jnum(5) },
                            .{ "out", omni.jnum(5) },
                        }),
                        try omni.jmap(alloc, &.{
                            .{ "in", omni.jnum(6) },
                            .{ "out", omni.jnum(999) },
                        }),
                    }) },
                }) },
                .{ "wrongerr", try omni.jmap(alloc, &.{
                    .{ "set", try omni.jlist(alloc, &.{
                        try omni.jmap(alloc, &.{
                            .{ "in", omni.jnum(1) },
                            .{ "err", omni.jstr("never happens") },
                        }),
                    }) },
                }) },
                .{ "wrongmatch", try omni.jmap(alloc, &.{
                    .{ "set", try omni.jlist(alloc, &.{
                        try omni.jmap(alloc, &.{
                            .{ "in", omni.jnum(6) },
                            .{ "match", try omni.jmap(alloc, &.{.{ "out", omni.jnum(999) }}) },
                        }),
                    }) },
                }) },
                .{ "missing", try omni.jmap(alloc, &.{
                    .{ "set", try omni.jlist(alloc, &.{
                        try omni.jmap(alloc, &.{
                            .{ "in", omni.jnum(6) },
                            .{ "match", try omni.jmap(alloc, &.{
                                .{ "out", try omni.jmap(alloc, &.{
                                    .{ "nope", omni.jstr("__EXISTS__") },
                                }) },
                            }) },
                        }),
                    }) },
                }) },
                // A concrete match leaf against a missing key must fail, not
                // substring-match the text "undefined".
                .{ "matchabsent", try omni.jmap(alloc, &.{
                    .{ "set", try omni.jlist(alloc, &.{
                        try omni.jmap(alloc, &.{
                            .{ "in", omni.jnum(6) },
                            .{ "match", try omni.jmap(alloc, &.{
                                .{ "out", try omni.jmap(alloc, &.{
                                    .{ "nope", omni.jstr("fine") },
                                }) },
                            }) },
                        }),
                    }) },
                }) },
                // __UNDEF__ (absent) must not be satisfied by a present null.
                .{ "undefonnull", try omni.jmap(alloc, &.{
                    .{ "set", try omni.jlist(alloc, &.{
                        try omni.jmap(alloc, &.{
                            .{ "in", omni.jnum(0) },
                            .{ "match", try omni.jmap(alloc, &.{
                                .{ "out", try omni.jmap(alloc, &.{
                                    .{ "prev", omni.jstr("__UNDEF__") },
                                }) },
                            }) },
                        }),
                    }) },
                }) },
                // __UNDEF__ (absent) must not be satisfied by a subject that
                // returns the literal string "__UNDEF__" as ordinary data.
                .{ "wrongundef", try omni.jmap(alloc, &.{
                    .{ "set", try omni.jlist(alloc, &.{
                        try omni.jmap(alloc, &.{
                            .{ "in", omni.jnum(1) },
                            .{ "match", try omni.jmap(alloc, &.{
                                .{ "out", try omni.jmap(alloc, &.{
                                    .{ "a", omni.jstr("__UNDEF__") },
                                }) },
                            }) },
                        }),
                    }) },
                }) },
                // __NULL__ (present null) must not be satisfied by an absent key.
                .{ "nullonabsent", try omni.jmap(alloc, &.{
                    .{ "set", try omni.jlist(alloc, &.{
                        try omni.jmap(alloc, &.{
                            .{ "in", omni.jnum(6) },
                            .{ "match", try omni.jmap(alloc, &.{
                                .{ "out", try omni.jmap(alloc, &.{
                                    .{ "nope", omni.jstr("__NULL__") },
                                }) },
                            }) },
                        }),
                    }) },
                }) },
                // An empty-string leaf matches only an empty string, not "anything".
                .{ "emptystr", try omni.jmap(alloc, &.{
                    .{ "set", try omni.jlist(alloc, &.{
                        try omni.jmap(alloc, &.{
                            .{ "in", omni.jnum(6) },
                            .{ "match", try omni.jmap(alloc, &.{
                                .{ "out", try omni.jmap(alloc, &.{
                                    .{ "label", omni.jstr("") },
                                }) },
                            }) },
                        }),
                    }) },
                }) },
            }),
        },
    });
}

fn expectfail(label: []const u8, setname: []const u8, subject: *const omni.Subject) !void {
    if (!wanted(label)) {
        return;
    }

    const empty = try ALLOC.create(omni.Provider);
    empty.* = .{};

    const runner = try omni.makeRunnerSpec(ALLOC, try badspec(ALLOC), empty);
    const pack = try runner.runner("fib", null);

    const failure = try pack.runset(pack.set(setname), subject);

    report(label, if (null == failure) "omni: expected a failure, got none" else null);
}

fn checkmessage() !void {
    const label = "reports entry index and id";
    if (!wanted(label)) {
        return;
    }

    const spec = try omni.jmap(ALLOC, &.{
        .{ "fib", try omni.jmap(ALLOC, &.{
            .{ "g", try omni.jmap(ALLOC, &.{
                .{ "set", try omni.jlist(ALLOC, &.{
                    try omni.jmap(ALLOC, &.{
                        .{ "in", omni.jnum(1) },
                        .{ "out", omni.jnum(1) },
                    }),
                    try omni.jmap(ALLOC, &.{
                        .{ "id", omni.jstr("x#2") },
                        .{ "in", omni.jnum(2) },
                        .{ "out", omni.jnum(42) },
                    }),
                }) },
            }) },
        }) },
    });

    const empty = try ALLOC.create(omni.Provider);
    empty.* = .{};

    const runner = try omni.makeRunnerSpec(ALLOC, spec, empty);
    const pack = try runner.runner("fib", null);

    const failure = try pack.runset(pack.set("g"), &FIB);

    const message = failure orelse {
        report(label, "omni: expected a failure, got none");
        return;
    };

    for ([_][]const u8{ "fib[1] (x#2)", "expected: 42", "actual:   1" }) |want| {
        if (null == std.mem.indexOf(u8, message, want)) {
            report(label, message);
            return;
        }
    }

    report(label, null);
}

// A number's text is JavaScript's String(val), which the canonical writes.
fn checknumstr() !void {
    const label = "numstr: a number's text is JavaScript's";
    if (!wanted(label)) {
        return;
    }

    const cases = [_]struct { f64, []const u8 }{
        .{ 0.1, "0.1" },
        .{ 1.5, "1.5" },
        .{ -2.25, "-2.25" },
        .{ 0.30000000000000004, "0.30000000000000004" },
        .{ 123456.789, "123456.789" },
        .{ 12345678.9, "12345678.9" },
        .{ 0.05, "0.05" },
        .{ 0.000001, "0.000001" },
        .{ 1e-7, "1e-7" },
        .{ -1.5e-10, "-1.5e-10" },
        .{ 1e21, "1e+21" },
        .{ 1e23, "1e+23" },
        .{ -1e30, "-1e+30" },
        .{ 123456789012345680000.0, "123456789012345680000" },
        .{ 999999999999999900000.0, "999999999999999900000" },
        .{ 9007199254740992.0, "9007199254740992" },
        .{ 9007199254740994.0, "9007199254740994" },
        .{ 5e-324, "5e-324" },
        .{ 1e-323, "1e-323" },
        .{ 1.7976931348623157e308, "1.7976931348623157e+308" },
        .{ 7.120236347223045e-307, "7.120236347223045e-307" },
        // A tie between the nearest texts: the even one.
        .{ 2.9802322387695312e-8, "2.9802322387695312e-8" },
        .{ 1000000000000000.25, "1000000000000000.2" },
        .{ 5.0, "5" },
        .{ -0.0, "0" },
        .{ std.math.inf(f64), "null" },
        .{ -std.math.inf(f64), "null" },
        .{ std.math.nan(f64), "null" },
    };

    for (cases) |case| {
        const got = try omni.numstr(ALLOC, case[0]);
        if (!std.mem.eql(u8, case[1], got)) {
            report(label, try std.fmt.allocPrint(
                ALLOC,
                "omni: expected {s} but got {s}",
                .{ case[1], got },
            ));
            return;
        }
    }

    report(label, null);
}

// A number past the double range is infinite, and a whole one past 64 bits
// is the nearest double, as JSON.parse reads them.
fn checkrange(io: std.Io) !void {
    const label = "loadspec: a number past the double range, or past 64 bits";
    if (!wanted(label)) {
        return;
    }

    const want = "[null,null,0,null,9223372036854776000,-9223372036854776000" ++
        ",18446744073709552000,1.2345678901234568e+29,2.5,7]";

    const spec = omni.loadspec(ALLOC, io, "test/range.json") catch {
        report(label, "omni: the spec was refused");
        return;
    };
    for (spec.array.items) |item| {
        if (!omni.isnum(item)) {
            report(label, "omni: a number was read as another kind");
            return;
        }
    }

    const got = try omni.jsonstr(ALLOC, spec);
    if (!std.mem.eql(u8, want, got)) {
        report(label, try std.fmt.allocPrint(ALLOC, "omni: written as {s}", .{got}));
        return;
    }

    report(label, null);
}

fn callGiven(self: *const omni.Subject, _: []const Json) omni.SubjectResult {
    const given: *const Json = @ptrCast(@alignCast(self.data.?));
    return .{ .ok = given.* };
}

// A subject may hand back what std.json gave it, and that is the text of a
// number that is not finite, or is whole and past 64 bits. A loaded spec
// holds no such value, so this is pinned here.
fn keptnumbers() anyerror!?[]const u8 {
    const inf = std.math.inf(f64);
    const nan = std.math.nan(f64);
    const Row = struct { numeral: []const u8, read: bool = true, num: f64, text: []const u8 };
    const rows = [_]Row{
        .{ .numeral = "9223372036854775808", .num = 9223372036854775808.0, .text = "9223372036854776000" },
        .{ .numeral = "-9223372036854775809", .num = -9223372036854775808.0, .text = "-9223372036854776000" },
        .{ .numeral = "18446744073709551616", .num = 18446744073709551616.0, .text = "18446744073709552000" },
        .{ .numeral = "123456789012345678901234567890", .num = 1.2345678901234568e29, .text = "1.2345678901234568e+29" },
        .{ .numeral = "-123456789012345678901234567890", .num = -1.2345678901234568e29, .text = "-1.2345678901234568e+29" },
        .{ .numeral = "1.7976931348623159e308", .num = inf, .text = "null" },
        .{ .numeral = "1e400", .num = inf, .text = "null" },
        .{ .numeral = "-1e400", .num = -inf, .text = "null" },
        .{ .numeral = try repeated("9", 1000, ""), .num = inf, .text = "null" },
        .{ .numeral = "5", .read = false, .num = 5, .text = "5" },
        .{ .numeral = "-0", .read = false, .num = 0, .text = "0" },
        .{ .numeral = "", .read = false, .num = nan, .text = "null" },
        .{ .numeral = "abc", .read = false, .num = nan, .text = "null" },
    };

    for (rows) |row| {
        const given: Json = if (row.read) try jsonof(row.numeral) else .{ .number_string = row.numeral };
        if (.number_string != given) {
            return try std.fmt.allocPrint(ALLOC, "omni: std.json kept no text of {s}", .{row.numeral});
        }

        const want = omni.jnum(row.num);
        if (!omni.deepequal(given, want) or !omni.deepequal(want, given) or
            omni.deepequal(given, omni.jnum(7)) or omni.deepequal(given, omni.jstr(row.numeral)))
        {
            return try std.fmt.allocPrint(ALLOC, "omni: {s} equals what it should not", .{row.numeral});
        }

        const spec = try jsonof(
            \\{"fib":{"g":{"set":[{"in":1,"out":0},{"in":1,"out":7},{"in":1,"match":{"out":"zzz"}}]}}}
        );
        try spec.object.get("fib").?.object.get("g").?.object.get("set").?
            .array.items[0].object.put(ALLOC, "out", want);

        const runner = try omni.makeRunnerSpec(ALLOC, spec, &omni.Provider{});
        const pack = try runner.runner("fib", null);
        const subject = omni.Subject{ .call = callGiven, .data = &given };
        const said = try pack.runsetflags(pack.set("g"), .{ .all = true }, &subject) orelse
            return "omni: expected a failure, got none";

        const expected = try std.fmt.allocPrint(ALLOC,
            \\omni: fib: 2 of 3 entries failed
            \\omni: fib[1]: result mismatch
            \\  expected: 7
            \\  actual:   {s}
            \\  entry:    {{"in":1,"out":7}}
            \\omni: fib[2]: match failed at out
            \\  expected: zzz
            \\  actual:   {s}
            \\  entry:    {{"in":1,"match":{{"out":"zzz"}},"out":"__NULL__"}}
        , .{ row.text, row.text });
        if (!std.mem.eql(u8, expected, said)) {
            return said;
        }
    }

    return null;
}

// deepequal is structural, not IEEE: NaN equals NaN. Nothing in
// spec/fib.json can pin that - JSON has no NaN literal - so the contract
// is pinned here instead.
fn checknan() !void {
    const label = "deepequal is structural: NaN equals NaN";
    if (!wanted(label)) {
        return;
    }

    // Two NaNs, from two different expressions and with two different bit
    // patterns: one NaN used twice would still pass a runner that only
    // ever compares a value with itself, and prove nothing. `_ = &payload`
    // keeps the second one out of comptime, which does not carry a NaN
    // payload through @bitCast.
    const n1 = std.math.inf(f64) - std.math.inf(f64);

    var payload: u64 = 0x7FF8000000000001;
    _ = &payload;
    const n2: f64 = @bitCast(payload);

    if (!std.math.isNan(n1) or !std.math.isNan(n2)) {
        report(label, "omni: both values must be NaN");
        return;
    }
    if (@as(u64, @bitCast(n1)) == @as(u64, @bitCast(n2))) {
        report(label, "omni: the two NaNs must not be bit-identical");
        return;
    }
    // IEEE says a NaN equals nothing at all, itself included. deepequal
    // says otherwise, so prove that `==` is not what is saying it.
    if (n1 == n2) {
        report(label, "omni: the two NaNs must not be IEEE-equal");
        return;
    }

    const one = Json{ .integer = 1 };

    const cases = [_]struct { []const u8, bool, bool }{
        .{ "NaN, NaN", true, omni.deepequal(omni.jnum(n1), omni.jnum(n2)) },
        .{ "[NaN], [NaN]", true, omni.deepequal(
            try omni.jlist(ALLOC, &.{omni.jnum(n1)}),
            try omni.jlist(ALLOC, &.{omni.jnum(n2)}),
        ) },
        .{ "{x:NaN}, {x:NaN}", true, omni.deepequal(
            try omni.jmap(ALLOC, &.{.{ "x", omni.jnum(n1) }}),
            try omni.jmap(ALLOC, &.{.{ "x", omni.jnum(n2) }}),
        ) },
        // Regressions: the rest of the numeric rule the NaN branch sits in.
        .{ "1, 1.0", true, omni.deepequal(one, omni.jnum(1)) },
        .{ "NaN, 1.0", false, omni.deepequal(omni.jnum(n1), omni.jnum(1)) },
        .{ "true, 1", false, omni.deepequal(omni.jbool(true), one) },
        .{ "1, 2", false, omni.deepequal(one, Json{ .integer = 2 }) },
    };

    for (cases) |case| {
        if (case[1] != case[2]) {
            report(label, try std.fmt.allocPrint(
                ALLOC,
                "omni: deepequal({s}) should be {s}",
                .{ case[0], if (case[1]) "true" else "false" },
            ));
            return;
        }
    }

    report(label, null);
}

// ---- version-1 negative tests -----------------------------------------

// A spec whose OMNI block this runner must refuse at load time: expects
// makeRunnerSpec to fail with exactly `wanterr`, never a Runner.
fn expectloadfail(
    label: []const u8,
    build: *const fn (std.mem.Allocator) anyerror!Json,
    wanterr: anyerror,
) !void {
    if (!wanted(label)) {
        return;
    }

    const empty = try ALLOC.create(omni.Provider);
    empty.* = .{};

    const spec = try build(ALLOC);

    if (omni.makeRunnerSpec(ALLOC, spec, empty)) |_| {
        report(label, "omni: expected a load failure, got none");
    } else |err| {
        report(label, if (err == wanterr)
            null
        else
            try std.fmt.allocPrint(ALLOC, "omni: expected {s}, got {s}", .{ @errorName(wanterr), @errorName(err) }));
    }
}

// A group that must load, then fail at runset time with `want` in the
// message - the strict entry/empty-set checks, which (unlike load-time
// version refusal) carry byte-identical text.
fn expectsetfail(
    label: []const u8,
    build: *const fn (std.mem.Allocator) anyerror!Json,
    groupname: []const u8,
    subject: *const omni.Subject,
    want: []const u8,
) !void {
    if (!wanted(label)) {
        return;
    }

    const empty = try ALLOC.create(omni.Provider);
    empty.* = .{};

    const runner = try omni.makeRunnerSpec(ALLOC, try build(ALLOC), empty);
    const pack = try runner.runner("fib", null);

    const failure = try pack.runset(pack.set(groupname), subject);

    const message = failure orelse {
        report(label, "omni: expected a failure, got none");
        return;
    };

    report(label, if (null != std.mem.indexOf(u8, message, want)) null else message);
}

// A group that must load and pass outright.
fn expectsetpass(
    label: []const u8,
    build: *const fn (std.mem.Allocator) anyerror!Json,
    groupname: []const u8,
    subject: *const omni.Subject,
) !void {
    if (!wanted(label)) {
        return;
    }

    const empty = try ALLOC.create(omni.Provider);
    empty.* = .{};

    const runner = try omni.makeRunnerSpec(ALLOC, try build(ALLOC), empty);
    const pack = try runner.runner("fib", null);

    report(label, try pack.runset(pack.set(groupname), subject));
}

fn specversion99(alloc: std.mem.Allocator) anyerror!Json {
    return omni.jmap(alloc, &.{
        .{ "OMNI", try omni.jmap(alloc, &.{.{ "version", omni.jnum(99) }}) },
        .{ "fib", try omni.jmap(alloc, &.{
            .{ "g", try omni.jmap(alloc, &.{.{ "set", try omni.jlist(alloc, &.{}) }}) },
        }) },
    });
}

fn specrequiresunknown(alloc: std.mem.Allocator) anyerror!Json {
    return omni.jmap(alloc, &.{
        .{ "OMNI", try omni.jmap(alloc, &.{
            .{ "version", omni.jnum(1) },
            .{ "requires", try omni.jlist(alloc, &.{omni.jstr("nosuchfeature")}) },
        }) },
        .{ "fib", try omni.jmap(alloc, &.{
            .{ "g", try omni.jmap(alloc, &.{.{ "set", try omni.jlist(alloc, &.{}) }}) },
        }) },
    });
}

fn specversionmalformed(alloc: std.mem.Allocator) anyerror!Json {
    return omni.jmap(alloc, &.{
        .{ "OMNI", try omni.jmap(alloc, &.{.{ "version", omni.jstr("one") }}) },
        .{ "fib", try omni.jmap(alloc, &.{
            .{ "g", try omni.jmap(alloc, &.{.{ "set", try omni.jlist(alloc, &.{}) }}) },
        }) },
    });
}

// Both halves of the presence-not-nullness rule for the OMNI block
// itself: a present-but-null block (or requires list) is malformed, but a
// genuinely absent OMNI key stays legacy.
fn checknullomni() !void {
    const label = "rejects a null OMNI block, but accepts an absent one";
    if (!wanted(label)) {
        return;
    }

    const empty = try ALLOC.create(omni.Provider);
    empty.* = .{};

    const nullblock = try omni.jmap(ALLOC, &.{
        .{ "OMNI", Json{ .null = {} } },
        .{ "fib", try omni.jmap(ALLOC, &.{
            .{ "g", try omni.jmap(ALLOC, &.{.{ "set", try omni.jlist(ALLOC, &.{
                try omni.jmap(ALLOC, &.{ .{ "in", omni.jnum(1) }, .{ "out", omni.jnum(1) } }),
            }) }}) },
        }) },
    });

    if (omni.makeRunnerSpec(ALLOC, nullblock, empty)) |_| {
        report(label, "omni: expected OMNI: null to be refused");
        return;
    } else |err| {
        if (err != error.MalformedOmniVersion) {
            report(label, try std.fmt.allocPrint(
                ALLOC,
                "omni: expected MalformedOmniVersion for OMNI: null, got {s}",
                .{@errorName(err)},
            ));
            return;
        }
    }

    const nullrequires = try omni.jmap(ALLOC, &.{
        .{ "OMNI", try omni.jmap(ALLOC, &.{
            .{ "version", omni.jnum(1) },
            .{ "requires", Json{ .null = {} } },
        }) },
        .{ "fib", try omni.jmap(ALLOC, &.{
            .{ "g", try omni.jmap(ALLOC, &.{.{ "set", try omni.jlist(ALLOC, &.{
                try omni.jmap(ALLOC, &.{ .{ "in", omni.jnum(1) }, .{ "out", omni.jnum(1) } }),
            }) }}) },
        }) },
    });

    if (omni.makeRunnerSpec(ALLOC, nullrequires, empty)) |_| {
        report(label, "omni: expected requires: null to be refused");
        return;
    } else |err| {
        if (err != error.MalformedOmniRequires) {
            report(label, try std.fmt.allocPrint(
                ALLOC,
                "omni: expected MalformedOmniRequires for requires: null, got {s}",
                .{@errorName(err)},
            ));
            return;
        }
    }

    const absent = try omni.jmap(ALLOC, &.{
        .{ "fib", try omni.jmap(ALLOC, &.{
            .{ "g", try omni.jmap(ALLOC, &.{.{ "set", try omni.jlist(ALLOC, &.{
                try omni.jmap(ALLOC, &.{ .{ "in", omni.jnum(1) }, .{ "out", omni.jnum(1) } }),
            }) }}) },
        }) },
    });

    if (omni.makeRunnerSpec(ALLOC, absent, empty)) |_| {
        report(label, null);
    } else |err| {
        report(label, try std.fmt.allocPrint(
            ALLOC,
            "omni: expected an absent OMNI block to load, got {s}",
            .{@errorName(err)},
        ));
    }
}

fn specunknownfield(alloc: std.mem.Allocator) anyerror!Json {
    return omni.jmap(alloc, &.{
        .{ "OMNI", try omni.jmap(alloc, &.{.{ "version", omni.jnum(1) }}) },
        .{ "fib", try omni.jmap(alloc, &.{.{ "g", try omni.jmap(alloc, &.{.{ "set", try omni.jlist(alloc, &.{
            try omni.jmap(alloc, &.{
                .{ "in", omni.jnum(6) },
                .{ "matches", try omni.jmap(alloc, &.{.{ "out", omni.jnum(999) }}) },
            }),
        }) }}) }}) },
    });
}

fn specmultiargsources(alloc: std.mem.Allocator) anyerror!Json {
    return omni.jmap(alloc, &.{
        .{ "OMNI", try omni.jmap(alloc, &.{.{ "version", omni.jnum(1) }}) },
        .{ "fib", try omni.jmap(alloc, &.{.{ "g", try omni.jmap(alloc, &.{.{ "set", try omni.jlist(alloc, &.{
            try omni.jmap(alloc, &.{
                .{ "in", omni.jnum(5) },
                .{ "args", try omni.jlist(alloc, &.{omni.jnum(5)}) },
                .{ "out", omni.jnum(5) },
            }),
        }) }}) }}) },
    });
}

fn specerrandout(alloc: std.mem.Allocator) anyerror!Json {
    return omni.jmap(alloc, &.{
        .{ "OMNI", try omni.jmap(alloc, &.{.{ "version", omni.jnum(1) }}) },
        .{ "fib", try omni.jmap(alloc, &.{.{ "g", try omni.jmap(alloc, &.{.{ "set", try omni.jlist(alloc, &.{
            try omni.jmap(alloc, &.{
                .{ "in", omni.jnum(-1) },
                .{ "err", omni.jbool(true) },
                .{ "out", omni.jnum(5) },
            }),
        }) }}) }}) },
    });
}

fn specnullid(alloc: std.mem.Allocator) anyerror!Json {
    return omni.jmap(alloc, &.{
        .{ "OMNI", try omni.jmap(alloc, &.{.{ "version", omni.jnum(1) }}) },
        .{ "fib", try omni.jmap(alloc, &.{.{ "g", try omni.jmap(alloc, &.{.{ "set", try omni.jlist(alloc, &.{
            try omni.jmap(alloc, &.{
                .{ "in", omni.jnum(1) },
                .{ "out", omni.jnum(1) },
                .{ "id", Json{ .null = {} } },
            }),
        }) }}) }}) },
    });
}

fn specemptysets(alloc: std.mem.Allocator) anyerror!Json {
    return omni.jmap(alloc, &.{
        .{ "OMNI", try omni.jmap(alloc, &.{.{ "version", omni.jnum(1) }}) },
        .{ "fib", try omni.jmap(alloc, &.{
            .{ "g", try omni.jmap(alloc, &.{.{ "set", try omni.jlist(alloc, &.{}) }}) },
            .{ "h", try omni.jmap(alloc, &.{
                .{ "set", try omni.jlist(alloc, &.{}) },
                .{ "empty", omni.jbool(true) },
            }) },
        }) },
    });
}

fn speclegacyunknownfield(alloc: std.mem.Allocator) anyerror!Json {
    return omni.jmap(alloc, &.{
        .{ "fib", try omni.jmap(alloc, &.{.{ "g", try omni.jmap(alloc, &.{.{ "set", try omni.jlist(alloc, &.{
            try omni.jmap(alloc, &.{
                .{ "in", omni.jnum(6) },
                .{ "matches", try omni.jmap(alloc, &.{.{ "out", omni.jnum(999) }}) },
                .{ "out", omni.jnum(8) },
            }),
        }) }}) }}) },
    });
}

// ---- capabilities (spec/ext.json) --------------------------------------

fn shiftby(val: omni.Maybe, shift: f64) omni.Maybe {
    const num = omni.asnum(val) orelse return val;
    return omni.jnum(num + shift);
}

// The ctxargs subject: the context comes first, and must arrive
// contextified with its client attached.
fn callFibShifted(_: *const omni.Subject, args: []const Json) omni.SubjectResult {
    const ctx: omni.Maybe = if (0 < args.len) args[0] else null;
    const mark = omni.asstr(omni.jget(ctx, "mark")) orelse "";
    if (!std.mem.eql(u8, "CTX", mark) or omni.isnone(omni.jget(ctx, "client"))) {
        return .{ .err = "fib: context not delivered" };
    }

    const shift = omni.asnum(omni.jget(ctx, "shift")) orelse 0;
    const result = fib.fibrange(
        ALLOC,
        shiftby(if (1 < args.len) args[1] else null, shift),
        shiftby(if (2 < args.len) args[2] else null, shift),
    ) catch return .{ .err = "omni: out of memory" };
    return switch (result) {
        .ok => |value| .{ .ok = value },
        .err => |message| .{ .err = message },
    };
}

const FIBSHIFTED = omni.Subject{ .call = callFibShifted };

fn jsonof(text: []const u8) !Json {
    return (try std.json.parseFromSlice(Json, ALLOC, text, .{})).value;
}

// A version-1 spec requiring `requires`, whose group "g" holds `set`.
fn v1(requires: []const u8, set: []const u8) ![]const u8 {
    return std.fmt.allocPrint(
        ALLOC,
        "{{\"OMNI\":{{\"version\":1,\"requires\":[{s}]}},\"fib\":{{\"g\":{{\"set\":[{s}]}}}}}}",
        .{ requires, set },
    );
}

// Run group "g" of an inline spec. A null `start` means the group must
// pass; otherwise its failure must start with `start` and hold each of
// `wants`, in order.
fn extexpect(
    label: []const u8,
    spectext: []const u8,
    flags: omni.Flags,
    subject: *const omni.Subject,
    start: ?[]const u8,
    wants: []const []const u8,
) !void {
    if (!wanted(label)) {
        return;
    }

    const runner = try omni.makeRunnerSpec(ALLOC, try jsonof(spectext), fibprovider(0));
    const pack = try runner.runner("fib", null);
    const failure = try pack.runsetflags(pack.set("g"), flags, subject);

    const prefix = start orelse {
        report(label, failure);
        return;
    };

    const message = failure orelse {
        report(label, "omni: expected a failure, got none");
        return;
    };

    if (!std.mem.startsWith(u8, message, prefix)) {
        report(label, message);
        return;
    }

    var from: usize = 0;
    for (wants) |want| {
        const at = std.mem.indexOfPos(u8, message, from, want) orelse {
            report(label, message);
            return;
        };
        from = at + want.len;
    }

    report(label, null);
}

fn fibxOnly(_: *const omni.Provider, name: []const u8) ?*const omni.Subject {
    return if (std.mem.eql(u8, "fibx", name)) &FIB else null;
}

// Group "g" of an inline spec, run with no subject argument.
fn runnosubject(spectext: []const u8, provider: *const omni.Provider) !?[]const u8 {
    const runner = try omni.makeRunnerSpec(ALLOC, try jsonof(spectext), provider);
    const pack = try runner.runner("fib", null);
    return pack.runset(pack.set("g"), null);
}

fn checkfnnodefault() !void {
    const label = "fn needs no default subject, but an entry without fn does";
    if (!wanted(label)) {
        return;
    }

    const fibx = omni.Provider{ .subject = fibxOnly };
    const want = "omni: no test subject for: fib";

    if (try runnosubject(try v1("\"fn\"",
        \\{"fn":"fibx","in":6,"out":8}
    ), &fibx)) |failure| {
        return report(label, failure);
    }

    for ([_][]const u8{
        try v1("\"fn\"",
            \\{"fn":"fibx","in":6,"out":8},{"in":6,"out":8}
        ),
        try v1("",
            \\{"in":6,"out":8}
        ),
    }) |spectext| {
        const failure = try runnosubject(spectext, &fibx) orelse
            return report(label, "omni: expected a failure, got none");
        if (!std.mem.eql(u8, want, failure)) {
            return report(label, failure);
        }
    }

    report(label, null);
}

fn checkownwait() !void {
    const label = "a wait is found by an id the entry owns, never an inherited one";
    if (!wanted(label)) {
        return;
    }

    const spectext = try v1("",
        \\{"id":"constructor","in":6,"out":8},{"id":"toString","in":7,"out":13}
    );
    const runner = try omni.makeRunnerSpec(ALLOC, try jsonof(spectext), fibprovider(0));
    const pack = try runner.runner("fib", null);

    if (try pack.runset(pack.set("g"), &FIB)) |failure| {
        return report(label, failure);
    }
    report(label, try pack.runsetflags(pack.set("g"), .{ .wait = try jsonof("{}") }, &FIB));
}

fn extsuite(io: std.Io) !void {
    if (wanted("ext capabilities")) {
        var missing: ?[]const u8 = null;
        for ([_][]const u8{ "ctxargs", "fn", "wait" }) |cap| {
            var found = false;
            for (omni.CAPABILITIES) |known| {
                found = found or std.mem.eql(u8, known, cap);
            }
            if (!found) {
                missing = try std.fmt.allocPrint(ALLOC, "omni: capability not listed: {s}", .{cap});
            }
        }
        report("ext capabilities", missing);
    }

    const runner = try omni.makeRunner(ALLOC, io, try specfile(ALLOC, io, "ext.json"), fibprovider(0));
    const pack = try runner.runner("fib", null);

    for ([_]struct { []const u8, *const omni.Subject }{
        .{ "ctxargs", &FIBSHIFTED },
        .{ "fn", &FIB },
        .{ "wait", &FIB },
    }) |group| {
        const label = try std.fmt.allocPrint(ALLOC, "ext {s}", .{group[0]});
        if (wanted(label)) {
            report(label, try pack.runset(pack.set(group[0]), group[1]));
        }
    }

    const holdflag: omni.Flags = .{ .wait = try jsonof(
        \\{"a":{"cause":"flag#1"}}
    ) };

    try extexpect("a waiting entry that passes fails the set", try v1("\"wait\"",
        \\{"in":5,"out":5,"wait":{"cause":"gone#1"}}
    ), .{}, &FIB, "", &.{"[0]: stale wait: gone#1"});

    try extexpect("the wait flag holds an entry by id", try v1("",
        \\{"id":"a","in":6,"out":9},{"in":7,"out":13}
    ), holdflag, &FIB, null, &.{});

    try extexpect("the wait flag fails when its entry passes", try v1("",
        \\{"id":"a","in":6,"out":8}
    ), holdflag, &FIB, "", &.{"stale wait: flag#1"});

    try extexpect("the wait flag must name an entry", try v1("",
        \\{"id":"a","in":6,"out":8}
    ), .{ .wait = try jsonof(
        \\{"zz":{"cause":"c"}}
    ) }, &FIB, "", &.{"wait names no entry: zz"});

    try extexpect("a wait needs a cause", try v1("\"wait\"",
        \\{"in":6,"out":9,"wait":{}}
    ), .{}, &FIB, "", &.{"entry wait has no cause"});

    try extexpect("wait is an unknown field unless required", try v1("",
        \\{"in":6,"out":9,"wait":{"cause":"c"}}
    ), .{}, &FIB, "", &.{"unknown entry field: wait"});

    try extexpect("fn is an unknown field unless required", try v1("",
        \\{"fn":"fib","in":6,"out":8}
    ), .{}, &FIB, "", &.{"unknown entry field: fn"});

    try extexpect("an unknown fn is a spec error", try v1("\"fn\"",
        \\{"fn":"nope","in":6,"out":8}
    ), .{}, &FIB, "", &.{"unknown fn: nope"});

    try extexpect("ctx with args needs ctxargs", try v1("",
        \\{"ctx":{"shift":0},"args":[0,1],"out":[0,1]}
    ), .{}, &FIBSHIFTED, "", &.{"more than one of in, args, ctx"});

    try extexpect("ctxargs never takes in", try v1("\"ctxargs\"",
        \\{"in":1,"ctx":{"shift":0},"out":[0]}
    ), .{}, &FIBSHIFTED, "", &.{"entry has in beside args or ctx"});

    try extexpect("a legacy spec ignores fn and wait",
        \\{"fib":{"g":{"set":[{"in":6,"out":8,"fn":"nope","wait":{"cause":"c"}}]}}}
    , .{}, &FIB, null, &.{});

    try checkfnnodefault();
    try checkownwait();

    const threefail = try v1("",
        \\{"in":5,"out":6},{"in":6,"out":8},{"in":7,"out":14}
    );
    try extexpect(
        "all reports every failure at once",
        threefail,
        .{ .all = true },
        &FIB,
        "omni: fib: 2 of 3 entries failed\n",
        &.{ "fib[0]: result mismatch", "fib[2]: result mismatch" },
    );
    try extexpect(
        "without all the first failure is raised alone",
        threefail,
        .{},
        &FIB,
        "omni: fib[0]: result mismatch\n",
        &.{},
    );
}

// ---- the pattern subset ------------------------------------------------

const OUTSIDE = "pattern outside the subset: ";
const LAZY = "a lazy quantifier (the greedy one matches the same texts)";
const NOCOUNT = "a { that opens no count (write \\{)";

fn matches(want: []const u8, text: []const u8) !bool {
    return omni.matchval(ALLOC, omni.jstr(want), omni.jstr(text));
}

fn repeated(part: []const u8, times: usize, tail: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var turn: usize = 0;
    while (turn < times) : (turn += 1) {
        try out.appendSlice(ALLOC, part);
    }
    try out.appendSlice(ALLOC, tail);
    return out.items;
}

// Null when the gate answers as wanted: `want` is its sentence, or null for
// a source inside the subset. Otherwise what it answered instead.
fn gatesays(source: []const u8, want: ?[]const u8) !?[]const u8 {
    const got = try omni.checkpattern(ALLOC, source);
    const same = if (want) |text|
        (if (got) |said| std.mem.eql(u8, said, text) else false)
    else
        null == got;

    if (same) {
        return null;
    }
    return try std.fmt.allocPrint(
        ALLOC,
        "omni: the gate said of {s}: {s}",
        .{ source, got orelse "nothing" },
    );
}

// The gate's sentence for a source that is outside the subset for `what`.
fn sentence(what: []const u8, source: []const u8) ![]const u8 {
    return std.mem.concat(ALLOC, u8, &.{ OUTSIDE, what, ": /", source, "/" });
}

// One letter inside groups nested `depth` deep, each opened with `open`.
fn nested(open: []const u8, depth: usize) ![]const u8 {
    return std.mem.concat(ALLOC, u8, &.{ try repeated(open, depth, "a"), try repeated(")", depth, "") });
}

fn check(label: []const u8, body: *const fn () anyerror!?[]const u8) !void {
    if (!wanted(label)) {
        return;
    }
    report(label, try body());
}

fn patternentries(val: omni.Maybe) usize {
    const entry = val orelse return 0;
    var count: usize = 0;

    switch (entry) {
        .object => |map| {
            if (omni.asstr(map.get("fn"))) |name| {
                if (std.mem.eql(u8, "matchval", name) or std.mem.eql(u8, "checkpattern", name)) {
                    count += 1;
                }
            }
            var it = map.iterator();
            while (it.next()) |field| {
                count += patternentries(field.value_ptr.*);
            }
        },
        .array => |list| for (list.items) |item| {
            count += patternentries(item);
        },
        else => {},
    }

    return count;
}

// Every group of the section, as the spec names them, with no default subject.
fn patternsection(io: std.Io) !void {
    const label = "ext pattern";
    if (!wanted(label)) {
        return;
    }

    const path = try specfile(ALLOC, io, "ext.json");
    const runner = try omni.makeRunner(ALLOC, io, path, fibprovider(0));
    const pack = try runner.runner("pattern", null);
    if (.object != pack.spec) {
        return report(label, "omni: the pattern section is no map");
    }

    PATTERNCALLS = 0;
    var it = pack.spec.object.iterator();
    while (it.next()) |group| {
        if (try pack.runset(group.value_ptr.*, null)) |failure| {
            const said = try std.fmt.allocPrint(ALLOC, "group {s}: {s}", .{ group.key_ptr.*, failure });
            return report(label, said);
        }
    }

    const entries = patternentries(try omni.loadspec(ALLOC, io, path));
    if (0 == entries or entries != PATTERNCALLS) {
        return report(label, try std.fmt.allocPrint(
            ALLOC,
            "omni: {d} pattern entries, {d} subject calls",
            .{ entries, PATTERNCALLS },
        ));
    }
    report(label, null);
}

// The runner fails such an entry with the sentence as its reason, and no
// line of what was expected.
fn patternentryfails() anyerror!?[]const u8 {
    const spectext = try v1("",
        \\{"in":-3,"err":"/index+?/"},{"in":5,"out":5,"match":{"out":"/5{,2}/"}},{"in":6,"out":8}
    );
    const lazy = "omni: fib[0]: " ++ OUTSIDE ++ LAZY ++ " at 6: /index+?/\n" ++
        "  entry:    {\"err\":\"/index+?/\",\"in\":-3,\"out\":\"__NULL__\"}";
    const count = "omni: fib[1]: " ++ OUTSIDE ++ NOCOUNT ++ " at 1: /5{,2}/\n" ++
        "  entry:    {\"in\":5,\"match\":{\"out\":\"/5{,2}/\"},\"out\":5}";

    const runner = try omni.makeRunnerSpec(ALLOC, try jsonof(spectext), fibprovider(0));
    const pack = try runner.runner("fib", null);

    const all = try pack.runsetflags(pack.set("g"), .{ .all = true }, &FIB) orelse
        return "omni: expected a failure, got none";
    if (!std.mem.eql(u8, "omni: fib: 2 of 3 entries failed\n" ++ lazy ++ "\n" ++ count, all)) {
        return all;
    }

    const first = try pack.runsetflags(pack.set("g"), .{}, &FIB) orelse
        return "omni: expected a failure, got none";
    return if (std.mem.eql(u8, lazy, first)) null else first;
}

fn patternrefused() anyerror!?[]const u8 {
    if (try matches("/a+?/", "aa")) {
        return "omni: /a+?/ was found in aa";
    }
    if (try matches("/a{,3}/", "a{,3}")) {
        return "omni: /a{,3}/ was found in a{,3}";
    }
    if (omni.regex.find(ALLOC, "a+?", "aa") or omni.regex.find(ALLOC, "a{,3}", "a{,3}")) {
        return "omni: regex.find found a source outside the subset";
    }
    if (try gatesays("a+?", OUTSIDE ++ LAZY ++ " at 2: /a+?/")) |bad| {
        return bad;
    }
    return gatesays("a{,3}", OUTSIDE ++ NOCOUNT ++ " at 1: /a{,3}/");
}

fn patternform() anyerror!?[]const u8 {
    const rows = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "/a+?/", "/a+?/", "a want equal to the value must be found" },
        .{ "a+?", "xA+?x", "a want with no slashes is a text" },
        .{ "/a\n+?/", "x/A\n+?/x", "a want with a line feed between its slashes is a text" },
        .{ "/a\r+?/", "x/A\r+?/x", "a want with a carriage return between its slashes is a text" },
        .{ "/a\xe2\x80\xa8+?/", "x/A\xe2\x80\xa8+?/x", "a want with U+2028 between its slashes is a text" },
        .{ "/a\xe2\x80\xa9+?/", "x/A\xe2\x80\xa9+?/x", "a want with U+2029 between its slashes is a text" },
        .{ "//", "a//b", "two slashes are a text" },
    };

    for (rows) |row| {
        if (!try matches(row[0], row[1])) {
            return try std.fmt.allocPrint(ALLOC, "omni: {s}", .{row[2]});
        }
    }
    return null;
}

fn patterngate() anyerror!?[]const u8 {
    if (try gatesays("a+", null)) |bad| {
        return bad;
    }
    if (try gatesays("", OUTSIDE ++ "an empty pattern at 0: //")) |bad| {
        return bad;
    }
    return if (omni.regex.find(ALLOC, "a+", "caab")) null else "omni: a+ was not found in caab";
}

// Each text is its bytes, and each pattern says what units it is read as: an
// ill-formed run is one U+FFFD, and the byte that ended it is read again. A
// want that is a text is searched for by its bytes.
fn patternbytes() anyerror!?[]const u8 {
    const rows = [_]struct { []const u8, []const u8, bool }{
        .{ "\x41", "/^\\u0041$/", true },
        .{ "\x7f", "/^\\u007f$/", true },
        .{ "\xc2\x80", "/^\\u0080$/", true },
        .{ "\xc3\xa9", "/^\\u00e9$/", true },
        .{ "\xdf\xbf", "/^\\u07ff$/", true },
        .{ "\xe0\xa0\x80", "/^\\u0800$/", true },
        .{ "\xe4\xb8\xad", "/^\\u4e2d$/", true },
        .{ "\xed\x9f\xbf", "/^\\ud7ff$/", true },
        .{ "\xee\x80\x80", "/^\\ue000$/", true },
        .{ "\xef\xbf\xbd", "/^\\ufffd$/", true },
        .{ "\xef\xbf\xbf", "/^\\uffff$/", true },
        .{ "\xf0\x90\x80\x80", "/^\xf0\x90\x80\x80$/", true },
        .{ "\xf0\x9f\x98\x80", "/^\xf0\x9f\x98\x80$/", true },
        .{ "\xf4\x8f\xbf\xbf", "/^\xf4\x8f\xbf\xbf$/", true },
        .{ "\xef\xbb\xbf\x41", "/^\\ufeff\\u0041$/", true },
        .{ "\x80", "/^\\ufffd$/", true },
        .{ "\xbf", "/^\\ufffd$/", true },
        .{ "\xc3", "/^\\ufffd$/", true },
        .{ "\xc3\x41", "/^\\ufffd\\u0041$/", true },
        .{ "\xe2\x82", "/^\\ufffd$/", true },
        .{ "\xe2\x82\x41", "/^\\ufffd\\u0041$/", true },
        .{ "\xf0\x9f\x98", "/^\\ufffd$/", true },
        .{ "\xf0\x9f\x41", "/^\\ufffd\\u0041$/", true },
        .{ "\xc0\x80", "/^\\ufffd\\ufffd$/", true },
        .{ "\xc1\xbf", "/^\\ufffd\\ufffd$/", true },
        .{ "\xe0\x80\x80", "/^\\ufffd\\ufffd\\ufffd$/", true },
        .{ "\xe0\x9f\xbf", "/^\\ufffd\\ufffd\\ufffd$/", true },
        .{ "\xf0\x80\x80\x80", "/^\\ufffd\\ufffd\\ufffd\\ufffd$/", true },
        .{ "\xf0\x8f\xbf\xbf", "/^\\ufffd\\ufffd\\ufffd\\ufffd$/", true },
        .{ "\xed\xa0\x80", "/^\\ufffd\\ufffd\\ufffd$/", true },
        .{ "\xed\xbf\xbf", "/^\\ufffd\\ufffd\\ufffd$/", true },
        .{ "\xed\xa0\xbd\xed\xb8\x80", "/^\\ufffd\\ufffd\\ufffd\\ufffd\\ufffd\\ufffd$/", true },
        .{ "\xf4\x90\x80\x80", "/^\\ufffd\\ufffd\\ufffd\\ufffd$/", true },
        .{ "\xf5\x80\x80\x80", "/^\\ufffd\\ufffd\\ufffd\\ufffd$/", true },
        .{ "\xf8\x88\x80\x80\x80", "/^\\ufffd\\ufffd\\ufffd\\ufffd\\ufffd$/", true },
        .{ "\xfe", "/^\\ufffd$/", true },
        .{ "\xff", "/^\\ufffd$/", true },
        .{ "\x41\xff\x42", "/^\\u0041\\ufffd\\u0042$/", true },
        .{
            "\x61\xf1\x80\x80\xe1\x80\xc2\x62\x80\x63\x80\xbf\x64",
            "/^\\u0061\\ufffd\\ufffd\\ufffd\\u0062\\ufffd\\u0063\\ufffd\\ufffd\\u0064$/",
            true,
        },
        .{ "\xc3", "/^\\u00c3$/", false },
        .{ "\xc3", "/^$/", false },
        .{ "\xc3", "/^\\ufffd\\ufffd$/", false },
        .{ "\xe2\x82", "/^\\ufffd\\ufffd$/", false },
        .{ "\xf0\x9f\x98", "/^\\ufffd\\ufffd\\ufffd$/", false },
        .{ "\xed\xa0\x80", "/^\\ufffd$/", false },
        .{ "\xed\xa0\x80", "/^.$/", false },
        .{ "\xf0\x9f\x98\x80", "/^.$/", false },
        .{ "\xef\xbb\xbf\x41", "/^A$/", false },
        .{ "\x41\xff\x42", "/^AB$/", false },
        .{ "\x41\xff\x42", "b", true },
        .{ "\xc3", "a", false },
        .{ "\xf0\x9f\x98", "x", false },
        .{ "\xc3\x41", "a", true },
        .{ "\x41\xff\x42", "\xffb", true },
        .{ "\xe2\x82", "\xef\xbf\xbd", false },
        .{ "\xff", "\xfe", false },
    };

    for (rows) |row| {
        if (row[2] != try matches(row[1], row[0])) {
            return try std.fmt.allocPrint(
                ALLOC,
                "omni: {s} {s} the bytes {x}",
                .{ row[1], if (row[2]) "must match" else "must not match", row[0] },
            );
        }
    }
    return null;
}

fn patternlongtext(io: std.Io) !?[]const u8 {
    const rows = [_]struct { []const u8, bool }{
        .{ "/^a.*b$/", true },        .{ "/(a|x)*b/", true },    .{ "/^[^b]*b$/", true },
        .{ "/^(ax*)+b$/", true },     .{ "/^a(x|y)*b$/", true }, .{ "/\\d/", false },
        .{ "/^a[\\s\\S]*b$/", true }, .{ "/^a.*c$/", false },
    };
    const bound = std.Io.Duration.fromSeconds(30);
    const text = try std.mem.concat(ALLOC, u8, &.{ "a", try repeated("x", 1000000, "b") });

    const started = std.Io.Clock.cpu_process.now(io);
    for (rows) |row| {
        if (row[1] != try matches(row[0], text)) {
            return try std.fmt.allocPrint(
                ALLOC,
                "omni: {s} {s} the long text",
                .{ row[0], if (row[1]) "must match" else "must not match" },
            );
        }
    }
    const took = started.untilNow(io, .cpu_process);

    if (bound.nanoseconds < took.nanoseconds) {
        return "omni: the long text took longer than its bound";
    }
    return null;
}

fn patternedges() anyerror!?[]const u8 {
    const taken = [_][]const u8{
        "a{0999}",      "a{1000}",      "a{0,1000}",       "a{1000,}",       "((a{10}){10}){10}",
        "(a{0}){1000}", "(a{1000}){0}", "(a?){1000}",      "(a{1000})*",     "\\xff",
        "\\uffff",      "\\u0000",      "[\\x00-\\uffff]", "\\ud7ff\\ue000",
    };
    const refused = [_]struct { []const u8, []const u8 }{
        .{ "a{1001}", "a count past 1000 at 1" },
        .{ "a{01000}", "a count past 1000 at 1" },
        .{ "a{1000,1001}", "a count past 1000 at 1" },
        .{ "a{4294967297}", "a count past 1000 at 1" },
        .{ "a{18446744073709551617}", "a count past 1000 at 1" },
        .{ "a{99999999999999999999}", "a count past 1000 at 1" },
        .{ "a{2,1}", "a count out of order at 1" },
        .{ "((a{10}){10}){11}", "counts that multiply past 1000 at 0" },
        .{ "(a{2}){501}", "counts that multiply past 1000 at 0" },
    };

    for (taken) |source| {
        if (try gatesays(source, null)) |bad| {
            return bad;
        }
    }
    for (refused) |row| {
        if (try gatesays(row[0], try sentence(row[1], row[0]))) |bad| {
            return bad;
        }
    }

    const deep = try nested("(", 51);
    const many = try repeated("a", 70000, "+?");
    const cases = [_]struct { []const u8, ?[]const u8 }{
        .{ try nested("(", 50), null },
        .{ try nested("(?:", 50), null },
        .{ deep, try sentence("groups nested past 50 at 50", deep) },
        .{ try repeated("a", 70000, "b"), null },
        .{ many, try sentence(LAZY ++ " at 70001", many) },
    };
    for (cases) |case| {
        if (try gatesays(case[0], case[1])) |bad| {
            return bad;
        }
    }

    const text = try std.mem.concat(ALLOC, u8, &.{ "a", try repeated("x", 1000, "b") });
    if (!try matches("/^a[^b]{1000}b$/", text)) {
        return "omni: /^a[^b]{1000}b$/ must match a, a thousand x, b";
    }
    if (try matches("/^a[^b]{999}b$/", text)) {
        return "omni: /^a[^b]{999}b$/ must not match a, a thousand x, b";
    }
    if (!try matches("/^(?:ax*)+b$/", text)) {
        return "omni: /^(?:ax*)+b$/ must match a, a thousand x, b";
    }

    // A slice holds U+0000, so it is a character like any other here.
    const nul = "a\x00b";
    const lazy = "a\x00+?";
    if (try gatesays(nul, null)) |bad| {
        return bad;
    }
    if (try gatesays(lazy, OUTSIDE ++ LAZY ++ " at 3: /" ++ lazy ++ "/")) |bad| {
        return bad;
    }
    for ([_][]const u8{ "/^a\\x00b$/", "/^" ++ nul ++ "$/", "/^a.b$/" }) |want| {
        if (!try matches(want, nul)) {
            return "omni: a, U+0000, b must be matched by its escape, by itself and by a dot";
        }
    }
    if (try matches("/^a[^\\x00]b$/", nul)) {
        return "omni: /^a[^\\x00]b$/ must not match a, U+0000, b";
    }

    return null;
}

// A map built here, since the corpus reaches the reader with its keys
// already in order.
fn keyorder() anyerror!?[]const u8 {
    const one = Json{ .integer = 1 };
    const map = try omni.jmap(ALLOC, &.{
        .{ "b", one },                .{ "a", one },         .{ "\xef\xbf\xae", one },
        .{ "\xf0\x9f\x98\x80", one }, .{ "10", one },        .{ "9", one },
        .{ "\xc3\xa9", one },         .{ "e\xcc\x81", one }, .{ "Z", one },
    });
    const want = "{\"10\":1,\"9\":1,\"Z\":1,\"a\":1,\"b\":1,\"e\xcc\x81\":1,\"\xc3\xa9\":1," ++
        "\"\xf0\x9f\x98\x80\":1,\"\xef\xbf\xae\":1}";

    const got = try omni.jsonstr(ALLOC, map);
    return if (std.mem.eql(u8, want, got)) null else got;
}

fn patternsuite(io: std.Io) !void {
    try patternsection(io);
    try check(
        "an entry whose want is a pattern outside the subset fails with the gate's sentence",
        patternentryfails,
    );
    try check("pattern: matchval answers no for a pattern outside the subset", patternrefused);
    try check("pattern: equality and the form of a want come before the gate", patternform);
    try check("pattern: checkpattern answers with nothing or one sentence", patterngate);
    try check("pattern: a text held as bytes is read as UTF-16 units", patternbytes);

    const longlabel = "pattern: a long text is read in one pass";
    if (wanted(longlabel)) {
        report(longlabel, try patternlongtext(io));
    }

    try check(
        "pattern: a count and a nesting are held at their bounds whatever the digits",
        patternedges,
    );
    try check("jsonstr: the keys of a map are written in the order of their code units", keyorder);
}

// Live-object safety. A copied array or object header shares its storage,
// so a value can reach itself; a JSON spec cannot carry that, so it is
// pinned here. A parent reaches a child, and the child the parent again.
fn cyclic() !omni.Json {
    var ctx: std.json.ObjectMap = .{};
    var client: std.json.ObjectMap = .{};
    try ctx.put(ALLOC, "opname", .{ .string = "load" });
    try ctx.put(ALLOC, "client", .null);
    try client.put(ALLOC, "name", .{ .string = "client" });
    try client.put(ALLOC, "rootctx", .{ .object = ctx });
    ctx.getPtr("client").?.* = .{ .object = client };
    return .{ .object = ctx };
}

fn livesuite() !void {
    if (wanted("live jsonstr renders a cycle")) {
        const out = try omni.jsonstr(ALLOC, try cyclic());
        const ok = null != std.mem.indexOf(u8, out, "[Circular]") and
            null != std.mem.indexOf(u8, out, "\"opname\":\"load\"");
        report("live jsonstr renders a cycle", if (ok) null else out);
    }

    if (wanted("live jsonstr renders a self-holding list")) {
        var list: std.json.Array = .init(ALLOC);
        try list.append(.null);
        list.items[0] = .{ .array = list };
        const out = try omni.jsonstr(ALLOC, .{ .array = list });
        report("live jsonstr renders a self-holding list", if (std.mem.eql(u8, "[\"[Circular]\"]", out)) null else out);
    }

    if (wanted("live jsonstr renders a shared value in full")) {
        var shared: std.json.ObjectMap = .{};
        try shared.put(ALLOC, "a", .{ .integer = 1 });
        var pair: std.json.ObjectMap = .{};
        try pair.put(ALLOC, "x", .{ .object = shared });
        try pair.put(ALLOC, "y", .{ .object = shared });
        var list: std.json.Array = .init(ALLOC);
        try list.append(.{ .object = shared });
        try list.append(.{ .object = shared });
        const pairstr = try omni.jsonstr(ALLOC, .{ .object = pair });
        const liststr = try omni.jsonstr(ALLOC, .{ .array = list });
        const ok = std.mem.eql(u8, "{\"x\":{\"a\":1},\"y\":{\"a\":1}}", pairstr) and
            std.mem.eql(u8, "[{\"a\":1},{\"a\":1}]", liststr);
        report("live jsonstr renders a shared value in full", if (ok) null else pairstr);
    }
}

pub fn main(init: std.process.Init) !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    ALLOC = arena.allocator();

    var argit = std.process.Args.Iterator.init(init.minimal.args);
    _ = argit.skip();
    if (argit.next()) |first| {
        ONLY = first;
    }

    const path = try specfile(ALLOC, init.io, "fib.json");
    const runner = try omni.makeRunner(ALLOC, init.io, path, fibprovider(0));
    const pack = try runner.runner("fib", null);

    try rungroup(&pack, "basic", &FIB, .{});
    try rungroup(&pack, "seq", &FIBSEQ, .{});
    try rungroup(&pack, "range", &FIBRANGE, .{});
    try rungroup(&pack, "info", &FIBINFO, .{});
    try rungroup(&pack, "nulls", &FIBINFO, omni.Flags.nonull());
    try rungroup(&pack, "error", &FIB, .{});

    {
        const codedrunner = try omni.makeRunner(ALLOC, init.io, path, fibcodedprovider());
        const codedpack = try codedrunner.runner("fib", null);
        try rungroup(&codedpack, "errcode", &FIB, .{});
    }
    try rungroup(&pack, "match", &FIB, .{});
    try rungroup(&pack, "matchinfo", &FIBINFO, .{});
    try rungroup(&pack, "client", &FIB, .{});
    try rungroup(&pack, "context", &FIBCTX, .{});
    try checkargssubject();

    try expectfail("detects wrong result", "wrongout", &FIB);
    try expectfail("detects missing error", "wrongerr", &FIB);
    try expectfail("detects failed match", "wrongmatch", &FIB);
    try expectfail("detects absent key", "missing", &FIBINFO);
    try expectfail("a concrete match leaf does not match a missing key", "matchabsent", &FIBINFO);
    try expectfail("__UNDEF__ does not match a present null", "undefonnull", &FIBINFO);
    try expectfail("__UNDEF__ does not match its own literal", "wrongundef", &FIBUNDEFLIT);
    try expectfail("__NULL__ does not match an absent key", "nullonabsent", &FIBINFO);
    try expectfail("an empty-string match leaf is not a wildcard", "emptystr", &FIBINFO);

    try expectloadfail("rejects an unsupported spec version", specversion99, error.UnsupportedSpecVersion);
    try expectloadfail("rejects an unknown required capability", specrequiresunknown, error.UnsupportedCapability);
    try expectloadfail("rejects a malformed version block", specversionmalformed, error.MalformedOmniVersion);
    try checknullomni();

    try expectsetfail(
        "strict: an unknown entry field fails instead of passing vacuously",
        specunknownfield,
        "g",
        &FIBINFO,
        "unknown entry field: matches",
    );
    try expectsetfail(
        "strict: more than one of in, args, ctx fails",
        specmultiargsources,
        "g",
        &FIB,
        "more than one of in, args, ctx",
    );
    try expectsetfail("strict: err together with out fails", specerrandout, "g", &FIB, "both err and out");
    try expectsetfail(
        "strict: a null id fails even under null-normalisation",
        specnullid,
        "g",
        &FIB,
        "entry id is not a string",
    );
    try expectsetfail("strict: an empty set fails unless marked empty", specemptysets, "g", &FIB, "empty test set");
    try expectsetpass("strict: an empty set marked empty: true passes", specemptysets, "h", &FIB);
    try expectsetpass("a legacy spec (no OMNI block) stays lenient", speclegacyunknownfield, "g", &FIB);

    try checkmessage();
    try checknan();
    try checknumstr();
    try checkrange(init.io);
    try check("a subject may hand back a number that std.json keeps as text", keptnumbers);
    try extsuite(init.io);
    try patternsuite(init.io);
    try livesuite();

    std.debug.print("\n{d} passed, {d} failed\n", .{ PASSCOUNT, FAILCOUNT });

    std.process.exit(if (0 == FAILCOUNT) 0 else 1);
}
