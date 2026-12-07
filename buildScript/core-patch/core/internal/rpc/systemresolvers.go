package rpc

import (
	"net"
	"net/netip"
	"slices"

	"ThroneCore/internal/boxmain"
	"ThroneCore/internal/netmon"
)

// The physical network's resolvers: the egress interface's own, never our own
// Tun's. The MiChongs xiaoba kernel has no common/systemdns — that package was a
// Throne-fork addition — so the OS-configuration fallback this file used to read is
// gone; an egress interface that reports no resolver yields none rather than a guess.
func systemResolvers() []netip.Addr {
	box := currentBox()
	var servers []netip.Addr
	if ifc := netmon.DefaultInterface(); ifc != nil {
		servers = interfaceResolvers(ifc.Index)
	}
	own := ownTunNetworks(box)
	resolvers := make([]netip.Addr, 0, len(servers))
	for _, server := range servers {
		server = server.Unmap()
		if !usableResolver(server) || slices.Contains(resolvers, server) ||
			slices.ContainsFunc(own, func(it *net.IPNet) bool { return it.Contains(server.AsSlice()) }) {
			continue
		}
		resolvers = append(resolvers, server)
	}
	return resolvers
}

func ownTunNetworks(box *boxmain.Box) []*net.IPNet {
	if box == nil {
		return nil
	}
	monitor := box.Network().InterfaceMonitor()
	if monitor == nil {
		return nil
	}
	var networks []*net.IPNet
	for _, name := range monitor.MyInterfaces() {
		netInterface, err := net.InterfaceByName(name)
		if err != nil {
			continue
		}
		addresses, err := netInterface.Addrs()
		if err != nil {
			continue
		}
		for _, address := range addresses {
			if ipNet, isIPNet := address.(*net.IPNet); isIPNet {
				networks = append(networks, ipNet)
			}
		}
	}
	return networks
}

func usableResolver(addr netip.Addr) bool {
	if !addr.IsValid() || addr.IsUnspecified() || addr.IsLoopback() || addr.IsLinkLocalUnicast() || addr.IsMulticast() || addr.Zone() != "" {
		return false
	}
	// Windows lists fec0::/10 site-local resolvers when no IPv6 one is configured.
	return !addr.Is6() || addr.As16()[0] != 0xfe || addr.As16()[1]&0xc0 != 0xc0
}
