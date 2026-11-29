// The `.ovpn` text scanner, split out of profile_vpn_ovpn.go: the directive
// reader (inline `<tag>` blocks, backslash line continuations), the
// tokenizer and the character/number scanning helpers behind them. The
// parse/export entry points stay in profile_vpn_ovpn.go; the IPv6/subnet
// address math stays in profile_vpn_ovpn_net.go.
package mobile

import (
	"strconv"
	"strings"
	"unicode"
)

// --- shared .ovpn toolkit (VpnFileImport) -----------------------------------

// profileVpnDirective is VpnFileImport.Directive.
type profileVpnDirective struct {
	Args       []string
	InlineTag  string
	InlineBody []string
}

// profileVpnIsSpace is QChar::isSpace: ASCII whitespace, NEL, NBSP and the
// Unicode separator categories, which is exactly Go's White_Space property.
func profileVpnIsSpace(char rune) bool { return unicode.IsSpace(char) }

// profileVpnTrimmed is QString::trimmed.
func profileVpnTrimmed(text string) string { return strings.TrimFunc(text, unicode.IsSpace) }

// profileVpnSimplified is QString::simplified: trimmed, inner whitespace runs
// collapsed to one space.
func profileVpnSimplified(text string) string {
	var out strings.Builder
	pendingSpace := false
	for _, char := range profileVpnTrimmed(text) {
		if profileVpnIsSpace(char) {
			pendingSpace = true
			continue
		}
		if pendingSpace {
			out.WriteByte(' ')
		}
		pendingSpace = false
		out.WriteRune(char)
	}
	return out.String()
}

// profileVpnIsSignedInteger is VpnFileImport's [ +-]?[0-9]+ shape.
func profileVpnIsSignedInteger(text string) bool {
	body := text
	if strings.HasPrefix(body, "-") || strings.HasPrefix(body, "+") {
		body = body[1:]
	}
	if body == "" {
		return false
	}
	for index := 0; index < len(body); index++ {
		if body[index] < '0' || body[index] > '9' {
			return false
		}
	}
	return true
}

// profileVpnIsUnsignedInteger is VpnFileImport's \+?[0-9]+ shape.
func profileVpnIsUnsignedInteger(text string) bool {
	body := strings.TrimPrefix(text, "+")
	if body == "" {
		return false
	}
	for index := 0; index < len(body); index++ {
		if body[index] < '0' || body[index] > '9' {
			return false
		}
	}
	return true
}

// profileVpnToInt is VpnFileImport.toIntOk: QString::toInt with its ok flag, so
// a value outside the 32-bit range is not an integer here either.
func profileVpnToInt(text string) (int, bool) {
	trimmed := profileVpnTrimmed(text)
	if !profileVpnIsSignedInteger(trimmed) {
		return 0, false
	}
	value, err := strconv.ParseInt(trimmed, 10, 32)
	if err != nil {
		return 0, false
	}
	return int(value), true
}

// profileVpnToUInt is VpnFileImport.toUInt: `\+?[0-9]+`, at most 0xFFFFFFFF.
func profileVpnToUInt(text string) (uint32, bool) {
	trimmed := profileVpnTrimmed(text)
	if !profileVpnIsUnsignedInteger(trimmed) {
		return 0, false
	}
	value, err := strconv.ParseUint(strings.TrimPrefix(trimmed, "+"), 10, 64)
	if err != nil || value > 0xFFFFFFFF {
		return 0, false
	}
	return uint32(value), true
}

// profileVpnTokenize is vpnfiTokenize: `#`/`;` start a comment only where a
// parameter would start, quotes group a value, and a backslash escapes the next
// character outside quotes (inside double quotes only `"` and `\`).
func profileVpnTokenize(line string) []string {
	tokens := []string{}
	var token strings.Builder
	quote := rune(0)
	inToken := false
	index := 0
	runes := []rune(line)
	for index < len(runes) {
		char := runes[index]
		if quote != 0 {
			if char == quote {
				quote = 0
				index++
				continue
			}
			if char == '\\' && quote == '"' && index+1 < len(runes) && (runes[index+1] == '"' || runes[index+1] == '\\') {
				index++
				token.WriteRune(runes[index])
				index++
				continue
			}
			token.WriteRune(char)
			index++
			continue
		}
		if profileVpnIsSpace(char) {
			if inToken {
				tokens = append(tokens, token.String())
				token.Reset()
				inToken = false
			}
			index++
			continue
		}
		if !inToken && (char == '#' || char == ';') {
			break
		}
		inToken = true
		if char == '"' || char == '\'' {
			quote = char
			index++
			continue
		}
		if char == '\\' && index+1 < len(runes) {
			index++
			token.WriteRune(runes[index])
			index++
			continue
		}
		token.WriteRune(char)
		index++
	}
	if inToken {
		tokens = append(tokens, token.String())
	}
	return tokens
}

// profileVpnReadOvpnDirectives is vpnfiReadOvpnDirectives: inline `<tag>`
// blocks (their interior trimmed line by line, blank edges dropped) and
// backslash line continuations.
func profileVpnReadOvpnDirectives(body string) []profileVpnDirective {
	result := []profileVpnDirective{}
	lines := strings.Split(body, "\n")
	pending := ""
	index := 0
	for index < len(lines) {
		trimmedLine := profileVpnTrimmed(strings.ReplaceAll(lines[index], "\r", ""))
		if pending == "" && len([]rune(trimmedLine)) > 2 &&
			strings.HasPrefix(trimmedLine, "<") && strings.HasSuffix(trimmedLine, ">") &&
			!strings.HasPrefix(trimmedLine, "</") {
			runes := []rune(trimmedLine)
			tag := profileVpnTrimmed(string(runes[1 : len(runes)-1]))
			closing := "</" + tag + ">"
			inlineBody := []string{}
			index++
			for index < len(lines) {
				inner := profileVpnTrimmed(strings.ReplaceAll(lines[index], "\r", ""))
				if inner == closing {
					break
				}
				inlineBody = append(inlineBody, inner)
				index++
			}
			for len(inlineBody) > 0 && inlineBody[len(inlineBody)-1] == "" {
				inlineBody = inlineBody[:len(inlineBody)-1]
			}
			for len(inlineBody) > 0 && inlineBody[0] == "" {
				inlineBody = inlineBody[1:]
			}
			result = append(result, profileVpnDirective{InlineTag: tag, InlineBody: inlineBody})
			index++
			continue
		}
		if strings.HasSuffix(trimmedLine, "\\") && !strings.HasSuffix(trimmedLine, "\\\\") {
			pending += trimmedLine[:len(trimmedLine)-1]
			pending += " "
			index++
			continue
		}
		full := pending + trimmedLine
		pending = ""
		if args := profileVpnTokenize(full); len(args) > 0 {
			result = append(result, profileVpnDirective{Args: args})
		}
		index++
	}
	if pending != "" {
		if args := profileVpnTokenize(pending); len(args) > 0 {
			result = append(result, profileVpnDirective{Args: args})
		}
	}
	return result
}
