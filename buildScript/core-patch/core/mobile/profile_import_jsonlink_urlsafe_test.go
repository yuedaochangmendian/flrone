package mobile

import (
	"strings"
	"testing"
)

// A json://# fragment is base64url (the exporter uses the URL-safe alphabet);
// a payload using - or _ must be accepted by the standard-then-URL-safe fallback.
func TestProfileImportJSONLinkURLSafeFragment(t *testing.T) {
	doc := `{"server":"example.com","server_port":443,"tag":"侀","type":"vless","uuid":"u"}`
	payload := profileBase64Encode([]byte(doc), true, false)
	if !strings.ContainsAny(payload, "-_") {
		t.Fatalf("test payload must exercise the URL-safe alphabet: %s", payload)
	}
	nodes, err := profileImportBody("json://#" + payload)
	if err != nil {
		t.Fatalf("json:// url-safe fragment rejected: %v", err)
	}
	if len(nodes) != 1 || nodes[0].Type != "vless" {
		t.Fatalf("nodes = %+v", nodes)
	}
}
