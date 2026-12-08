package mobile

import "testing"

// The Clash controller serves its REST API only. The app bundles the sing-box
// dashboard for the api service, not a Clash panel, so naming an external_ui dir
// nothing populates made the core fetch the default UI from GitHub into it — a
// download that fails on a blocked network and left the Clash UI path empty.
func TestClashAPIEmitsNoExternalUI(t *testing.T) {
	settings := loadSimpleConfigSettings([]row{
		{"key": "core_box_clash_api", "value": "9090"},
		{"key": "core_box_clash_api_secret", "value": "secret"},
		{"key": "core_box_clash_listen_addr", "value": "0.0.0.0"},
	})
	builder := &configBuilder{settings: settings}
	api := builder.clashAPIObject()
	if api == nil {
		t.Fatal("an enabled controller with a secret must be emitted")
	}
	if _, present := api["external_ui"]; present {
		t.Fatalf("external_ui must not name an unbundled panel: %#v", api)
	}
	if api["external_controller"] != "0.0.0.0:9090" {
		t.Fatalf("external_controller = %v", api["external_controller"])
	}
	if api["secret"] != "secret" {
		t.Fatalf("secret = %v", api["secret"])
	}
	// Off, or on without a secret, emits nothing at all.
	for _, rows := range [][]row{
		{{"key": "core_box_clash_api", "value": "-9090"}, {"key": "core_box_clash_api_secret", "value": "s"}},
		{{"key": "core_box_clash_api", "value": "9090"}},
	} {
		b := &configBuilder{settings: loadSimpleConfigSettings(rows)}
		if got := b.clashAPIObject(); got != nil {
			t.Fatalf("rows %#v must emit no controller, got %#v", rows, got)
		}
	}
}
