// Test-only bridge from the retired Throne rule-row fixtures to the native
// route object the production build now loads (t10). The fixtures predate the
// native document; keeping one converter here avoids rewriting every action
// test while still exercising the production path (inputs.RouteObject).
package mobile

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func jsonObjectFixture(t *testing.T, text string) map[string]any {
	t.Helper()
	var parsed map[string]any
	if err := json.Unmarshal([]byte(text), &parsed); err != nil {
		t.Fatalf("decode fixture object: %v", err)
	}
	return parsed
}

func writeRouteObjectFixture(t *testing.T, base string, route map[string]any) string {
	t.Helper()
	payload, err := json.Marshal(map[string]any{
		"version":  routeObjectVersion,
		"name":     routeObjectDocumentName,
		"profiles": []any{map[string]any{"id": 0, "name": "Default", "route": route}},
		"revision": 0,
	})
	if err != nil {
		t.Fatalf("marshal route object fixture: %v", err)
	}
	path := filepath.Join(base, "documents", routeObjectDocumentName+".json")
	if err := os.WriteFile(path, payload, 0o644); err != nil {
		t.Fatal(err)
	}
	return path
}

var routeFixtureStringColumns = []string{
	"ip_version", "network", "protocol", "reject_method", "override_address",
	"override_port", "tls_fragment_fallback_delay", "tls_spoof", "tls_spoof_method",
	"strategy",
}

var routeFixtureBoolColumns = []string{
	"source_ip_is_private", "ip_is_private", "tls_fragment", "tls_record_fragment",
	"invert", "no_drop", "network_is_expensive",
}

// routeObjectFromLegacyRules converts the old rule-row fixture JSON into the
// native route the build reads. It is deliberately minimal: the fixtures only
// carry the columns the pre-t10 tests used.
func routeObjectFromLegacyRules(t *testing.T, rows string) map[string]any {
	t.Helper()
	var parsed []map[string]any
	if err := json.Unmarshal([]byte(rows), &parsed); err != nil {
		t.Fatalf("decode legacy rule rows: %v", err)
	}
	rules := make([]any, 0, len(parsed))
	for _, row := range parsed {
		if rowBool(row, "disabled") {
			continue
		}
		rule := map[string]any{}
		action := rowString(row, "action")
		outboundID := rowInt64(row, "outbound_id")
		if action == "route" || action == "bypass" {
			switch outboundID {
			case outboundIDBlock:
				action = "reject"
			case outboundIDProxy:
				rule["outbound"] = tagProxy
			case outboundIDDirect:
				rule["outbound"] = tagDirect
			default:
				rule["outbound"] = configHopTag(tagRouteChainPrefix, int(outboundID))
			}
		}
		rule["action"] = action
		for _, column := range routeFixtureStringColumns {
			value := rowString(row, column)
			if value == "" {
				continue
			}
			key := column
			if key == "reject_method" {
				key = "method"
			}
			rule[key] = value
		}
		for _, column := range routeFixtureBoolColumns {
			if rowBool(row, column) {
				rule[column] = true
			}
		}
		for key := range row {
			if !strings.HasSuffix(key, "_json") {
				continue
			}
			stored := rowString(row, key)
			if stored == "" {
				continue
			}
			var list []any
			if err := json.Unmarshal([]byte(stored), &list); err != nil {
				t.Fatalf("decode %s: %v", key, err)
			}
			flat := strings.TrimSuffix(key, "_json")
			switch flat {
			case "sniffers":
				flat = "sniffer"
			case "port", "source_port", "user_id":
				numeric := make([]any, 0, len(list))
				for _, item := range list {
					numeric = append(numeric, intOf(item))
				}
				rule[flat] = numeric
			default:
				rule[flat] = list
			}
		}
		rules = append(rules, rule)
	}
	return map[string]any{"rules": rules, "final": "proxy"}
}
