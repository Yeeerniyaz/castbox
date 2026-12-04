package main

import (
	"bytes"
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"sync"
	"time"

	"tailscale.com/net/dnscache"
	"tailscale.com/net/netmon"
	"tailscale.com/tailcfg"
	"tailscale.com/tsnet"
)

const (
	defaultControlURL = "https://mesh.castbox.yeee.kz"
	defaultAuthKey    = "086052f8a4efa66c3cd431a3c13b2d82a4a1b991ea8aeb78"
	defaultAPIBase    = "https://castbox.yeee.kz"
	castboxDirectPort = 21118
)

var idRegex = regexp.MustCompile(`(?m)^\s*id\s*=\s*['"]([0-9A-Za-z_-]{4,32})['"]`)

func init() {
	// On Android (CGO_ENABLED=0 GOOS=linux), /etc/resolv.conf and /etc/ssl/certs
	// do not exist. Configure a pure-Go DNS resolver and Android CA cert paths.
	if runtime.GOOS == "linux" || runtime.GOOS == "android" {
		if _, err := os.Stat("/etc/resolv.conf"); err != nil {
			dnsServers := []string{"1.1.1.1:53", "8.8.8.8:53"}
			net.DefaultResolver = &net.Resolver{
				PreferGo: true,
				Dial: func(ctx context.Context, network, address string) (net.Conn, error) {
					d := &net.Dialer{Timeout: 4 * time.Second}
					var lastErr error
					for _, srv := range dnsServers {
						conn, err := d.DialContext(ctx, "udp", srv)
						if err == nil {
							return conn, nil
						}
						lastErr = err
					}
					return nil, lastErr
				},
			}
			dnscache.Get().Forward = net.DefaultResolver
		}
		if os.Getenv("SSL_CERT_DIR") == "" {
			var dirs []string
			for _, dir := range []string{"/apex/com.android.conscrypt/cacerts", "/system/etc/security/cacerts"} {
				if fi, err := os.Stat(dir); err == nil && fi.IsDir() {
					dirs = append(dirs, dir)
				}
			}
			if len(dirs) > 0 {
				os.Setenv("SSL_CERT_DIR", strings.Join(dirs, ":"))
			}
		}
		if runtime.GOOS == "android" {
			// Android 11+ (SDK 30+) blocks netlink RTM_GETLINK for untrusted_app.
			// Register a netlink-free interface getter using a UDP route probe.
			netmon.RegisterInterfaceGetter(func() ([]netmon.Interface, error) {
				var addrs []net.Addr
				if conn, err := net.DialTimeout("udp4", "1.1.1.1:53", 2*time.Second); err == nil {
					if ua, ok := conn.LocalAddr().(*net.UDPAddr); ok && ua.IP != nil {
						addrs = append(addrs, &net.IPNet{IP: ua.IP, Mask: net.CIDRMask(24, 32)})
					}
					_ = conn.Close()
				}
				if len(addrs) == 0 {
					addrs = append(addrs, &net.IPNet{IP: net.IPv4(192, 168, 1, 2), Mask: net.CIDRMask(24, 32)})
				}
				return []netmon.Interface{
					{
						Interface: &net.Interface{
							Index: 1,
							MTU:   1500,
							Name:  "wlan0",
							Flags: net.FlagUp | net.FlagRunning | net.FlagBroadcast | net.FlagMulticast,
						},
						AltAddrs: addrs,
					},
				}, nil
			})
		}
	}
}

type tunnelEntry struct {
	PeerIP    string `json:"peer_ip"`
	LocalAddr string `json:"local_addr"`
	ln        net.Listener
}

func defaultStateDir() string {
	cfg, err := os.UserConfigDir()
	if err != nil || cfg == "" {
		cfg = os.TempDir()
	}
	return filepath.Join(cfg, "castbox-mesh")
}

func detectLocalCastboxID() string {
	var candidates []string
	if runtime.GOOS == "windows" {
		candidates = append(candidates,
			`C:\Windows\ServiceProfiles\LocalService\AppData\Roaming\Castbox\config\Castbox.toml`,
			`C:\Windows\ServiceProfiles\LocalService\AppData\Roaming\RustDesk\config\RustDesk.toml`,
		)
		if appdata := os.Getenv("APPDATA"); appdata != "" {
			candidates = append(candidates,
				filepath.Join(appdata, "Castbox", "config", "Castbox.toml"),
				filepath.Join(appdata, "RustDesk", "config", "RustDesk.toml"),
			)
		}
		// Scan C:\Users\*\AppData\Roaming\Castbox\config\Castbox.toml when running as SYSTEM
		if matches, err := filepath.Glob(`C:\Users\*\AppData\Roaming\Castbox\config\Castbox.toml`); err == nil {
			candidates = append(candidates, matches...)
		}
	} else {
		if home, err := os.UserHomeDir(); err == nil && home != "" {
			candidates = append(candidates,
				filepath.Join(home, ".config", "castbox", "Castbox.toml"),
				filepath.Join(home, ".config", "rustdesk", "RustDesk.toml"),
			)
		}
		candidates = append(candidates, "/root/.config/castbox/Castbox.toml")
	}
	for _, p := range candidates {
		data, err := os.ReadFile(p)
		if err != nil {
			continue
		}
		if m := idRegex.FindSubmatch(data); len(m) == 2 {
			return strings.TrimSpace(string(m[1]))
		}
	}
	return ""
}

func registerMeshPeer(apiBase, castboxID, meshIP, hostname string) error {
	if castboxID == "" || meshIP == "" {
		return fmt.Errorf("empty id or mesh_ip")
	}
	body, _ := json.Marshal(map[string]string{
		"castbox_id": castboxID,
		"mesh_ip":    meshIP,
		"hostname":   hostname,
	})
	client := &http.Client{Timeout: 8 * time.Second}
	resp, err := client.Post(apiBase+"/api/mesh/register", "application/json", bytes.NewReader(body))
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return fmt.Errorf("status %d", resp.StatusCode)
	}
	return nil
}

func resolveMeshPeer(apiBase, castboxID string) (string, error) {
	client := &http.Client{Timeout: 2500 * time.Millisecond}
	resp, err := client.Get(apiBase + "/api/mesh/resolve?id=" + strings.ReplaceAll(strings.TrimSpace(castboxID), " ", ""))
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return "", fmt.Errorf("not found (%d)", resp.StatusCode)
	}
	var out struct {
		OK     bool   `json:"ok"`
		MeshIP string `json:"mesh_ip"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&out); err != nil || !out.OK || out.MeshIP == "" {
		return "", fmt.Errorf("invalid resolve response")
	}
	return out.MeshIP, nil
}

func proxyConn(a, b net.Conn) {
	var wg sync.WaitGroup
	wg.Add(2)
	cp := func(dst, src net.Conn) {
		defer wg.Done()
		_, _ = io.Copy(dst, src)
		if tc, ok := dst.(*net.TCPConn); ok {
			_ = tc.CloseWrite()
		}
	}
	go cp(a, b)
	go cp(b, a)
	wg.Wait()
	_ = a.Close()
	_ = b.Close()
}

func main() {
	controlURL := flag.String("control-url", defaultControlURL, "Headscale control URL")
	authKey := flag.String("auth-key", defaultAuthKey, "Headscale pre-auth key")
	apiBase := flag.String("api-base", defaultAPIBase, "Castbox API base URL")
	hostname := flag.String("hostname", "", "Node hostname (default OS hostname)")
	castboxIDFlag := flag.String("castbox-id", "", "Explicit Castbox ID (auto-detected if empty)")
	stateDir := flag.String("state-dir", defaultStateDir(), "Directory for tsnet state")
	localCastbox := flag.String("local-castbox", fmt.Sprintf("127.0.0.1:%d", castboxDirectPort), "Local Castbox direct-server address")
	apiAddr := flag.String("api-addr", "127.0.0.1:21120", "Local control HTTP API address")
	verbose := flag.Bool("verbose", false, "Verbose tsnet logging")
	flag.Parse()

	hn := *hostname
	if hn == "" {
		h, _ := os.Hostname()
		if h == "" {
			h = "castbox-node"
		}
		hn = "cbx-" + h
	}

	if err := os.MkdirAll(*stateDir, 0o700); err != nil {
		log.Fatalf("mkdir state-dir: %v", err)
	}

	logf := func(string, ...any) {}
	if *verbose {
		logf = log.Printf
	}
	srv := &tsnet.Server{
		Hostname:   hn,
		Dir:        *stateDir,
		ControlURL: *controlURL,
		AuthKey:    *authKey,
		Logf:       logf,
	}
	defer srv.Close()

	log.Printf("[castbox-mesh] Starting userspace WireGuard node %q -> %s", hn, *controlURL)
	ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
	status, err := srv.Up(ctx)
	cancel()
	if err != nil {
		log.Fatalf("[castbox-mesh] Failed to connect to mesh: %v", err)
	}

	var meshIP string
	for _, ip := range status.TailscaleIPs {
		if ip.Is4() {
			meshIP = ip.String()
			break
		}
	}
	log.Printf("[castbox-mesh] ONLINE! Mesh IP: %s (forwarding :%d -> %s)", meshIP, castboxDirectPort, *localCastbox)

	lc, err := srv.LocalClient()
	if err != nil {
		log.Fatalf("[castbox-mesh] LocalClient error: %v", err)
	}

	// Auto-detect Castbox ID and keep it registered in castbox.yeee.kz/api/mesh/register
	var idMu sync.RWMutex
	currentCastboxID := strings.TrimSpace(*castboxIDFlag)
	syncReg := func() {
		cid := currentCastboxID
		if cid == "" {
			cid = detectLocalCastboxID()
			if cid != "" {
				idMu.Lock()
				currentCastboxID = cid
				idMu.Unlock()
			}
		}
		if cid != "" {
			if err := registerMeshPeer(*apiBase, cid, meshIP, hn); err != nil {
				log.Printf("[castbox-mesh] register %s -> %s err: %v", cid, meshIP, err)
			} else {
				log.Printf("[castbox-mesh] Registered Castbox ID %s -> %s", cid, meshIP)
			}
		}
	}
	go func() {
		syncReg()
		ticker := time.NewTicker(5 * time.Minute)
		defer ticker.Stop()
		for range ticker.C {
			syncReg()
		}
	}()

	// 1. Incoming mesh listener on :21118 -> forward to local Castbox 127.0.0.1:21118
	meshLn, err := srv.Listen("tcp", fmt.Sprintf(":%d", castboxDirectPort))
	if err != nil {
		log.Fatalf("[castbox-mesh] Listen :%d failed: %v", castboxDirectPort, err)
	}
	go func() {
		for {
			inConn, err := meshLn.Accept()
			if err != nil {
				log.Printf("[castbox-mesh] accept err: %v", err)
				return
			}
			go func(c net.Conn) {
				outConn, err := net.DialTimeout("tcp", *localCastbox, 5*time.Second)
				if err != nil {
					log.Printf("[castbox-mesh] dial local castbox %s failed: %v", *localCastbox, err)
					_ = c.Close()
					return
				}
				proxyConn(c, outConn)
			}(inConn)
		}
	}()

	// 2. Local control API & tunnel manager
	var mu sync.Mutex
	tunnels := map[string]*tunnelEntry{}

	getOrCreateTunnel := func(peerIP string) (*tunnelEntry, error) {
		mu.Lock()
		if existing, ok := tunnels[peerIP]; ok {
			mu.Unlock()
			return existing, nil
		}
		ln, err := net.Listen("tcp", "127.0.0.1:0")
		if err != nil {
			mu.Unlock()
			return nil, err
		}
		entry := &tunnelEntry{PeerIP: peerIP, LocalAddr: ln.Addr().String(), ln: ln}
		tunnels[peerIP] = entry
		mu.Unlock()

		go func() {
			for {
				c, err := ln.Accept()
				if err != nil {
					return
				}
				go func(localConn net.Conn) {
					dctx, dcancel := context.WithTimeout(context.Background(), 15*time.Second)
					remoteConn, err := srv.Dial(dctx, "tcp", fmt.Sprintf("%s:%d", peerIP, castboxDirectPort))
					dcancel()
					if err != nil {
						log.Printf("[castbox-mesh] dial %s:%d failed: %v", peerIP, castboxDirectPort, err)
						_ = localConn.Close()
						return
					}
					proxyConn(localConn, remoteConn)
				}(c)
			}
		}()
		return entry, nil
	}

	mux := http.NewServeMux()
	mux.HandleFunc("/status", func(w http.ResponseWriter, r *http.Request) {
		idMu.RLock()
		cid := currentCastboxID
		idMu.RUnlock()
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{
			"ready":      true,
			"mesh_ip":    meshIP,
			"castbox_id": cid,
			"hostname":   hn,
			"control":    *controlURL,
			"local_dst":  *localCastbox,
		})
	})

	// Resolve 9-digit Castbox ID -> open local P2P tunnel -> return 127.0.0.1:<port>
	mux.HandleFunc("/connect", func(w http.ResponseWriter, r *http.Request) {
		cid := strings.TrimSpace(r.URL.Query().Get("id"))
		if cid == "" && r.Method == http.MethodPost {
			var req struct {
				ID string `json:"id"`
			}
			_ = json.NewDecoder(r.Body).Decode(&req)
			cid = strings.TrimSpace(req.ID)
		}
		if cid == "" {
			http.Error(w, "missing id", 400)
			return
		}
		peerIP, err := resolveMeshPeer(*apiBase, cid)
		if err != nil {
			w.Header().Set("Content-Type", "application/json")
			w.WriteHeader(404)
			_ = json.NewEncoder(w).Encode(map[string]any{"ok": false, "error": err.Error()})
			return
		}
		if peerIP == meshIP {
			w.Header().Set("Content-Type", "application/json")
			_ = json.NewEncoder(w).Encode(map[string]any{"ok": true, "castbox_id": cid, "peer_ip": peerIP, "local_addr": *localCastbox})
			return
		}
		entry, err := getOrCreateTunnel(peerIP)
		if err != nil {
			http.Error(w, err.Error(), 500)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{
			"ok":         true,
			"castbox_id": cid,
			"peer_ip":    entry.PeerIP,
			"local_addr": entry.LocalAddr,
		})
	})

	mux.HandleFunc("/ping", func(w http.ResponseWriter, r *http.Request) {
		peerIP := r.URL.Query().Get("ip")
		if peerIP == "" {
			http.Error(w, "missing ip", 400)
			return
		}
		pctx, pcancel := context.WithTimeout(r.Context(), 10*time.Second)
		defer pcancel()
		if net.ParseIP(peerIP) == nil {
			http.Error(w, "invalid ip", 400)
			return
		}
		st, err := lc.Status(pctx)
		if err != nil {
			http.Error(w, err.Error(), 500)
			return
		}
		var targetIP = status.TailscaleIPs[0]
		found := false
		for _, p := range st.Peer {
			for _, pip := range p.TailscaleIPs {
				if pip.String() == peerIP {
					targetIP = pip
					found = true
					break
				}
			}
		}
		if !found {
			http.Error(w, "peer not found in mesh", 404)
			return
		}
		pr, err := lc.Ping(pctx, targetIP, tailcfg.PingDisco)
		if err != nil {
			http.Error(w, err.Error(), 502)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{
			"ip":          pr.IP,
			"latency_ms":  pr.LatencySeconds * 1000.0,
			"endpoint":    pr.Endpoint,
			"derp_region": pr.DERPRegionCode,
			"direct":      pr.Endpoint != "",
		})
	})

	mux.HandleFunc("/tunnel", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "POST only", 405)
			return
		}
		var req struct {
			PeerIP string `json:"peer_ip"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil || req.PeerIP == "" {
			http.Error(w, "invalid json", 400)
			return
		}
		entry, err := getOrCreateTunnel(req.PeerIP)
		if err != nil {
			http.Error(w, err.Error(), 500)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(entry)
	})

	log.Printf("[castbox-mesh] Local control API listening on http://%s", *apiAddr)
	if err := http.ListenAndServe(*apiAddr, mux); err != nil {
		log.Fatalf("[castbox-mesh] API server failed: %v", err)
	}
}
