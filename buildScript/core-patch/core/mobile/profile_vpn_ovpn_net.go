// Address math for the `.ovpn` reader, split out of profile_vpn_ovpn.go:
// IPv6 parsing, netmask/subnet handling (QHostAddress::parseSubnet and
// friends) and the `remote host [port] [proto]` record. The parse/export
// entry points stay in profile_vpn_ovpn.go; the tokenizer stays in
// profile_vpn_ovpn_lexer.go.
package mobile

import (
	"strconv"
	"strings"
)

// profileVpnParseIPv6 is Hosts.parseIpv6: eight groups, `::` at most once, an
// embedded dotted IPv4 in the last group.
func profileVpnParseIPv6(text string) ([16]byte, bool) {
	var out [16]byte
	if text == "" {
		return out, false
	}
	double := strings.Index(text, "::")
	if double >= 0 && strings.Contains(text[double+2:], "::") {
		return out, false
	}
	head := text
	tail := ""
	if double >= 0 {
		head = text[:double]
		tail = text[double+2:]
	}
	headGroups, ok := profileVpnParseIPv6Groups(head)
	if !ok {
		return out, false
	}
	tailGroups, ok := profileVpnParseIPv6Groups(tail)
	if !ok {
		return out, false
	}
	var groups []int
	if double >= 0 {
		if len(headGroups)+len(tailGroups) > 7 {
			return out, false
		}
		groups = append(groups, headGroups...)
		for index := 0; index < 8-len(headGroups)-len(tailGroups); index++ {
			groups = append(groups, 0)
		}
		groups = append(groups, tailGroups...)
	} else {
		if len(headGroups) != 8 {
			return out, false
		}
		groups = headGroups
	}
	for index := 0; index < 8; index++ {
		out[2*index] = byte(groups[index] >> 8)
		out[2*index+1] = byte(groups[index])
	}
	return out, true
}

func profileVpnParseIPv6Groups(part string) ([]int, bool) {
	if part == "" {
		return []int{}, true
	}
	items := strings.Split(part, ":")
	out := make([]int, 0, len(items)+1)
	for index, item := range items {
		if item == "" {
			return nil, false
		}
		if index == len(items)-1 && strings.Contains(item, ".") {
			value, ok := configHostsParseIPv4(item)
			if !ok {
				return nil, false
			}
			out = append(out, int((value>>16)&0xFFFF), int(value&0xFFFF))
			continue
		}
		if len(item) > 4 {
			return nil, false
		}
		value := 0
		for charIndex := 0; charIndex < len(item); charIndex++ {
			char := item[charIndex]
			if char >= 0x80 {
				return nil, false
			}
			digit, ok := configHexDigit(char)
			if !ok {
				return nil, false
			}
			value = value*16 + digit
		}
		out = append(out, value)
	}
	return out, true
}

// profileVpnParseHostAddressV6 is VpnFileImport's QHostAddress path for a
// string containing ':': the 16 bytes and the scope id after the last '%'.
func profileVpnParseHostAddressV6(text string) ([16]byte, string, bool) {
	simplified := profileVpnSimplified(text)
	if simplified == "" {
		return [16]byte{}, "", false
	}
	percent := strings.LastIndex(simplified, "%")
	scope := ""
	address := simplified
	if percent >= 0 {
		scope = simplified[percent+1:]
		address = simplified[:percent]
	}
	bytes, ok := profileVpnParseIPv6(address)
	return bytes, scope, ok
}

// profileVpnNetmaskPrefixLength is QNetmask::setAddress: the prefix length of
// an IP-style netmask, valid only while it is 1s followed by 0s.
func profileVpnNetmaskPrefixLength(text string) (int, bool) {
	simplified := profileVpnSimplified(text)
	var bytes []byte
	if strings.Contains(simplified, ":") {
		parsed, _, ok := profileVpnParseHostAddressV6(simplified)
		if !ok {
			return 0, false
		}
		bytes = parsed[:]
	} else {
		value, ok := configHostsParseIPv4(simplified)
		if !ok {
			return 0, false
		}
		bytes = []byte{byte(value >> 24), byte(value >> 16), byte(value >> 8), byte(value)}
	}
	netmask := 0
	index := 0
	for index < len(bytes) {
		current := int(bytes[index])
		if current == 255 {
			netmask += 8
			index++
			continue
		}
		switch current {
		case 254:
			netmask += 7
		case 252:
			netmask += 6
		case 248:
			netmask += 5
		case 240:
			netmask += 4
		case 224:
			netmask += 3
		case 192:
			netmask += 2
		case 128:
			netmask += 1
		case 0:
		default:
			return 0, false
		}
		break
	}
	index++
	for index < len(bytes) {
		if bytes[index] != 0 {
			return 0, false
		}
		index++
	}
	return netmask, true
}

// profileVpnClearBits is clearBits for a 128-bit address: the host bits from
// [start] on are cleared.
func profileVpnClearBits(where []byte, start int) {
	const end = 128
	if start == end {
		return
	}
	mask := (256 - (1 << (8 - (start & 7)))) & 0xFF
	where[start/8] &= byte(mask)
	for index := (start + 7) / 8; index < end/8; index++ {
		where[index] = 0
	}
}

// profileVpnParseSubnet is QHostAddress::parseSubnet: "a.b.c.d/nn",
// "a.b.c.d/m.m.m.m", the short "a.b/nn" forms and "<ipv6>/nn", with the host
// bits cleared. It returns the network text and the prefix length.
func profileVpnParseSubnet(subnet string) (string, int, bool) {
	if subnet == "" {
		return "", 0, false
	}
	slash := strings.Index(subnet, "/")
	netStr := subnet
	if slash != -1 {
		netStr = subnet[:slash]
	}
	netmask := int64(-1)
	isIPv6 := strings.Contains(netStr, ":")
	if slash != -1 {
		rest := subnet[slash+1:]
		if !isIPv6 && strings.Contains(rest, ".") {
			length, ok := profileVpnNetmaskPrefixLength(rest)
			if !ok {
				return "", 0, false
			}
			netmask = int64(length)
		} else {
			value, ok := profileVpnToUInt(rest)
			if !ok {
				return "", 0, false
			}
			netmask = int64(value)
		}
	}
	if isIPv6 {
		if netmask > 128 {
			return "", 0, false
		}
		if netmask < 0 {
			netmask = 128
		}
		bytes, scope, ok := profileVpnParseHostAddressV6(netStr)
		if !ok {
			return "", 0, false
		}
		slice := bytes[:]
		profileVpnClearBits(slice, int(netmask))
		text := configFormatIPv6(bytes)
		if scope != "" {
			text += "%" + scope
		}
		return text, int(netmask), true
	}
	if netmask > 32 {
		return "", 0, false
	}
	parts := strings.Split(netStr, ".")
	if len(parts) > 4 {
		return "", 0, false
	}
	if len(parts) > 0 && parts[len(parts)-1] == "" {
		parts = parts[:len(parts)-1]
	}
	address := uint64(0)
	for _, part := range parts {
		value, ok := profileVpnToUInt(part)
		if !ok || value > 255 {
			return "", 0, false
		}
		address = (address << 8) + uint64(value)
	}
	address = (address << (8 * (4 - len(parts)))) & 0xFFFFFFFF
	if netmask == -1 {
		netmask = int64(8 * len(parts))
	} else if netmask == 0 {
		address = 0
	} else if netmask != 32 {
		shift := uint(32 - netmask)
		address &= (0xFFFFFFFF >> shift) << shift
		address &= 0xFFFFFFFF
	}
	return configFormatIPv4(uint32(address)), int(netmask), true
}

// profileVpnPrefix is vpnfiPrefix: parseSubnet takes both the /24 and the
// /255.255.255.0 spelling.
func profileVpnPrefix(address, mask string) string {
	text, length, ok := profileVpnParseSubnet(address + "/" + mask)
	if !ok {
		return ""
	}
	return text + "/" + strconv.Itoa(length)
}

// profileVpnNormalizePrefix is vpnfiNormalizePrefix.
func profileVpnNormalizePrefix(prefix string) string {
	text, length, ok := profileVpnParseSubnet(prefix)
	if !ok {
		return ""
	}
	return text + "/" + strconv.Itoa(length)
}

// profileVpnNetwork is vpnfiNetwork.
func profileVpnNetwork(proto string) string {
	lower, ok := profileNewASCIILower(proto)
	if !ok {
		return ""
	}
	switch lower {
	case "udp", "udp4", "udp6", "tcp", "tcp4", "tcp6":
		return lower
	case "tcp-client":
		return "tcp"
	case "tcp4-client":
		return "tcp4"
	case "tcp6-client":
		return "tcp6"
	}
	return ""
}

// profileVpnRemote is VpnFileImport.Remote.
type profileVpnRemote struct {
	Host    string
	Port    int
	Network string
}

// profileVpnParseRemote is vpnfiParseRemote: `remote host [port] [proto]` in
// either order.
func profileVpnParseRemote(args []string) profileVpnRemote {
	remote := profileVpnRemote{}
	if len(args) < 2 {
		return remote
	}
	remote.Host = args[1]
	for index := 2; index < len(args) && index < 4; index++ {
		if port, ok := profileVpnToInt(args[index]); ok && port > 0 {
			remote.Port = port
			continue
		}
		if network := profileVpnNetwork(args[index]); network != "" {
			remote.Network = network
		}
	}
	return remote
}
