// The capability suite: spec/ext.json requires ctxargs, fn and wait, and
// every port that carries them runs it, beside the runner flag `all`.

using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.RegularExpressions;
using Voxgig.Omni;
using Voxgig.Omni.Test;

internal static partial class Program
{
    // The ctxargs subject: the context comes first, and must arrive
    // contextified with its client attached.
    private static readonly Subject FIBSHIFTED = args =>
    {
        var ctx = args[0] as IDictionary<string, object>;
        if (null == ctx || !"CTX".Equals(ctx.ContainsKey("mark") ? ctx["mark"] : null) ||
            !ctx.ContainsKey("client") || null == ctx["client"])
        {
            throw new ArgumentException("fib: context not delivered");
        }
        double shift = Util.ToNum(ctx["shift"]);
        return Fib.FibRange(Util.ToNum(args[1]) + shift, Util.ToNum(args[2]) + shift);
    };

    // The pattern pins reach MatchVal and CheckPattern through these
    // subjects, which count their calls so that the suite can tell a
    // skipped entry.
    private static int patterncalls;

    private static readonly Subject MATCHVAL = args =>
    {
        patterncalls++;
        return Runner.MatchVal(args[0], args[1]);
    };

    private static readonly Subject CHECKPATTERN = args =>
    {
        patterncalls++;
        return Runner.CheckPattern((string)args[0]) ?? "";
    };

    private static int PatternEntries(object val)
    {
        if (val is IList<object> list)
        {
            return list.Sum(PatternEntries);
        }
        if (!(val is IDictionary<string, object> map))
        {
            return 0;
        }
        object fn = map.ContainsKey("fn") ? map["fn"] : null;
        int own = "matchval".Equals(fn) || "checkpattern".Equals(fn) ? 1 : 0;
        return own + map.Values.Sum(PatternEntries);
    }

    private static RunPack ExtRunner(object spec) => Runner.MakeRunner(spec, FibProvider(0)).Run("fib");

    private static object V1(IList<object> requires, params object[] set) =>
        Map("OMNI", Map("version", 1.0, "requires", requires), "fib", Map("g", Map("set", List(set))));

    private static void Refuses(Action run, string pattern)
    {
        try
        {
            run();
        }
        catch (OmniError err)
        {
            if (!Regex.IsMatch(err.Message, pattern, RegexOptions.Singleline))
            {
                throw new InvalidOperationException("omni: message does not match [" + pattern + "]: " + err.Message);
            }
            return;
        }

        throw new InvalidOperationException("omni: expected OmniError matching: " + pattern);
    }

    private static void RefusesWith(Action run, string message)
    {
        try
        {
            run();
        }
        catch (OmniError err)
        {
            if (message != err.Message)
            {
                throw new InvalidOperationException("omni: expected the message [" + message + "], got: " + err.Message);
            }
            return;
        }

        throw new InvalidOperationException("omni: expected OmniError with the message: " + message);
    }

    private static IDictionary<string, object> WaitFlag(string id, string cause) =>
        Map(id, Map("cause", cause));

    private static void ExtSuite()
    {
        TestCase("ext capabilities", () =>
        {
            foreach (string cap in new[] { "ctxargs", "fn", "wait" })
            {
                if (!Runner.CAPABILITIES.Contains(cap))
                {
                    throw new InvalidOperationException("omni: missing capability: " + cap);
                }
            }
        });

        RunPack R = Runner.MakeRunner(SpecFile("ext.json"), FibProvider(0)).Run("fib");

        TestCase("ext ctxargs", () => R.RunSet(R.Set("ctxargs"), FIBSHIFTED));
        TestCase("ext fn", () => R.RunSet(R.Set("fn"), FIB));
        TestCase("ext wait", () => R.RunSet(R.Set("wait"), FIB));

        TestCase("ext pattern", () =>
        {
            RunPack P = Runner.MakeRunner(SpecFile("ext.json"), FibProvider(0)).Run("pattern");
            patterncalls = 0;
            foreach (string group in ((IDictionary<string, object>)P.Spec).Keys)
            {
                P.RunSetFlags(P.Set(group), new Flags { Name = "pattern." + group });
            }
            int entries = PatternEntries(Runner.LoadSpec(SpecFile("ext.json")));
            if (0 == entries || entries != patterncalls)
            {
                throw new InvalidOperationException(
                    "omni: the pattern subjects ran " + patterncalls + " times for " + entries + " entries");
            }
        });

        TestCase("a waiting entry that passes fails the set", () =>
        {
            RunPack W = ExtRunner(V1(List("wait"), Map("in", 5.0, "out", 5.0, "wait", Map("cause", "gone#1"))));
            Refuses(() => W.RunSet(W.Set("g"), FIB), @"\[0\]: stale wait: gone#1");
        });

        TestCase("the wait flag holds an entry by id", () =>
        {
            RunPack W = ExtRunner(V1(List(), Map("id", "a", "in", 6.0, "out", 9.0), Map("in", 7.0, "out", 13.0)));
            W.RunSetFlags(W.Set("g"), new Flags { Wait = WaitFlag("a", "flag#1") }, FIB);
        });

        TestCase("the wait flag fails when its entry passes", () =>
        {
            RunPack W = ExtRunner(V1(List(), Map("id", "a", "in", 6.0, "out", 8.0)));
            Refuses(() => W.RunSetFlags(W.Set("g"), new Flags { Wait = WaitFlag("a", "flag#1") }, FIB),
                "stale wait: flag#1");
        });

        TestCase("the wait flag must name an entry", () =>
        {
            RunPack W = ExtRunner(V1(List(), Map("id", "a", "in", 6.0, "out", 8.0)));
            Refuses(() => W.RunSetFlags(W.Set("g"), new Flags { Wait = WaitFlag("zz", "c") }, FIB),
                "wait names no entry: zz");
        });

        TestCase("a wait needs a cause", () =>
        {
            RunPack W = ExtRunner(V1(List("wait"), Map("in", 6.0, "out", 9.0, "wait", Map())));
            Refuses(() => W.RunSet(W.Set("g"), FIB), "entry wait has no cause");
        });

        TestCase("wait and fn are unknown fields unless required", () =>
        {
            RunPack W = ExtRunner(V1(List(), Map("in", 6.0, "out", 9.0, "wait", Map("cause", "c"))));
            Refuses(() => W.RunSet(W.Set("g"), FIB), "unknown entry field: wait");
            RunPack F = ExtRunner(V1(List(), Map("fn", "fib", "in", 6.0, "out", 8.0)));
            Refuses(() => F.RunSet(F.Set("g"), FIB), "unknown entry field: fn");
        });

        TestCase("an unknown fn is a spec error", () =>
        {
            RunPack W = ExtRunner(V1(List("fn"), Map("fn", "nope", "in", 6.0, "out", 8.0)));
            Refuses(() => W.RunSet(W.Set("g"), FIB), "unknown fn: nope");
        });

        TestCase("ctx with args needs ctxargs, and never takes in", () =>
        {
            RunPack N = ExtRunner(V1(List(), Map("ctx", Map("shift", 0.0), "args", List(0.0, 1.0), "out", List(0.0, 1.0))));
            Refuses(() => N.RunSet(N.Set("g"), FIBSHIFTED), "more than one of in, args, ctx");
            RunPack I = ExtRunner(V1(List("ctxargs"), Map("in", 1.0, "ctx", Map("shift", 0.0), "out", List(0.0))));
            Refuses(() => I.RunSet(I.Set("g"), FIBSHIFTED), "entry has in beside args or ctx");
        });

        TestCase("a legacy spec ignores fn and wait", () =>
        {
            RunPack W = ExtRunner(Map("fib", Map("g", Map("set", List(
                Map("in", 6.0, "out", 8.0, "fn", "nope", "wait", Map("cause", "c")))))));
            W.RunSet(W.Set("g"), FIB);
        });

        TestCase("a raising hook is the entry's error, not the set's", () =>
        {
            var provider = new Provider
            {
                SubjectFor = _ => FIB,
                Contextify = _ => throw new InvalidOperationException("contextify boom"),
            };
            RunPack E = Runner.MakeRunner(V1(List(), Map("ctx", Map("n", 6.0), "err", "contextify boom")), provider).Run("fib");
            E.RunSet(E.Set("g"), FIB);
            RunPack U = Runner.MakeRunner(V1(List(), Map("ctx", Map("n", 6.0), "out", 8.0)), provider).Run("fib");
            Refuses(() => U.RunSet(U.Set("g"), FIB), @"\[0\]: unexpected error\n\s+actual:\s+contextify boom");
            RunPack W = Runner.MakeRunner(V1(List("wait"),
                Map("ctx", Map("n", 6.0), "out", 8.0, "wait", Map("cause", "hook#1"))), provider).Run("fib");
            W.RunSet(W.Set("g"), FIB);
            RunPack F = Runner.MakeRunner(V1(List("fn"), Map("fn", "boom", "in", 6.0, "err", "subject boom")), new Provider
            {
                SubjectFor = name => "boom" == name ? throw new InvalidOperationException("subject boom") : FIB,
            }).Run("fib");
            F.RunSet(F.Set("g"), FIB);
        });

        TestCase("a waiting entry holds a hook's error raised before the subject starts", () =>
        {
            var provider = new Provider
            {
                SubjectFor = name => "boom" == name ? throw new InvalidOperationException("subject boom")
                    : "fib" == name ? FIB : null,
            };
            RunPack H = Runner.MakeRunner(V1(List("fn", "wait"),
                Map("fn", "boom", "in", 6.0, "out", 8.0, "wait", Map("cause", "hook#2"))), provider).Run("fib");
            H.RunSet(H.Set("g"), FIB);
            RunPack S = Runner.MakeRunner(V1(List("fn", "wait"),
                Map("fn", "boom", "in", 6.0, "err", "subject boom", "wait", Map("cause", "hook#3"))), provider).Run("fib");
            Refuses(() => S.RunSet(S.Set("g"), FIB), @"\[0\]: stale wait: hook#3");
        });

        TestCase("fn needs no default subject, but an entry without fn does", () =>
        {
            var provider = new Provider { SubjectFor = name => "fibx" == name ? FIB : null };
            RunPack R = Runner.MakeRunner(V1(List("fn"), Map("fn", "fibx", "in", 6.0, "out", 8.0)), provider).Run("fib");
            R.RunSet(R.Set("g"));
            RunPack N = Runner.MakeRunner(V1(List("fn"),
                Map("fn", "fibx", "in", 6.0, "out", 8.0), Map("in", 6.0, "out", 8.0)), provider).Run("fib");
            Refuses(() => N.RunSet(N.Set("g")), "^omni: no test subject for: fib$");
            RunPack L = Runner.MakeRunner(V1(List(), Map("in", 6.0, "out", 8.0)), provider).Run("fib");
            Refuses(() => L.RunSet(L.Set("g")), "^omni: no test subject for: fib$");
        });

        TestCase("a wait is found by an id the entry owns, never an inherited one", () =>
        {
            RunPack W = ExtRunner(V1(List(),
                Map("id", "constructor", "in", 6.0, "out", 8.0), Map("id", "toString", "in", 7.0, "out", 13.0)));
            W.RunSet(W.Set("g"), FIB);
            W.RunSetFlags(W.Set("g"), new Flags { Wait = Map() }, FIB);
        });

        TestCase("all reports every failure at once", () =>
        {
            RunPack W = ExtRunner(V1(List(),
                Map("in", 5.0, "out", 6.0), Map("in", 6.0, "out", 8.0), Map("in", 7.0, "out", 14.0)));
            Refuses(() => W.RunSetFlags(W.Set("g"), new Flags { All = true }, FIB),
                @"^omni: fib: 2 of 3 entries failed\n.*fib\[0\]: result mismatch.*fib\[2\]: result mismatch");
            Refuses(() => W.RunSet(W.Set("g"), FIB), @"^omni: fib\[0\]: result mismatch");
        });

        TestCase("an entry whose want is a pattern outside the subset fails, with the gate's sentence", () =>
        {
            RunPack W = ExtRunner(V1(List(),
                Map("in", -3.0, "err", "/index+?/"),
                Map("in", 5.0, "out", 5.0, "match", Map("out", "/5{,2}/")),
                Map("in", 6.0, "out", 8.0)));
            string lazy = "omni: fib[0]: " + OUTSIDE +
                "a lazy quantifier (the greedy one matches the same texts) at 6: /index+?/\n" +
                "  entry:    {\"err\":\"/index+?/\",\"in\":-3,\"out\":\"__NULL__\"}";
            string count = "omni: fib[1]: " + OUTSIDE + @"a { that opens no count (write \{) at 1: /5{,2}/" + "\n" +
                "  entry:    {\"in\":5,\"match\":{\"out\":\"/5{,2}/\"},\"out\":5}";
            RefusesWith(() => W.RunSetFlags(W.Set("g"), new Flags { All = true }, FIB),
                "omni: fib: 2 of 3 entries failed\n" + lazy + "\n" + count);
            RefusesWith(() => W.RunSet(W.Set("g"), FIB), lazy);
        });
    }
}
