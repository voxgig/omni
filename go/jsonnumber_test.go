// A spec decoded with json.Decoder.UseNumber holds json.Number values, and
// those are numbers to every util and to the runner.

package omni_test

import (
	"encoding/json"
	"math"
	"os"
	"path/filepath"
	"strings"
	"testing"

	omni "github.com/voxgig/omni/go"
)

func TestJsonNumberDeepEqual(t *testing.T) {
	equal := [][2]any{
		{json.Number("1"), json.Number("1.0")},
		{json.Number("1"), 1.0},
		{1, json.Number("1e0")},
		{[]any{json.Number("2")}, []any{2}},
		{map[string]any{"a": json.Number("0.5")}, map[string]any{"a": 0.5}},
		{json.Number("1e400"), math.Inf(1)},
	}
	for _, pair := range equal {
		if !omni.DeepEqual(pair[0], pair[1]) {
			t.Errorf("DeepEqual(%#v, %#v) must be true", pair[0], pair[1])
		}
	}

	unequal := [][2]any{
		{json.Number("1"), "1"},
		{json.Number("1"), json.Number("2")},
		{json.Number("1"), true},
		{json.Number("0"), nil},
	}
	for _, pair := range unequal {
		if omni.DeepEqual(pair[0], pair[1]) {
			t.Errorf("DeepEqual(%#v, %#v) must be false", pair[0], pair[1])
		}
	}
}

func TestJsonNumberJsonStr(t *testing.T) {
	cases := []struct {
		val  any
		want string
	}{
		{json.Number("4"), "4"},
		{json.Number("4.0"), "4"},
		{json.Number("-2.5"), "-2.5"},
		{json.Number("1e400"), "null"},
		{map[string]any{"offset": json.Number("4")}, `{"offset":4}`},
	}
	for _, c := range cases {
		if got := omni.JsonStr(c.val); c.want != got {
			t.Errorf("JsonStr(%#v) = %s, want %s", c.val, got, c.want)
		}
	}

	if got := omni.Stringify(json.Number("4.0")); "4" != got {
		t.Errorf("Stringify(json.Number(\"4.0\")) = %s, want 4", got)
	}
	if got := omni.PathIfy([]any{"a", json.Number("1")}); "a.1" != got {
		t.Errorf("PathIfy with a json.Number = %s, want a.1", got)
	}
	if got := omni.GetPath([]any{"x", "y"}, []any{json.Number("1")}); "y" != got {
		t.Errorf("GetPath with a json.Number index = %#v, want y", got)
	}
	for _, index := range []any{json.Number("1.5"), 1.5} {
		if got := omni.GetPath([]any{"x", "y"}, []any{index}); !omni.IsAbsent(got) {
			t.Errorf("GetPath with the fractional index %#v = %#v, want absent", index, got)
		}
	}
}

func usenumberspec(t *testing.T, text string) any {
	t.Helper()
	decoder := json.NewDecoder(strings.NewReader(text))
	decoder.UseNumber()
	var spec any
	if err := decoder.Decode(&spec); nil != err {
		t.Fatalf("decode: %v", err)
	}
	return spec
}

func TestJsonNumberRunner(t *testing.T) {
	offset := omni.Subject(func(args ...any) (any, error) {
		num, _ := omni.ToNum(args[0])
		return map[string]any{"offset": num + 1}, nil
	})

	R := providerrunner(t, usenumberspec(t,
		`{"fib":{"g":{"set":[{"in":3,"out":{"offset":4.0}}]}}}`), nil)
	if err := R.RunSet(R.Set("g"), offset); nil != err {
		t.Fatalf("a json.Number out must equal the float result: %v", err)
	}

	R = providerrunner(t, usenumberspec(t,
		`{"fib":{"g":{"set":[{"in":3,"out":{"offset":5}}]}}}`), nil)
	err := R.RunSet(R.Set("g"), offset)
	if nil == err {
		t.Fatal("a wrong json.Number out must still FAIL")
	}
	if !strings.Contains(err.Error(), `{"offset":5}`) || strings.Contains(err.Error(), `"5"`) {
		t.Fatalf("the expected number must print unquoted: %v", err)
	}
}

// A number past the double range loads as infinite, as JSON.parse reads it,
// and every number of the spec is still a float64.
func TestLoadSpecPastTheRange(t *testing.T) {
	path := filepath.Join(t.TempDir(), "range.json")
	text := `{"list":[1e999,-1e999,1e-999,1` + strings.Repeat("0", 399) + `,2.5,7]}`
	if err := os.WriteFile(path, []byte(text), 0o600); nil != err {
		t.Fatal(err)
	}

	spec, err := omni.LoadSpec(path)
	if nil != err {
		t.Fatalf("LoadSpec: %v", err)
	}

	want := []float64{math.Inf(1), math.Inf(-1), 0, math.Inf(1), 2.5, 7}
	for index, item := range spec.(map[string]any)["list"].([]any) {
		if num, is := item.(float64); !is || num != want[index] {
			t.Errorf("list[%d] is %#v, want %v", index, item, want[index])
		}
	}
	if got := omni.JsonStr(spec); `{"list":[null,null,0,null,2.5,7]}` != got {
		t.Errorf("the spec was written as %s", got)
	}

	if err := os.WriteFile(path, []byte(`{"list":[1e999,]}`), 0o600); nil != err {
		t.Fatal(err)
	}
	if _, err := omni.LoadSpec(path); nil == err || !strings.Contains(err.Error(), "omni: cannot parse spec: ") {
		t.Errorf("a spec that is not JSON must be refused, got %v", err)
	}
}

// A whole part longer than strconv keeps is read at its own size, as
// JSON.parse reads it.
func TestLoadSpecLongNumber(t *testing.T) {
	zeros := func(count int) string { return strings.Repeat("0", count) }
	nines := strings.Repeat("9", 801)
	path := filepath.Join(t.TempDir(), "long.json")
	text := `{"list":[1` + zeros(800) + `e-800,1` + zeros(900) + `e-900,-25` + zeros(899) + `.5e-900,` +
		nines + `e-801,1` + zeros(800) + `,-1` + zeros(800) + `,0.` + zeros(900) + `1e901,7` + zeros(1000) +
		`E-1001]}`
	if err := os.WriteFile(path, []byte(text), 0o600); nil != err {
		t.Fatal(err)
	}

	spec, err := omni.LoadSpec(path)
	if nil != err {
		t.Fatalf("LoadSpec: %v", err)
	}

	want := []float64{1, 1, -2.5, 1, math.Inf(1), math.Inf(-1), 1, 0.7}
	list := spec.(map[string]any)["list"].([]any)
	if len(want) != len(list) {
		t.Fatalf("the list holds %d numbers, want %d", len(list), len(want))
	}
	for index, item := range list {
		if num, is := item.(float64); !is || num != want[index] {
			t.Errorf("list[%d] is %#v, want %v", index, item, want[index])
		}
	}

	if num, is := omni.ToNum(json.Number("1" + zeros(900) + "E-900")); !is || 1 != num {
		t.Errorf("ToNum read a json.Number of 901 digits as %v", num)
	}
	for _, text := range []string{nines + "e", nines + "x", nines + ".5e1.5"} {
		if num, is := omni.ToNum(json.Number(text)); is {
			t.Errorf("ToNum read %s...%s, which is no number, as %v", text[:3], text[798:], num)
		}
	}

	if err := os.WriteFile(path, []byte(`{"list":[`+nines+`,]}`), 0o600); nil != err {
		t.Fatal(err)
	}
	if _, err := omni.LoadSpec(path); nil == err || !strings.Contains(err.Error(), "omni: cannot parse spec: ") {
		t.Errorf("a spec that is not JSON must be refused, got %v", err)
	}
}
