// JSON value helpers shared by the Stage-2 outbound parsers.
//
// Every helper here mirrors one named Kotlin/Throne conversion so a per-type
// parser reads a stored profiles.json row exactly like Outbound.parseFromJson:
// a value of the wrong JSON type yields the default, numbers go through the
// QJsonValue rules, and strings are only trimmed where the Kotlin code trims.
package mobile

import (
	"fmt"
	"strconv"
	"strings"
)

// configJSONObjectValue is JsonObject.obj: the object itself, or nothing when
// the value is not a JSON object (callers then keep their defaults).
func configJSONObjectValue(value any) map[string]any {
	object, _ := value.(map[string]any)
	return object
}

// configJSONStringListValue reads a JSON list column: a bare string is a
// single-element list, an array keeps its string items, anything else is
// empty. Items are not trimmed.
func configJSONStringListValue(value any) []string {
	switch typed := value.(type) {
	case string:
		return []string{typed}
	case []any:
		out := make([]string, 0, len(typed))
		for _, item := range typed {
			if text, ok := item.(string); ok {
				out = append(out, text)
			}
		}
		return out
	}
	return []string{}
}

// configJSONStringValue is JsonValues.toStringValue: strings pass through,
// everything else is "".
func configJSONStringValue(value any) string {
	text, _ := value.(string)
	return text
}

// configJSONVariantString is JsonValues.variantToString.
func configJSONVariantString(value any) string {
	switch typed := value.(type) {
	case string:
		return typed
	case bool:
		if typed {
			return "true"
		}
		return "false"
	case float64:
		return formatCanonicalDouble(typed)
	}
	return ""
}

// configJSONBoolValue is JsonValues.toBool: anything but true is false.
func configJSONBoolValue(value any) bool {
	boolean, _ := value.(bool)
	return boolean
}

// configQtToLong is QtStrings.toLong: an optional sign followed by decimal
// digits, trimmed, zero otherwise.
func configQtToLong(text string) int64 {
	trimmed := strings.TrimSpace(text)
	if !configQtIntegerText(trimmed) {
		return 0
	}
	parsed, err := strconv.ParseInt(trimmed, 10, 64)
	if err != nil {
		return 0
	}
	return parsed
}

// configQtToIntOrNull is QtStrings.toIntOrNull: the value, or false when Qt
// would report ok == false.
func configQtToIntOrNull(text string) (int, bool) {
	trimmed := strings.TrimSpace(text)
	if !configQtIntegerText(trimmed) {
		return 0, false
	}
	parsed, err := strconv.ParseInt(trimmed, 10, 32)
	if err != nil {
		return 0, false
	}
	return int(parsed), true
}

func configQtIntegerText(text string) bool {
	if text == "" {
		return false
	}
	digits := text
	if digits[0] == '+' || digits[0] == '-' {
		digits = digits[1:]
	}
	if digits == "" {
		return false
	}
	for index := 0; index < len(digits); index++ {
		if digits[index] < '0' || digits[index] > '9' {
			return false
		}
	}
	return true
}

// configSplitSkipEmpty is QtStrings.splitSkipEmpty.
func configSplitSkipEmpty(text, separator string) []string {
	parts := strings.Split(text, separator)
	out := make([]string, 0, len(parts))
	for _, part := range parts {
		if part != "" {
			out = append(out, part)
		}
	}
	return out
}

// configACEHost is Hosts.toAceHost for the server / SNI / transport host
// fields: an ASCII host is returned unchanged, a convertible IDN becomes its
// lower-cased punycode form, and an unconvertible name is returned untouched
// (the Kotlin wrapper never fails on this path).
func configACEHost(host string) string {
	return configToACEHost(host)
}

func configIsASCII(text string) bool {
	for index := 0; index < len(text); index++ {
		if text[index] >= 0x80 {
			return false
		}
	}
	return true
}

// configCheckKeys refuses any stored key the per-type parser does not read:
// a field the Kotlin builder would reproduce must never vanish silently.
func configCheckKeys(object map[string]any, allowed map[string]bool, subject string) error {
	for key := range object {
		if !allowed[key] {
			return fmt.Errorf("%s stores field %q, which the Go config builder does not reproduce", subject, key)
		}
	}
	return nil
}

// configKeysAllowed returns a key set for a static list.
func configKeysAllowed(keys ...string) map[string]bool {
	allowed := make(map[string]bool, len(keys))
	for _, key := range keys {
		allowed[key] = true
	}
	return allowed
}

// configSetKeys adds keys to an existing set.
func configSetKeys(allowed map[string]bool, keys ...string) map[string]bool {
	for _, key := range keys {
		allowed[key] = true
	}
	return allowed
}
