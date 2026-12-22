// The action bus's typed-error mapping.
//
// The retired Throne global-rule table (getGlobalRules / saveGlobalRules /
// saveGlobalRulesPatch / deleteGlobalRule / restoreGlobalRules) and its row
// store are gone: the native route object in route_object.go is the only route
// document and its actions carry their own typed refusals.
package mobile

// actionErrorData turns a handler error into the ActionResult's `data`. A typed
// stale refusal carries its current version + etag as a JSON object so the
// client can refresh without a second read; every other error keeps the plain
// string shape the action bus has always used. Both the generated dispatcher
// (bridge_runtime.go) and RunAction call this, so no caller can accidentally
// flatten the typed payload with err.Error().
func actionErrorData(err error) any {
	if stale, ok := err.(*staleRouteObjectError); ok {
		return stale.payload()
	}
	return err.Error()
}
