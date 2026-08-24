package cameras

import (
	"net"
	"strings"
)

// Site classifies a camera by whether it shares a LAN with this appliance.
//
// This is the concept that makes one build work at every location. The design
// is one appliance per site, all running identical software against the same
// Wyze account: each install shows the cameras it can actually reach and marks
// the rest as belonging elsewhere. Nothing is per-site configured.
type Site string

const (
	// SiteLocal — the camera's IP is inside one of this host's networks, so
	// direct P2P works and the stream survives an internet outage.
	SiteLocal Site = "local"

	// SiteRemote — the camera is at another location. Not a fault: it is
	// another appliance's camera, and this one should say so rather than
	// showing a permanently offline tile.
	SiteRemote Site = "remote"

	SiteUnknown Site = "unknown"
)

// localNets returns this host's IPv4 networks, excluding loopback and
// interfaces that are down.
//
// Failures return nil rather than an error: classification degrades to
// "unknown", which is a strictly better outcome than refusing to list cameras.
func localNets() []*net.IPNet {
	ifaces, err := net.Interfaces()
	if err != nil {
		return nil
	}
	var nets []*net.IPNet
	for _, ifi := range ifaces {
		if ifi.Flags&net.FlagUp == 0 || ifi.Flags&net.FlagLoopback != 0 {
			continue
		}
		addrs, err := ifi.Addrs()
		if err != nil {
			continue
		}
		for _, a := range addrs {
			n, ok := a.(*net.IPNet)
			if !ok || n.IP.To4() == nil {
				continue
			}
			nets = append(nets, n)
		}
	}
	return nets
}

// ClassifySite reports whether a camera IP is on one of this host's networks.
//
// Deliberately a subnet test rather than a ping. A camera that is merely asleep,
// rebooting, or briefly off Wi-Fi is still *this* site's camera and must not be
// reclassified as belonging to another location — its tile should show as
// offline and reconnect, which is a completely different behaviour from
// "belongs to the Valley appliance".
func ClassifySite(camIP string, nets []*net.IPNet) Site {
	ip := net.ParseIP(strings.TrimSpace(camIP))
	if ip == nil || ip.IsUnspecified() {
		return SiteUnknown
	}
	if len(nets) == 0 {
		return SiteUnknown
	}
	for _, n := range nets {
		if n.Contains(ip) {
			return SiteLocal
		}
	}
	return SiteRemote
}
