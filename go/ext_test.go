// RUN: go test -run 'TestExt' ./...
//
// The capability suite: spec/ext.json requires ctxargs, fn and wait, and
// every port that carries them runs it, beside the runner flag `all`.

package omni_test

import (
	"regexp"
	"slices"
	"sort"
	"testing"

	omni "github.com/voxgig/omni/go"
	"github.com/voxgig/omni/go/fib"
)

// The pattern pins reach MatchVal and CheckPattern through these subjects,
// which count their calls so that the suite can tell a skipped entry.
var patterncalls = 0

var MATCHVAL = omni.Subject(func(args ...any) (any, error) {
	patterncalls++
	return omni.MatchVal(args[0], args[1]), nil
})

var CHECKPATTERN = omni.Subject(func(args ...any) (any, error) {
	patterncalls++
	source, _ := args[0].(string)
	return omni.CheckPattern(source), nil
})

func patternentries(val any) int {
	count := 0
	switch node := val.(type) {
	case map[string]any:
		if "matchval" == node["fn"] || "checkpattern" == node["fn"] {
			count++
		}
		for _, kid := range node {
			count += patternentries(kid)
		}
	case []any:
		for _, kid := range node {
			count += patternentries(kid)
		}
	}
	return count
}

func extprovider() *omni.Provider {
	subjects := map[string]omni.Subject{
		"fib": FIB, "fibseq": FIBSEQ, "fibrange": FIBRANGE, "fibinfo": FIBINFO,
		"matchval": MATCHVAL, "checkpattern": CHECKPATTERN,
	}
	return &omni.Provider{
		Subject: func(name string) omni.Subject { return subjects[name] },
		Contextify: func(val any) any {
			base, is := val.(map[string]any)
			if !is {
				return val
			}
			out := make(map[string]any, len(base)+1)
			for key, entry := range base {
				out[key] = entry
			}
			out["mark"] = "CTX"
			return out
		},
	}
}

// The ctxargs subject: the context comes first, and must arrive
// contextified with its client attached.
var FIBSHIFTED = omni.Subject(func(args ...any) (any, error) {
	ctx, _ := args[0].(map[string]any)
	if "CTX" != ctx["mark"] || nil == ctx["client"] {
		return nil, &fibfault{"fib: context not delivered"}
	}
	shift, _ := omni.ToNum(ctx["shift"])
	start, _ := omni.ToNum(args[1])
	end, _ := omni.ToNum(args[2])
	return fib.FibRange(start+shift, end+shift)
})

type fibfault struct{ msg string }

func (fault *fibfault) Error() string { return fault.msg }

func extrunner(t *testing.T, spec any) *omni.RunPack {
	t.Helper()
	return providerrunner(t, spec, extprovider())
}

func providerrunner(t *testing.T, spec any, provider *omni.Provider) *omni.RunPack {
	t.Helper()
	return sectionrunner(t, spec, provider, "fib")
}

func sectionrunner(t *testing.T, spec any, provider *omni.Provider, section string) *omni.RunPack {
	t.Helper()
	runner, err := omni.MakeRunner(spec, provider)
	if nil != err {
		t.Fatalf("omni: %v", err)
	}
	pack, err := runner(section, nil)
	if nil != err {
		t.Fatalf("omni: %v", err)
	}
	return pack
}

func refuses(t *testing.T, err error, pattern string) {
	t.Helper()
	if nil == err || !omni.IsOmniError(err) || !regexp.MustCompile(pattern).MatchString(err.Error()) {
		t.Fatalf("expected an OmniError matching %q, got: %v", pattern, err)
	}
}

func v1(requires []any, set []any) any {
	return map[string]any{
		"OMNI": map[string]any{"version": 1.0, "requires": requires},
		"fib":  map[string]any{"g": map[string]any{"set": set}},
	}
}

func entry(fields ...any) map[string]any {
	out := map[string]any{}
	for i := 0; i < len(fields); i += 2 {
		out[fields[i].(string)] = fields[i+1]
	}
	return out
}

func TestExt(t *testing.T) {
	R := extrunner(t, specfile(t, "ext.json"))

	t.Run("capabilities", func(t *testing.T) {
		for _, cap := range []string{"ctxargs", "fn", "wait"} {
			if !slices.Contains(omni.CAPABILITIES, cap) {
				t.Fatalf("missing capability: %s", cap)
			}
		}
	})

	for _, group := range []struct {
		name    string
		subject omni.Subject
	}{{"ctxargs", FIBSHIFTED}, {"fn", FIB}, {"wait", FIB}} {
		t.Run(group.name, func(t *testing.T) {
			if err := R.RunSet(R.Set(group.name), group.subject); nil != err {
				t.Fatal(err)
			}
		})
	}

	t.Run("pattern", func(t *testing.T) {
		P := sectionrunner(t, specfile(t, "ext.json"), extprovider(), "pattern")
		groups, _ := P.Spec.(map[string]any)
		names := make([]string, 0, len(groups))
		for name := range groups {
			names = append(names, name)
		}
		sort.Strings(names)

		patterncalls = 0
		for _, name := range names {
			t.Run(name, func(t *testing.T) {
				if err := P.RunSet(P.Set(name), nil); nil != err {
					t.Fatal(err)
				}
			})
		}

		spec, err := omni.LoadSpec(specfile(t, "ext.json"))
		if nil != err {
			t.Fatal(err)
		}
		if entries := patternentries(spec); 0 == entries || entries != patterncalls {
			t.Fatalf("the pattern subjects ran %d times for %d entries", patterncalls, entries)
		}
	})
}

func TestExtRunner(t *testing.T) {
	g := func(R *omni.RunPack) any { return R.Set("g") }

	t.Run("a waiting entry that passes fails the set", func(t *testing.T) {
		R := extrunner(t, v1([]any{"wait"}, []any{
			entry("in", 5.0, "out", 5.0, "wait", map[string]any{"cause": "gone#1"})}))
		refuses(t, R.RunSet(g(R), FIB), `\[0\]: stale wait: gone#1`)
	})

	t.Run("the wait flag holds an entry by id", func(t *testing.T) {
		R := extrunner(t, v1([]any{}, []any{
			entry("id", "a", "in", 6.0, "out", 9.0), entry("in", 7.0, "out", 13.0)}))
		flags := omni.Flags{"wait": map[string]any{"a": map[string]any{"cause": "flag#1"}}}
		if err := R.RunSetFlags(g(R), flags, FIB); nil != err {
			t.Fatal(err)
		}
	})

	t.Run("the wait flag fails when its entry passes", func(t *testing.T) {
		R := extrunner(t, v1([]any{}, []any{entry("id", "a", "in", 6.0, "out", 8.0)}))
		flags := omni.Flags{"wait": map[string]any{"a": map[string]any{"cause": "flag#1"}}}
		refuses(t, R.RunSetFlags(g(R), flags, FIB), `stale wait: flag#1`)
	})

	t.Run("the wait flag must name an entry", func(t *testing.T) {
		R := extrunner(t, v1([]any{}, []any{entry("id", "a", "in", 6.0, "out", 8.0)}))
		flags := omni.Flags{"wait": map[string]any{"zz": map[string]any{"cause": "c"}}}
		refuses(t, R.RunSetFlags(g(R), flags, FIB), `wait names no entry: zz`)
	})

	t.Run("a wait needs a cause", func(t *testing.T) {
		R := extrunner(t, v1([]any{"wait"}, []any{
			entry("in", 6.0, "out", 9.0, "wait", map[string]any{})}))
		refuses(t, R.RunSet(g(R), FIB), `entry wait has no cause`)
	})

	t.Run("wait and fn are unknown fields unless required", func(t *testing.T) {
		W := extrunner(t, v1([]any{}, []any{
			entry("in", 6.0, "out", 9.0, "wait", map[string]any{"cause": "c"})}))
		refuses(t, W.RunSet(g(W), FIB), `unknown entry field: wait`)
		F := extrunner(t, v1([]any{}, []any{entry("fn", "fib", "in", 6.0, "out", 8.0)}))
		refuses(t, F.RunSet(g(F), FIB), `unknown entry field: fn`)
	})

	t.Run("an unknown fn is a spec error", func(t *testing.T) {
		R := extrunner(t, v1([]any{"fn"}, []any{entry("fn", "nope", "in", 6.0, "out", 8.0)}))
		refuses(t, R.RunSet(g(R), FIB), `unknown fn: nope`)
	})

	t.Run("ctx with args needs ctxargs, and never takes in", func(t *testing.T) {
		N := extrunner(t, v1([]any{}, []any{
			entry("ctx", map[string]any{"shift": 0.0}, "args", []any{0.0, 1.0}, "out", []any{0.0, 1.0})}))
		refuses(t, N.RunSet(g(N), FIBSHIFTED), `more than one of in, args, ctx`)
		I := extrunner(t, v1([]any{"ctxargs"}, []any{
			entry("in", 1.0, "ctx", map[string]any{"shift": 0.0}, "out", []any{0.0})}))
		refuses(t, I.RunSet(g(I), FIBSHIFTED), `entry has in beside args or ctx`)
	})

	t.Run("a legacy spec ignores fn and wait", func(t *testing.T) {
		R := extrunner(t, map[string]any{"fib": map[string]any{"g": map[string]any{"set": []any{
			entry("in", 6.0, "out", 8.0, "fn", "nope", "wait", map[string]any{"cause": "c"})}}}})
		if err := R.RunSet(g(R), FIB); nil != err {
			t.Fatal(err)
		}
	})

	t.Run("fn needs no default subject, but an entry without fn does", func(t *testing.T) {
		provider := &omni.Provider{Subject: func(name string) omni.Subject {
			if "fibx" == name {
				return FIB
			}
			return nil
		}}
		run := func(spec any) *omni.RunPack { return providerrunner(t, spec, provider) }
		R := run(v1([]any{"fn"}, []any{entry("fn", "fibx", "in", 6.0, "out", 8.0)}))
		if err := R.RunSet(g(R), nil); nil != err {
			t.Fatal(err)
		}
		N := run(v1([]any{"fn"}, []any{entry("fn", "fibx", "in", 6.0, "out", 8.0), entry("in", 6.0, "out", 8.0)}))
		refuses(t, N.RunSet(g(N), nil), `^omni: no test subject for: fib$`)
		L := run(v1([]any{}, []any{entry("in", 6.0, "out", 8.0)}))
		refuses(t, L.RunSet(g(L), nil), `^omni: no test subject for: fib$`)
	})

	t.Run("a wait is found by an id the entry owns, never an inherited one", func(t *testing.T) {
		R := extrunner(t, v1([]any{}, []any{
			entry("id", "constructor", "in", 6.0, "out", 8.0), entry("id", "toString", "in", 7.0, "out", 13.0)}))
		if err := R.RunSet(g(R), FIB); nil != err {
			t.Fatal(err)
		}
		if err := R.RunSetFlags(g(R), omni.Flags{"wait": map[string]any{}}, FIB); nil != err {
			t.Fatal(err)
		}
	})

	t.Run("all reports every failure at once", func(t *testing.T) {
		R := extrunner(t, v1([]any{}, []any{
			entry("in", 5.0, "out", 6.0), entry("in", 6.0, "out", 8.0), entry("in", 7.0, "out", 14.0)}))
		refuses(t, R.RunSetFlags(g(R), omni.Flags{"all": true}, FIB),
			`(?s)^omni: fib: 2 of 3 entries failed\n.*fib\[0\]: result mismatch.*fib\[2\]: result mismatch`)
		refuses(t, R.RunSet(g(R), FIB), `^omni: fib\[0\]: result mismatch`)
	})

	t.Run("an entry whose want is a pattern outside the subset fails, with the gate's sentence", func(t *testing.T) {
		R := extrunner(t, v1([]any{}, []any{
			entry("in", -3.0, "err", "/index+?/"),
			entry("in", 5.0, "out", 5.0, "match", map[string]any{"out": "/5{,2}/"}),
			entry("in", 6.0, "out", 8.0)}))
		lazy := "omni: fib[0]: " + OUTSIDE + "a lazy quantifier (the greedy one matches the same texts) at 6: /index+?/\n" +
			`  entry:    {"err":"/index+?/","in":-3,"out":"__NULL__"}`
		count := "omni: fib[1]: " + OUTSIDE + "a { that opens no count (write \\{) at 1: /5{,2}/\n" +
			`  entry:    {"in":5,"match":{"out":"/5{,2}/"},"out":5}`

		err := R.RunSetFlags(g(R), omni.Flags{"all": true}, FIB)
		if nil == err || !omni.IsOmniError(err) || "omni: fib: 2 of 3 entries failed\n"+lazy+"\n"+count != err.Error() {
			t.Fatalf("all: %v", err)
		}
		err = R.RunSet(g(R), FIB)
		if nil == err || !omni.IsOmniError(err) || lazy != err.Error() {
			t.Fatalf("first: %v", err)
		}
	})
}
