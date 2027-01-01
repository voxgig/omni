package omni

import (
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"reflect"
	"sort"
	"strconv"
	"strings"
)

const (
	NULLMARK   = "__NULL__"   // Value is JSON null.
	UNDEFMARK  = "__UNDEF__"  // Value is not present (thus, undefined).
	EXISTSMARK = "__EXISTS__" // Value exists (not undefined).
)

// Absent is the marker for "no value at all", as distinct from a JSON null.
type Absent struct{}

// ABSENT is the single absence marker.
var ABSENT = Absent{}

// IsAbsent reports whether a value is the absence marker.
func IsAbsent(val any) bool {
	_, is := val.(Absent)
	return is
}

// IsMap reports whether a value is a map (JSON object).
func IsMap(val any) bool {
	_, is := val.(map[string]any)
	return is
}

// IsList reports whether a value is a list (JSON array).
func IsList(val any) bool {
	_, is := val.([]any)
	return is
}

// IsNode reports whether a value is a container (map or list).
func IsNode(val any) bool {
	return IsMap(val) || IsList(val)
}

// ToNum converts any Go numeric value, or a json.Number, to a float64.
// Booleans are not numbers.
func ToNum(val any) (float64, bool) {
	switch num := val.(type) {
	case float64:
		return num, true
	case json.Number:
		parsed, err := strconv.ParseFloat(pointfirst(string(num)), 64)
		// Out of range is +-Inf, as JSON.parse reads it, not "not a number".
		return parsed, nil == err || errors.Is(err, strconv.ErrRange)
	case float32:
		return float64(num), true
	case int:
		return float64(num), true
	case int8:
		return float64(num), true
	case int16:
		return float64(num), true
	case int32:
		return float64(num), true
	case int64:
		return float64(num), true
	case uint:
		return float64(num), true
	case uint8:
		return float64(num), true
	case uint16:
		return float64(num), true
	case uint32:
		return float64(num), true
	case uint64:
		return float64(num), true
	}
	return 0, false
}

// strconv keeps this many digits of a number.
const strconvdigits = 800

// pointfirst puts the point of a long number after its first digit.
// strconv.ParseFloat forgets how many digits past the ones it keeps stood
// before the point, and reads the number that many places too small.
func pointfirst(text string) string {
	sign := len(text) - len(strings.TrimPrefix(text, "-"))
	whole := sign
	for whole < len(text) && '0' <= text[whole] && text[whole] <= '9' {
		whole++
	}
	if whole-sign <= strconvdigits {
		return text
	}
	frac, exp := text[whole:], int64(0)
	if at := strings.IndexAny(frac, "eE"); 0 <= at {
		own, err := strconv.ParseInt(frac[at+1:], 10, 32)
		if nil != err {
			return text
		}
		frac, exp = frac[:at], own
	}
	return text[:sign+1] + "." + text[sign+1:whole] + strings.TrimPrefix(frac, ".") +
		"e" + strconv.FormatInt(exp+int64(whole-sign-1), 10)
}

// Clone deep copies a JSON value. Other values pass through by reference.
func Clone(val any) any {
	if list, is := val.([]any); is {
		out := make([]any, len(list))
		for index, entry := range list {
			out[index] = Clone(entry)
		}
		return out
	}

	if amap, is := val.(map[string]any); is {
		out := make(map[string]any, len(amap))
		for key, entry := range amap {
			out[key] = Clone(entry)
		}
		return out
	}

	return val
}

// GetPath reads a value by path. Returns ABSENT when any step is missing.
func GetPath(val any, path []any) any {
	current := val

	for _, part := range path {
		if list, is := current.([]any); is {
			index, ok := partindex(part)
			if !ok || index < 0 || index >= len(list) {
				return ABSENT
			}
			current = list[index]
			continue
		}

		if amap, is := current.(map[string]any); is {
			key := StrKey(part)
			entry, has := amap[key]
			if !has {
				return ABSENT
			}
			current = entry
			continue
		}

		return ABSENT
	}

	return current
}

func partindex(part any) (int, bool) {
	if num, is := ToNum(part); is {
		// A fractional index names no element, as list[1.5] is undefined in JS.
		return int(num), num == math.Trunc(num) && !math.IsInf(num, 0)
	}
	if text, is := part.(string); is {
		index, err := strconv.Atoi(text)
		return index, nil == err
	}
	return 0, false
}

// StrKey renders a path part as a map key.
func StrKey(part any) string {
	if text, is := part.(string); is {
		return text
	}
	if num, is := ToNum(part); is {
		return NumStr(num)
	}
	return fmt.Sprintf("%v", part)
}

// Apply is the callback of a Walk.
type Apply func(key any, val any, parent any, path []any) any

// Walk is a depth-first walk: children first, then the containing node.
func Walk(val any, apply Apply) any {
	return walkdown(val, apply, nil, nil, []any{})
}

func walkdown(val any, apply Apply, key any, parent any, path []any) any {
	if list, is := val.([]any); is {
		for index := range list {
			childpath := append(append([]any{}, path...), index)
			list[index] = walkdown(list[index], apply, index, list, childpath)
		}
	} else if amap, is := val.(map[string]any); is {
		keys := make([]string, 0, len(amap))
		for childkey := range amap {
			keys = append(keys, childkey)
		}
		sort.Strings(keys)
		for _, childkey := range keys {
			childpath := append(append([]any{}, path...), childkey)
			amap[childkey] = walkdown(amap[childkey], apply, childkey, amap, childpath)
		}
	}

	return apply(key, val, parent, path)
}

// DeepEqual is deep structural equality: numbers by value, bools never
// numbers, map key order is not significant.
func DeepEqual(a any, b any) bool {
	abool, aisbool := a.(bool)
	bbool, bisbool := b.(bool)
	if aisbool || bisbool {
		return aisbool && bisbool && abool == bbool
	}

	anum, aisnum := ToNum(a)
	bnum, bisnum := ToNum(b)
	if aisnum || bisnum {
		return aisnum && bisnum && (anum == bnum || (math.IsNaN(anum) && math.IsNaN(bnum)))
	}

	if IsAbsent(a) || IsAbsent(b) {
		return IsAbsent(a) && IsAbsent(b)
	}

	if nil == a || nil == b {
		return nil == a && nil == b
	}

	alist, aislist := a.([]any)
	blist, bislist := b.([]any)
	if aislist || bislist {
		if !aislist || !bislist || len(alist) != len(blist) {
			return false
		}
		for index := range alist {
			if !DeepEqual(alist[index], blist[index]) {
				return false
			}
		}
		return true
	}

	amap, aismap := a.(map[string]any)
	bmap, bismap := b.(map[string]any)
	if aismap || bismap {
		if !aismap || !bismap || len(amap) != len(bmap) {
			return false
		}
		for key, val := range amap {
			other, has := bmap[key]
			if !has || !DeepEqual(val, other) {
				return false
			}
		}
		return true
	}

	astr, aisstr := a.(string)
	bstr, bisstr := b.(string)
	if aisstr || bisstr {
		return aisstr && bisstr && astr == bstr
	}

	return reflect.DeepEqual(a, b)
}

func NumStr(val float64) string {
	if math.IsNaN(val) || math.IsInf(val, 0) {
		return "null"
	}
	if val == math.Trunc(val) && math.Abs(val) < 9007199254740992.0 {
		return strconv.FormatInt(int64(val), 10)
	}
	return jsnum(val)
}

// jsnum lays a number out as JavaScript's String(val) does: Go's own 'g'
// writes 1e-07 and 9.5e+15.
func jsnum(val float64) string {
	text := strconv.FormatFloat(math.Abs(val), 'e', -1, 64)
	mark := strings.IndexByte(text, 'e')
	digits := strings.Replace(text[:mark], ".", "", 1)
	exp, _ := strconv.Atoi(text[mark+1:])
	point := exp + 1
	count := len(digits)

	sign := ""
	if val < 0 {
		sign = "-"
	}

	switch {
	case count <= point && point <= 21:
		return sign + digits + strings.Repeat("0", point-count)
	case 0 < point && point <= 21:
		return sign + digits[:point] + "." + digits[point:]
	case -6 < point && point <= 0:
		return sign + "0." + strings.Repeat("0", -point) + digits
	}

	mantissa := digits[:1]
	if 1 < count {
		mantissa += "." + digits[1:]
	}
	if point < 1 {
		return sign + mantissa + "e-" + strconv.Itoa(1-point)
	}
	return sign + mantissa + "e+" + strconv.Itoa(point-1)
}

// Quote renders a string as a JSON string literal.
func Quote(val string) string {
	var out strings.Builder
	out.WriteByte('"')
	for _, char := range val {
		switch char {
		case '"':
			out.WriteString("\\\"")
		case '\\':
			out.WriteString("\\\\")
		case '\n':
			out.WriteString("\\n")
		case '\r':
			out.WriteString("\\r")
		case '\t':
			out.WriteString("\\t")
		default:
			if char < 0x20 {
				out.WriteString(fmt.Sprintf("\\u%04x", char))
			} else {
				out.WriteRune(char)
			}
		}
	}
	out.WriteByte('"')
	return out.String()
}

// unitbefore orders keys by UTF-16 unit, as the canonical sorts them. At the
// first byte that differs, one that starts a character from U+E000 to U+FFFF
// stands after one that starts a character past the BMP.
func unitbefore(left string, right string) bool {
	for at := 0; at < len(left) && at < len(right); at++ {
		if left[at] != right[at] {
			return unitrank(left[at]) < unitrank(right[at])
		}
	}
	return len(left) < len(right)
}

func unitrank(char byte) int {
	if 0xee == char || 0xef == char {
		return 0x100 + int(char)
	}
	return int(char)
}

func JsonStr(val any) string {
	return jsonstrSeen(val, map[uintptr]bool{})
}

func jsonstrSeen(val any, seen map[uintptr]bool) string {
	if IsAbsent(val) {
		return "undefined"
	}

	if nil == val {
		return "null"
	}

	if flag, is := val.(bool); is {
		if flag {
			return "true"
		}
		return "false"
	}

	if text, is := val.(string); is {
		return Quote(text)
	}

	if num, is := ToNum(val); is {
		return NumStr(num)
	}

	if list, is := val.([]any); is {
		ptr := reflect.ValueOf(list).Pointer()
		if seen[ptr] {
			return Quote("[Circular]")
		}
		seen[ptr] = true
		parts := make([]string, len(list))
		for index, entry := range list {
			parts[index] = jsonstrSeen(entry, seen)
		}
		delete(seen, ptr)
		return "[" + strings.Join(parts, ",") + "]"
	}

	if amap, is := val.(map[string]any); is {
		ptr := reflect.ValueOf(amap).Pointer()
		if seen[ptr] {
			return Quote("[Circular]")
		}
		seen[ptr] = true
		keys := make([]string, 0, len(amap))
		for key := range amap {
			keys = append(keys, key)
		}
		sort.Slice(keys, func(left int, right int) bool {
			return unitbefore(keys[left], keys[right])
		})
		parts := make([]string, len(keys))
		for index, key := range keys {
			parts[index] = Quote(key) + ":" + jsonstrSeen(amap[key], seen)
		}
		delete(seen, ptr)
		return "{" + strings.Join(parts, ",") + "}"
	}

	if reflect.ValueOf(val).Kind() == reflect.Func {
		return "[Function]"
	}

	return Quote(fmt.Sprintf("%v", val))
}

// Stringify renders strings verbatim, everything else as compact JSON.
func Stringify(val any) string {
	if text, is := val.(string); is {
		return text
	}
	return JsonStr(val)
}

// PathIfy renders a path as a dotted string.
func PathIfy(path []any) string {
	parts := make([]string, len(path))
	for index, part := range path {
		parts[index] = StrKey(part)
	}
	return strings.Join(parts, ".")
}
