// Live-object safety: a runner driven with live values rather than pure
// JSON meets cyclic values and error-shaped maps, which no JSON spec can
// carry, so these are pinned here rather than in the shared corpus.

using System;
using System.Collections.Generic;
using Voxgig.Omni;

internal static partial class Program
{
    // A parent that reaches a child, and a child that reaches the parent again.
    private static IDictionary<string, object> Cyclic()
    {
        var client = (IDictionary<string, object>)Map("name", "client");
        var ctx = (IDictionary<string, object>)Map("client", client, "opname", "load");
        client["rootctx"] = ctx;
        return ctx;
    }

    private static void Same(object want, object got)
    {
        if (!Equals(want, got))
        {
            throw new InvalidOperationException("expected " + want + ", got " + got);
        }
    }

    private static void LiveSuite()
    {
        var entry = (IDictionary<string, object>)Map();

        TestCase("live match reads a cyclic base", () =>
            Runner.Match(new Flags(), 0, entry, Map("opname", "load"), Cyclic()));

        TestCase("live match still fails a mismatch on a cyclic base", () =>
        {
            try
            {
                Runner.Match(new Flags(), 0, entry, Map("opname", "save"), Cyclic());
            }
            catch (OmniError)
            {
                return;
            }
            throw new InvalidOperationException("a mismatch passed");
        });

        TestCase("live jsonstr renders a cycle", () =>
        {
            string out_ = Util.JsonStr(Cyclic());
            Same(true, out_.Contains("[Circular]"));
            Same(true, out_.Contains("\"opname\":\"load\""));
        });

        TestCase("live jsonstr renders a shared value in full", () =>
        {
            object shared = Map("a", 1.0);
            Same("{\"x\":{\"a\":1},\"y\":{\"a\":1}}", Util.JsonStr(Map("x", shared, "y", shared)));
            Same("[{\"a\":1},{\"a\":1}]", Util.JsonStr(List(shared, shared)));
        });

        TestCase("live errify keeps an error-shaped map", () =>
        {
            var out_ = Runner.Errify(Map("name", "HttpError", "message", "not found", "status", 404.0));
            Same("HttpError", out_["name"]);
            Same("not found", out_["message"]);
            Same(404.0, out_["status"]);
        });

        TestCase("live errify is unchanged for an exception and a bare value", () =>
        {
            var err = Runner.Errify(new ArgumentException("bad input"));
            Same("ArgumentException", err["name"]);
            Same("bad input", err["message"]);
            var str = Runner.Errify("plain string");
            Same("Error", str["name"]);
            Same("plain string", str["message"]);
        });
    }
}
