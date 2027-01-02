// What the corpus cannot hold about a /pattern/ want: how MatchVal raises
// for a source outside the subset, half of a character past the BMP, the
// edges of a count, a time limit of the process, and the order of a map
// built in code.

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using Voxgig.Omni;

internal static partial class Program
{
    private const string OUTSIDE = "pattern outside the subset: ";
    private const string LAZY = OUTSIDE + "a lazy quantifier (the greedy one matches the same texts) at 2: /a+?/";
    private const string HALF = OUTSIDE + "half of a character past the BMP at ";

    private const string HIGH = "\ud83d";
    private const string LOW = "\ude00";

    private static string Shown(string text) =>
        null == text ? "null" : text.Length <= 80 ? text : text.Substring(0, 80) + "...";

    private static void ExpectFound(object want, object text, bool expected)
    {
        if (expected != Runner.MatchVal(want, text))
        {
            throw new InvalidOperationException("omni: expected MatchVal(" + Shown(Util.JsonStr(want)) + ", " +
                Shown(Util.JsonStr(text)) + ") to be " + (expected ? "true" : "false"));
        }
    }

    private static void ExpectGate(string source, string expected)
    {
        string got = Runner.CheckPattern(source);
        if (expected != got)
        {
            throw new InvalidOperationException("omni: CheckPattern(" + Shown(source) + ") gave: " + Shown(got));
        }
    }

    private static string Nest(string open, int depth) =>
        string.Concat(Enumerable.Repeat(open, depth)) + "a" + new string(')', depth);

    // The argument that has this program run TimeLimit, and nothing else.
    private const string TIMELIMIT = "--timelimit";

    private static void TimeLimit()
    {
        AppDomain.CurrentDomain.SetData("REGEX_DEFAULT_MATCH_TIMEOUT", TimeSpan.FromMilliseconds(10));
        string text = new string('a', 40) + "b";
        const string want = "/^(a|aa)+$/";
        const string refused = "pattern the engine refuses: " + want;
        Subject subject = args =>
        {
            double n = (double)args[0];
            return n < 0 ? throw new InvalidOperationException(text) : 0 == n ? text : args[0];
        };

        RefusesWith(() => Runner.MatchVal(want, text), "omni: " + refused);

        RunPack W = ExtRunner(V1(List("wait"),
            Map("in", -1.0, "err", want),
            Map("in", -1.0, "err", true, "match", Map("err", Map("message", want))),
            Map("in", 0.0, "match", Map("out", want)),
            Map("in", -1.0, "err", want, "wait", Map("cause", "engine#1")),
            Map("in", 1.0, "out", 1.0)));
        string Entry(int index, string entry) =>
            "omni: fib[" + index + "]: " + refused + "\n  entry:    " + entry;
        string first = Entry(0, "{\"err\":\"" + want + "\",\"in\":-1,\"out\":\"__NULL__\"}");
        RefusesWith(() => W.RunSetFlags(W.Set("g"), new Flags { All = true }, subject),
            "omni: fib: 3 of 5 entries failed\n" + first + "\n" +
            Entry(1, "{\"err\":true,\"in\":-1,\"match\":{\"err\":{\"message\":\"" + want +
                "\"}},\"out\":\"__NULL__\"}") + "\n" +
            Entry(2, "{\"in\":0,\"match\":{\"out\":\"" + want + "\"},\"out\":\"__NULL__\"}"));
        RefusesWith(() => W.RunSet(W.Set("g"), subject), first);
    }

    private static void PatternSuite()
    {
        TestCase("pattern: MatchVal raises on a pattern outside the subset", () =>
        {
            RefusesWith(() => Runner.MatchVal("/a+?/", "aa"), "omni: " + LAZY);
            RefusesWith(() => Runner.MatchVal("/a{,3}/", "a{,3}"),
                "omni: " + OUTSIDE + @"a { that opens no count (write \{) at 1: /a{,3}/");
        });

        // Regex reads the limit once, before the first pattern of a process.
        TestCase("pattern: a text that Regex gives up on fails its entry, and the run goes on", () =>
        {
            var start = new ProcessStartInfo(Environment.ProcessPath, TIMELIMIT) { RedirectStandardError = true };
            using Process run = Process.Start(start);
            string said = run.StandardError.ReadToEnd();
            run.WaitForExit();
            if (0 != run.ExitCode)
            {
                throw new InvalidOperationException("omni: under a time limit: " + said);
            }
        });

        TestCase("pattern: equality and the form of a want come before the gate", () =>
        {
            ExpectFound("/a+?/", "/a+?/", true);
            ExpectFound("a+?", "xA+?x", true);
            ExpectFound("/a\n+?/", "x/A\n+?/x", true);
            ExpectFound("/a\r+?/", "x/A\r+?/x", true);
            ExpectFound("/a\u2028+?/", "x/A\u2028+?/x", true);
            ExpectFound("/a\u2029+?/", "x/A\u2029+?/x", true);
            ExpectFound("//", "a//b", true);
        });

        TestCase("pattern: a want that is a mark stands for null, and is no text", () =>
        {
            foreach (object want in new object[] { "__NULL__", "__UNDEF__", null, Absent.Mark })
            {
                foreach (object value in new object[] { null, Absent.Mark, "__NULL__" })
                {
                    ExpectFound(want, value, true);
                }
                foreach (object value in new object[] { "", "null", "a __null__ b", "a __undef__ b", 0.0, false })
                {
                    ExpectFound(want, value, false);
                }
            }
            ExpectFound(null, "__UNDEF__", false);
        });

        TestCase("pattern: CheckPattern answers with null or one sentence", () =>
        {
            ExpectGate("a+", null);
            ExpectGate("a+?", LAZY);
            ExpectGate("", OUTSIDE + "an empty pattern at 0: //");
        });

        TestCase("pattern: half of a character past the BMP is outside, wherever it stands", () =>
        {
            ExpectGate(HIGH, HALF + "0: /" + HIGH + "/");
            ExpectGate(LOW, HALF + "0: /" + LOW + "/");
            ExpectGate("a" + LOW, HALF + "1: /a" + LOW + "/");
            ExpectGate(LOW + HIGH, HALF + "0: /" + LOW + HIGH + "/");
            ExpectGate("\\" + HIGH, HALF + "1: /\\" + HIGH + "/");
            ExpectGate("[" + HIGH + "]", HALF + "1: /[" + HIGH + "]/");
            ExpectGate("a" + HIGH + "+", HALF + "1: /a" + HIGH + "+/");
            ExpectGate(@"\ud83d", HALF + @"0: /\ud83d/");
            ExpectGate(@"\ud83d\ude00", HALF + @"0: /\ud83d\ude00/");

            ExpectGate("(?:" + HIGH + LOW + ")+", null);
            ExpectGate(HIGH + LOW + "+", OUTSIDE +
                "a quantifier on a character past the BMP (group it) at 2: /" + HIGH + LOW + "+/");
            ExpectGate("[" + HIGH + LOW + "]", OUTSIDE +
                "a character past the BMP in a class at 1: /[" + HIGH + LOW + "]/");
            ExpectGate("a\\" + HIGH + LOW, OUTSIDE + "the escape \\" + HIGH + LOW + " at 1: /a\\" + HIGH + LOW + "/");
        });

        TestCase("pattern: half of a character past the BMP in a text is a unit like any other", () =>
        {
            var rows = new (string Want, string Text, bool Found)[]
            {
                ("/^.$/", HIGH, true), ("/^.$/", LOW, true), ("/^..$/", HIGH + LOW, true),
                ("/^.$/", HIGH + LOW, false), ("/^..$/", LOW + HIGH, true), ("/^[^a]$/", HIGH, true),
                (@"/^\W$/", LOW, true), (@"/^\w$/", LOW, false), (@"/^\S$/", HIGH, true),
                ("/a.b/", "a" + HIGH + "b", true), ("/^a.b$/", "a" + HIGH + LOW + "b", false),
                (@"/\bx/", HIGH + "x", true), (@"/^\D\D$/", LOW + LOW, true), ("x", HIGH + "X" + LOW, true),
                (HIGH, HIGH, true), (HIGH, "a" + HIGH + "b", true),
            };
            foreach (var row in rows)
            {
                ExpectFound(row.Want, row.Text, row.Found);
            }
            RefusesWith(() => Runner.MatchVal("/" + HIGH + "/", "a" + HIGH), "omni: " + HALF + "0: /" + HIGH + "/");
        });

        TestCase("pattern: a count and a nesting are held at their bounds, whatever the digits", () =>
        {
            foreach (string source in new[]
            {
                "a{0999}", "a{1000}", "a{0,1000}", "a{1000,}", "((a{10}){10}){10}", "(a{0}){1000}",
                "(a{1000}){0}", "(a?){1000}", "(a{1000})*", @"\xff", @"\uffff", @"\u0000", @"[\x00-\uffff]",
                @"\ud7ff\ue000",
            })
            {
                ExpectGate(source, null);
            }
            foreach (string source in new[]
            {
                "a{1001}", "a{01000}", "a{1000,1001}", "a{4294967297}", "a{18446744073709551617}",
                "a{99999999999999999999}",
            })
            {
                ExpectGate(source, OUTSIDE + "a count past 1000 at 1: /" + source + "/");
            }
            ExpectGate("a{2,1}", OUTSIDE + "a count out of order at 1: /a{2,1}/");
            foreach (string source in new[] { "((a{10}){10}){11}", "(a{2}){501}" })
            {
                ExpectGate(source, OUTSIDE + "counts that multiply past 1000 at 0: /" + source + "/");
            }

            ExpectGate(Nest("(", 50), null);
            ExpectGate(Nest("(?:", 50), null);
            ExpectGate(Nest("(", 51), OUTSIDE + "groups nested past 50 at 50: /" + Nest("(", 51) + "/");

            string many = new string('a', 70000);
            ExpectGate(many + "b", null);
            ExpectGate(many + "+?", OUTSIDE +
                "a lazy quantifier (the greedy one matches the same texts) at 70001: /" + many + "+?/");
        });

        TestCase("pattern: a text of a thousand units, the empty text and a count at its bound are matched", () =>
        {
            string text = "a" + new string('x', 1000) + "b";
            ExpectFound("/^a[^b]{1000}b$/", text, true);
            ExpectFound("/^a[^b]{999}b$/", text, false);
            ExpectFound("/^(?:ax*)+b$/", text, true);
            ExpectFound("/^(?:x{10}){100}$/", new string('x', 1000), true);
            ExpectFound("/^(?:x{10}){100}$/", new string('x', 999), false);
            ExpectFound("/^$/", "", true);
            ExpectFound("/a/", "", false);
            ExpectFound(@"/^\x00\uffff$/", "\0\uffff", true);
        });

        TestCase("keys: JsonStr writes the keys of a map in the order of their code units", () =>
        {
            var map = new Dictionary<string, object>();
            foreach (string key in new[] { "b", "a", "\uffee", HIGH + LOW, "10", "9", "\u00e9", "e\u0301", "Z" })
            {
                map[key] = 1.0;
            }
            string expected = "{\"10\":1,\"9\":1,\"Z\":1,\"a\":1,\"b\":1,\"e\u0301\":1,\"\u00e9\":1,\"" +
                HIGH + LOW + "\":1,\"\uffee\":1}";
            string got = Util.JsonStr(map);
            if (expected != got)
            {
                throw new InvalidOperationException("omni: JsonStr wrote " + got);
            }
        });
    }
}
