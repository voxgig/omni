// RUN: go test -run 'TestPattern|TestKeys' ./...
//
// What the corpus cannot hold about a /pattern/ want: how MatchVal answers
// for a source outside the subset, a text that is no UTF-8, the edges of a
// count, and the order of a map built in code.

package omni_test

import (
	"strings"
	"testing"

	omni "github.com/voxgig/omni/go"
)

const OUTSIDE = "pattern outside the subset: "

const LAZY = OUTSIDE + "a lazy quantifier (the greedy one matches the same texts) at 2: /a+?/"

func expectfound(t *testing.T, want any, base any, expected bool) {
	t.Helper()
	if got := omni.MatchVal(want, base); expected != got {
		t.Errorf("MatchVal(%#v, %#v) = %v, expected %v", want, base, got, expected)
	}
}

func expectgate(t *testing.T, source string, expected string) {
	t.Helper()
	if got := omni.CheckPattern(source); expected != got {
		shown := source
		if 80 < len(shown) {
			shown = shown[:80] + "..."
		}
		t.Errorf("CheckPattern(%q) = %q", shown, got)
	}
}

// Each text is its bytes. A pattern is found in it or not once it is read as
// the units of UTF-16, an ill-formed run as one U+FFFD. A want that is a text
// is searched for by its bytes.
var UTF8ROWS = []struct {
	text  string
	want  string
	found bool
}{
	{"\x41", `/^\u0041$/`, true},
	{"\x7F", `/^\u007f$/`, true},
	{"\xC2\x80", `/^\u0080$/`, true},
	{"\xC3\xA9", `/^\u00e9$/`, true},
	{"\xDF\xBF", `/^\u07ff$/`, true},
	{"\xE0\xA0\x80", `/^\u0800$/`, true},
	{"\xE4\xB8\xAD", `/^\u4e2d$/`, true},
	{"\xED\x9F\xBF", `/^\ud7ff$/`, true},
	{"\xEE\x80\x80", `/^\ue000$/`, true},
	{"\xEF\xBF\xBD", `/^\ufffd$/`, true},
	{"\xEF\xBF\xBF", `/^\uffff$/`, true},
	{"\xF0\x90\x80\x80", "/^\U00010000$/", true},
	{"\xF0\x9F\x98\x80", "/^\U0001F600$/", true},
	{"\xF4\x8F\xBF\xBF", "/^\U0010FFFF$/", true},
	{"\xEF\xBB\xBF\x41", `/^\ufeff\u0041$/`, true},
	{"\x80", `/^\ufffd$/`, true},
	{"\xBF", `/^\ufffd$/`, true},
	{"\xC3", `/^\ufffd$/`, true},
	{"\xC3\x41", `/^\ufffd\u0041$/`, true},
	{"\xE2\x82", `/^\ufffd$/`, true},
	{"\xE2\x82\x41", `/^\ufffd\u0041$/`, true},
	{"\xF0\x9F\x98", `/^\ufffd$/`, true},
	{"\xF0\x9F\x41", `/^\ufffd\u0041$/`, true},
	{"\xC0\x80", `/^\ufffd\ufffd$/`, true},
	{"\xC1\xBF", `/^\ufffd\ufffd$/`, true},
	{"\xE0\x80\x80", `/^\ufffd\ufffd\ufffd$/`, true},
	{"\xE0\x9F\xBF", `/^\ufffd\ufffd\ufffd$/`, true},
	{"\xF0\x80\x80\x80", `/^\ufffd\ufffd\ufffd\ufffd$/`, true},
	{"\xF0\x8F\xBF\xBF", `/^\ufffd\ufffd\ufffd\ufffd$/`, true},
	{"\xED\xA0\x80", `/^\ufffd\ufffd\ufffd$/`, true},
	{"\xED\xBF\xBF", `/^\ufffd\ufffd\ufffd$/`, true},
	{"\xED\xA0\xBD\xED\xB8\x80", `/^\ufffd\ufffd\ufffd\ufffd\ufffd\ufffd$/`, true},
	{"\xF4\x90\x80\x80", `/^\ufffd\ufffd\ufffd\ufffd$/`, true},
	{"\xF5\x80\x80\x80", `/^\ufffd\ufffd\ufffd\ufffd$/`, true},
	{"\xF8\x88\x80\x80\x80", `/^\ufffd\ufffd\ufffd\ufffd\ufffd$/`, true},
	{"\xFE", `/^\ufffd$/`, true},
	{"\xFF", `/^\ufffd$/`, true},
	{"\x41\xFF\x42", `/^\u0041\ufffd\u0042$/`, true},
	{"\x61\xF1\x80\x80\xE1\x80\xC2\x62\x80\x63\x80\xBF\x64", `/^\u0061\ufffd\ufffd\ufffd\u0062\ufffd\u0063\ufffd\ufffd\u0064$/`, true},
	{"\xC3", `/^\u00c3$/`, false},
	{"\xC3", `/^$/`, false},
	{"\xC3", `/^\ufffd\ufffd$/`, false},
	{"\xE2\x82", `/^\ufffd\ufffd$/`, false},
	{"\xF0\x9F\x98", `/^\ufffd\ufffd\ufffd$/`, false},
	{"\xED\xA0\x80", `/^\ufffd$/`, false},
	{"\xED\xA0\x80", `/^.$/`, false},
	{"\xF0\x9F\x98\x80", `/^.$/`, false},
	{"\xEF\xBB\xBF\x41", `/^A$/`, false},
	{"\x41\xFF\x42", `/^AB$/`, false},
	{"\x41\xFF\x42", `b`, true},
	{"\xC3", `a`, false},
	{"\xF0\x9F\x98", `x`, false},
	{"\xC3\x41", `a`, true},
	{"\x41\xFF\x42", "\xFFb", true},
	{"\xE2\x82", "\uFFFD", false},
	{"\xFF", "\xFE", false},
}

func TestPattern(t *testing.T) {
	t.Run("MatchVal answers no for a pattern outside the subset, and CheckPattern says why", func(t *testing.T) {
		expectfound(t, "/a+?/", "aa", false)
		expectfound(t, "/a{,3}/", "a{,3}", false)
		expectgate(t, "a+?", LAZY)
		expectgate(t, "a{,3}", OUTSIDE+`a { that opens no count (write \{) at 1: /a{,3}/`)
	})

	t.Run("equality and the form of a want come before the gate", func(t *testing.T) {
		expectfound(t, "/a+?/", "/a+?/", true)
		expectfound(t, "a+?", "xA+?x", true)
		expectfound(t, "/a\n+?/", "x/A\n+?/x", true)
		expectfound(t, "/a\r+?/", "x/A\r+?/x", true)
		expectfound(t, "/a\u2028+?/", "x/A\u2028+?/x", true)
		expectfound(t, "/a\u2029+?/", "x/A\u2029+?/x", true)
		expectfound(t, "//", "a//b", true)
	})

	t.Run("a want that is a mark stands for null, and is no text", func(t *testing.T) {
		for _, want := range []any{omni.NULLMARK, omni.UNDEFMARK, nil, omni.ABSENT} {
			for _, base := range []any{nil, omni.ABSENT, omni.NULLMARK} {
				expectfound(t, want, base, true)
			}
			for _, base := range []any{"", "null", "a __null__ b", "a __undef__ b", 0.0, false} {
				expectfound(t, want, base, false)
			}
		}
		expectfound(t, nil, omni.UNDEFMARK, false)
	})

	t.Run("CheckPattern answers with nothing or one sentence", func(t *testing.T) {
		expectgate(t, "a+", "")
		expectgate(t, "a+?", LAZY)
		expectgate(t, "", OUTSIDE+"an empty pattern at 0: //")
	})

	t.Run("a text that is no UTF-8 is read as units, each ill-formed run as one U+FFFD", func(t *testing.T) {
		for _, row := range UTF8ROWS {
			expectfound(t, row.want, row.text, row.found)
		}
		expectgate(t, "a\xe2\x82+?", OUTSIDE+"a lazy quantifier (the greedy one matches the same texts) at 3: /a\xe2\x82+?/")
		expectgate(t, "[\xf0\x9f\x98\x80]", OUTSIDE+"a character past the BMP in a class at 1: /[\xf0\x9f\x98\x80]/")
		expectgate(t, "[\xf0\x9f\x98]", "")
	})

	t.Run("a character past the BMP is its units, in a text and in a sentence", func(t *testing.T) {
		expectfound(t, "/^(?:\U0001F600){2}\\W\\S$/", "\U0001F600\U0001F600\U0001D7CE", true)
		expectfound(t, "/^[^\\u0000-\\ud7ff][^\\ue000-\\uffff]$/", "\U0001F600", true)
		expectfound(t, "/^[\\u0000-\\ud7ff\\ue000-\\uffff]/", "\U0001F600", false)
		expectgate(t, "\U0001F600+", OUTSIDE+"a quantifier on a character past the BMP (group it) at 2: /\U0001F600+/")
		expectgate(t, "a\\\U0001F600", OUTSIDE+"the escape \\\U0001F600 at 1: /a\\\U0001F600/")
	})

	t.Run("a count and a nesting are held at their bounds, whatever the digits", func(t *testing.T) {
		for _, source := range []string{"a{0999}", "a{1000}", "a{0,1000}", "a{1000,}", "((a{10}){10}){10}",
			"(a{0}){1000}", "(a{1000}){0}", "(a?){1000}", "(a{1000})*", `\xff`, `\uffff`, `\u0000`,
			`[\x00-\uffff]`, `\ud7ff\ue000`} {
			expectgate(t, source, "")
		}
		for _, source := range []string{"a{1001}", "a{01000}", "a{1000,1001}", "a{4294967297}",
			"a{18446744073709551617}", "a{99999999999999999999}"} {
			expectgate(t, source, OUTSIDE+"a count past 1000 at 1: /"+source+"/")
		}
		expectgate(t, "a{2,1}", OUTSIDE+"a count out of order at 1: /a{2,1}/")
		for _, source := range []string{"((a{10}){10}){11}", "(a{2}){501}"} {
			expectgate(t, source, OUTSIDE+"counts that multiply past 1000 at 0: /"+source+"/")
		}

		nest := func(open string, depth int) string {
			return strings.Repeat(open, depth) + "a" + strings.Repeat(")", depth)
		}
		expectgate(t, nest("(", 50), "")
		expectgate(t, nest("(?:", 50), "")
		expectgate(t, nest("(", 51), OUTSIDE+"groups nested past 50 at 50: /"+nest("(", 51)+"/")

		long := strings.Repeat("a", 70000)
		expectgate(t, long+"b", "")
		expectgate(t, long+"+?",
			OUTSIDE+"a lazy quantifier (the greedy one matches the same texts) at 70001: /"+long+"+?/")
	})

	t.Run("a text of a thousand units, the empty text and a count at its bound are matched", func(t *testing.T) {
		text := "a" + strings.Repeat("x", 1000) + "b"
		expectfound(t, "/^a[^b]{1000}b$/", text, true)
		expectfound(t, "/^a[^b]{999}b$/", text, false)
		expectfound(t, "/^(?:ax*)+b$/", text, true)
		expectfound(t, "/^(?:x{10}){100}$/", strings.Repeat("x", 1000), true)
		expectfound(t, "/^(?:x{10}){100}$/", strings.Repeat("x", 999), false)
		expectfound(t, "/^$/", "", true)
		expectfound(t, "/a/", "", false)
		expectfound(t, "/^\\x00\\uffff$/", "\x00\uffff", true)
	})
}

func TestKeys(t *testing.T) {
	t.Run("JsonStr writes the keys of a map in the order of their UTF-16 units", func(t *testing.T) {
		amap := map[string]any{}
		for _, key := range []string{"b", "a", "\uffee", "\U0001F600", "10", "9", "\u00e9", "e\u0301", "Z"} {
			amap[key] = 1
		}
		expected := "{\"10\":1,\"9\":1,\"Z\":1,\"a\":1,\"b\":1,\"e\u0301\":1,\"\u00e9\":1,\"\U0001F600\":1,\"\uffee\":1}"
		if got := omni.JsonStr(amap); expected != got {
			t.Fatalf("JsonStr wrote %s", got)
		}
	})
}
