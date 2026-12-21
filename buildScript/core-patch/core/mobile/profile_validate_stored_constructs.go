// Stored-form validation for the two Throne-only constructs the kernel does
// not own: chain and custom.
//
// The link/kernel protocols share profile_validate_stored.go's reader, but
// these two documents never reach the core as a typed outbound: the config
// builder expands a chain and wraps custom JSON. Their save gate therefore only
// needs the model checks the editor used to answer:
//
//   - chain: `list` must hold at least one hop;
//   - custom: `subtype` must be outbound or fullconfig, and `config` must be a
//     JSON object with a `type` string (outbound) or an `outbounds` array
//     (fullconfig), keys matched case-insensitively like custom.cpp;
//
// The canonical document comes from the same normalizer profileNormalize uses;
// a field outside that normalizer's table is an error issue, not a half-saved
// row. Messages are stable English, like the rest of format:"stored".
package mobile

import (
	"net/url"
	"strings"
)

// handleProfileValidateStoredConstruct answers the two stored-only types.
// The bool is false for every other type, so the caller keeps its existing
// dispatch. A hard normalizer error is an action error.
func handleProfileValidateStoredConstruct(object map[string]any, rawType string) (any, bool, error) {
	var normalizer profileStoredNormalizer
	switch rawType {
	case "chain":
		normalizer = profileStoredNormalizeChain
	case "custom":
		normalizer = profileStoredNormalizeCustom
	default:
		return nil, false, nil
	}

	canonical, reason, err := normalizer(object)
	if err != nil {
		return nil, true, err
	}
	issues := storedIssues{}
	if reason != "" {
		issues.addError("", reason)
	}
	switch rawType {
	case "chain":
		validateStoredChainConstruct(&issues, object)
	case "custom":
		validateStoredCustomConstruct(&issues, object)
	}
	result := profileValidateResult{
		Issues:    []profileIssue{},
		Supported: boolPointer(true),
	}
	return finishStoredValidation(result, issues, canonical), true, nil
}

func validateStoredChainConstruct(issues *storedIssues, object map[string]any) {
	list, _ := object["list"].([]any)
	if len(list) == 0 {
		issues.addError("list", "the chain needs at least one hop")
	}
}

func validateStoredCustomConstruct(issues *storedIssues, object map[string]any) {
	subtype := strings.TrimSpace(configJSONString(object, "subtype"))
	if subtype != "outbound" && subtype != "fullconfig" {
		if subtype == "" {
			issues.addError("subtype", "subtype is required")
		} else {
			issues.addError("subtype", "subtype must be outbound or fullconfig")
		}
		return
	}
	config := configJSONString(object, "config")
	if strings.TrimSpace(config) == "" {
		issues.addError("config", "config is required")
		return
	}
	document, ok := configDecodeJSONObject(config)
	if !ok {
		issues.addError("config", "config is not a JSON object")
		return
	}
	switch subtype {
	case "outbound":
		value, present := customValueNamed(document, "type")
		text, isString := value.(string)
		if !present || !isString || strings.TrimSpace(text) == "" {
			issues.addError("config", "the custom outbound config needs a type string")
		}
	case "fullconfig":
		value, present := customValueNamed(document, "outbounds")
		if _, isArray := value.([]any); !present || !isArray {
			issues.addError("config", "the custom full config needs an outbounds list")
		}
	}
}

func storedHTTPURL(text string) bool {
	if strings.ContainsAny(text, " \t\r\n") {
		return false
	}
	parsed, err := url.Parse(text)
	if err != nil {
		return false
	}
	if parsed.Scheme != "http" && parsed.Scheme != "https" {
		return false
	}
	if parsed.Host == "" {
		return false
	}
	if port := parsed.Port(); port != "" {
		value := 0
		for _, char := range port {
			if char < '0' || char > '9' {
				return false
			}
			value = value*10 + int(char-'0')
			if value > 65535 {
				return false
			}
		}
		if value < 1 {
			return false
		}
	}
	return true
}

// customValueNamed is custom.cpp customValueNamed: the core matches object keys
// case-insensitively, so any spelling of the key sets the same option.
func customValueNamed(object map[string]any, name string) (any, bool) {
	for key, value := range object {
		if strings.EqualFold(key, name) {
			return value, true
		}
	}
	return nil, false
}
