// Shared test support for the kernel document store.
//
// These two helpers outlived the retired Throne rule table they were first
// written for: every document test still points the store at a temp directory
// and every action handler test still invokes a handler with a raw payload.
package mobile

import (
	"encoding/json"
	"testing"
)

// withRouteStore points the document store at a fresh temporary directory and
// restores the base path afterwards, so one test cannot see another's files.
func withRouteStore(t *testing.T) {
	t.Helper()
	previous := sBasePath
	sBasePath = t.TempDir()
	t.Cleanup(func() { sBasePath = previous })
}

func callJSON(t *testing.T, handler actionHandler, payload string) (any, error) {
	t.Helper()
	if payload == "" {
		return handler(nil)
	}
	return handler(json.RawMessage(payload))
}
