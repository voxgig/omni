// A number's text is JavaScript's String(val), which the canonical writes.

package omni_test

import (
	"math"
	"testing"

	omni "github.com/voxgig/omni/go"
)

func TestNumStrIsJavaScripts(t *testing.T) {
	cases := []struct {
		val  float64
		want string
	}{
		{0.1, "0.1"},
		{1.5, "1.5"},
		{-2.25, "-2.25"},
		{0.30000000000000004, "0.30000000000000004"},
		{123456.789, "123456.789"},
		{12345678.9, "12345678.9"},
		{0.05, "0.05"},
		{0.000001, "0.000001"},
		{1e-7, "1e-7"},
		{-1.5e-10, "-1.5e-10"},
		{1e21, "1e+21"},
		{1e23, "1e+23"},
		{-1e30, "-1e+30"},
		{123456789012345680000, "123456789012345680000"},
		{999999999999999900000, "999999999999999900000"},
		{9007199254740992, "9007199254740992"},
		{9007199254740994, "9007199254740994"},
		{5e-324, "5e-324"},
		{1e-323, "1e-323"},
		{1.7976931348623157e308, "1.7976931348623157e+308"},
		{7.120236347223045e-307, "7.120236347223045e-307"},
		// A tie between the nearest texts: the even one.
		{2.9802322387695312e-8, "2.9802322387695312e-8"},
		{1000000000000000.25, "1000000000000000.2"},
		{5, "5"},
		{math.Copysign(0, -1), "0"},
		{math.Inf(1), "null"},
		{math.Inf(-1), "null"},
		{math.NaN(), "null"},
	}
	for _, entry := range cases {
		if got := omni.NumStr(entry.val); got != entry.want {
			t.Errorf("NumStr: expected %s but got %s", entry.want, got)
		}
	}

	if got := omni.JsonStr([]any{0.1, 1e-7, 1e21, -1.5e300}); got != "[0.1,1e-7,1e+21,-1.5e+300]" {
		t.Errorf("JsonStr: got %s", got)
	}
}
