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
	"net/netip"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"tailscale.com/net/dnscache"
	"tailscale.com/net/netmon"
	"tailscale.com/tailcfg"
	"tailscale.com/tsnet"
)

const (
	defaultControlURL = "https://mesh-castbox.nrty.dev"
	defaultAPIBase    = "https://castbox.nrty.dev"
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

// identity is the device identity pushed by the Castbox client (POST /identity)
// or supplied via -hwid / CASTBOX_HWID. The agent holds NO secrets: a short-lived
// ephemeral Headscale key is requested from the backend after a server-side
// HWID + licence check.
type identity struct {
	mu   sync.RWMutex
	hwid string
	id   string
	ch   chan struct{}
}

func (i *identity) set(hwid, id string) {
	hwid = strings.TrimSpace(hwid)
	id = strings.ReplaceAll(strings.TrimSpace(id), " ", "")
	if hwid == "" {
		return
	}
	i.mu.Lock()
	i.hwid = hwid
	if id != "" {
		i.id = id
	}
	i.mu.Unlock()
	select {
	case i.ch <- struct{}{}:
	default:
	}
}

func (i *identity) get() (string, string) {
	i.mu.RLock()
	defer i.mu.RUnlock()
	return i.hwid, i.id
}

var errEnrollDenied = fmt.Errorf("enrollment denied by server")

// enrollMesh asks the backend for a short-lived ephemeral auth key.
func enrollMesh(apiBase, hwid, castboxID, hostname string) (authKey, controlURL string, err error) {
	body, _ := json.Marshal(map[string]string{"hwid": hwid, "id": castboxID, "hostname": hostname})
	client := &http.Client{Timeout: 15 * time.Second}
	resp, err := client.Post(apiBase+"/api/mesh/enroll", "application/json", bytes.NewReader(body))
	if err != nil {
		return "", "", err
	}
	defer resp.Body.Close()
	var out struct {
		OK         bool   `json:"ok"`
		AuthKey    string `json:"auth_key"`
		ControlURL string `json:"control_url"`
		Error      string `json:"error"`
	}
	_ = json.NewDecoder(io.LimitReader(resp.Body, 1<<16)).Decode(&out)
	if resp.StatusCode == http.StatusForbidden {
		return "", "", fmt.Errorf("%w: %s", errEnrollDenied, out.Error)
	}
	if resp.StatusCode != http.StatusOK || !out.OK || out.AuthKey == "" {
		return "", "", fmt.Errorf("enroll status %d %s", resp.StatusCode, out.Error)
	}
	return out.AuthKey, out.ControlURL, nil
}

func registerMeshPeer(apiBase, castboxID, meshIP, hostname, hwid string) error {
	if castboxID == "" || meshIP == "" {
		return fmt.Errorf("empty id or mesh_ip")
	}
	body, _ := json.Marshal(map[string]string{
		"castbox_id": castboxID,
		"mesh_ip":    meshIP,
		"hostname":   hostname,
		"hwid":       hwid,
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

type meshRuntime struct {
	mu     sync.RWMutex
	srv    *tsnet.Server
	meshLn net.Listener
	meshIP string
}

func (r *meshRuntime) get() (*tsnet.Server, string) {
	r.mu.RLock()
	defer r.mu.RUnlock()
	return r.srv, r.meshIP
}

func (r *meshRuntime) set(srv *tsnet.Server, ln net.Listener, meshIP string) {
	r.mu.Lock()
	oldLn := r.meshLn
	oldSrv := r.srv
	r.srv = srv
	r.meshLn = ln
	r.meshIP = meshIP
	r.mu.Unlock()
	if oldLn != nil {
		_ = oldLn.Close()
	}
	if oldSrv != nil {
		_ = oldSrv.Close()
	}
}

func (r *meshRuntime) close() {
	r.set(nil, nil, "")
}

func resetStateDir(dir string) error {
	if err := os.RemoveAll(dir); err != nil {
		return err
	}
	return os.MkdirAll(dir, 0o700)
}

func startAcceptLoop(meshLn net.Listener, localCastbox string) {
	go func() {
		for {
			inConn, err := meshLn.Accept()
			if err != nil {
				log.Printf("[castbox-mesh] accept err: %v", err)
				return
			}
			go func(c net.Conn) {
				outConn, err := net.DialTimeout("tcp", localCastbox, 5*time.Second)
				if err != nil {
					log.Printf("[castbox-mesh] dial local castbox %s failed: %v", localCastbox, err)
					_ = c.Close()
					return
				}
				proxyConn(c, outConn)
			}(inConn)
		}
	}()
}

func bootMeshNode(hn, stateDir, controlURL, authKey, localCastbox string, logf func(string, ...any)) (*tsnet.Server, net.Listener, string, error) {
	tryUp := func() (*tsnet.Server, string, error) {
		srv := &tsnet.Server{
			Hostname:   hn,
			Dir:        stateDir,
			ControlURL: controlURL,
			AuthKey:    authKey,
			Logf:       logf,
		}
		ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
		status, err := srv.Up(ctx)
		cancel()
		if err != nil {
			_ = srv.Close()
			return nil, "", err
		}
		if status.BackendState != "Running" {
			_ = srv.Close()
			return nil, "", fmt.Errorf("unexpected backend state %q", status.BackendState)
		}
		var meshIP string
		for _, ip := range status.TailscaleIPs {
			if ip.Is4() {
				meshIP = ip.String()
				break
			}
		}
		if meshIP == "" {
			_ = srv.Close()
			return nil, "", fmt.Errorf("no IPv4 mesh address assigned")
		}
		return srv, meshIP, nil
	}

	srv, meshIP, err := tryUp()
	if err != nil && authKey != "" {
		log.Printf("[castbox-mesh] Initial connect failed (%v); wiping state dir %s and re-registering...", err, stateDir)
		if rerr := resetStateDir(stateDir); rerr != nil {
			log.Printf("[castbox-mesh] reset state dir err: %v", rerr)
		} else {
			srv, meshIP, err = tryUp()
		}
	}
	if err != nil {
		return nil, nil, "", err
	}

	meshLn, err := srv.Listen("tcp", fmt.Sprintf(":%d", castboxDirectPort))
	if err != nil {
		_ = srv.Close()
		return nil, nil, "", fmt.Errorf("listen :%d: %w", castboxDirectPort, err)
	}
	startAcceptLoop(meshLn, localCastbox)
	log.Printf("[castbox-mesh] ONLINE! Mesh IP: %s (forwarding :%d -> %s)", meshIP, castboxDirectPort, localCastbox)
	return srv, meshLn, meshIP, nil
}

func main() {
	controlURL := flag.String("control-url", defaultControlURL, "Headscale control URL")
	hwidFlag := flag.String("hwid", os.Getenv("CASTBOX_HWID"), "Device HWID (can also be pushed via POST /identity)")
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

	rt := &meshRuntime{}
	defer rt.close()

	recoverCh := make(chan struct{}, 1)
	var pollErrCount atomic.Int32
	var recovering atomic.Bool
	tsnetLogf := func(format string, args ...any) {
		msg := fmt.Sprintf(format, args...)
		if strings.Contains(msg, "PollNetMap: initial fetch failed 500") ||
			strings.Contains(msg, "PollNetMap: initial fetch failed 401") ||
			strings.Contains(msg, "PollNetMap: initial fetch failed 404") ||
			strings.Contains(msg, "node not found") {
			if pollErrCount.Add(1) >= 3 && !recovering.Load() {
				select {
				case recoverCh <- struct{}{}:
				default:
				}
			}
		} else if strings.Contains(msg, "netmap received") || strings.Contains(msg, "AuthLoop: state is Running") {
			pollErrCount.Store(0)
		}
		logf(format, args...)
	}

	ident := &identity{ch: make(chan struct{}, 1)}
	ident.set(*hwidFlag, *castboxIDFlag)
	// obtainKey blocks until the device identity is known and the backend
	// (after HWID + licence check) hands out an ephemeral key.
	obtainKey := func() (string, string) {
		for {
			hwid, cid := ident.get()
			if hwid == "" {
				<-ident.ch
				continue
			}
			if cid == "" {
				cid = detectLocalCastboxID()
			}
			key, ctl, err := enrollMesh(*apiBase, hwid, cid, hn)
			if err == nil {
				if ctl == "" {
					ctl = *controlURL
				}
				return key, ctl
			}
			log.Printf("[castbox-mesh] enroll failed: %v (retry in 30s)", err)
			select {
			case <-time.After(30 * time.Second):
			case <-ident.ch:
			}
		}
	}

	// Auto-detect Castbox ID and keep it registered in castbox.nrty.dev/api/mesh/register
	var idMu sync.RWMutex
	currentCastboxID := strings.TrimSpace(*castboxIDFlag)
	var activeControl atomic.Value
	activeControl.Store(*controlURL)
	syncReg := func() {
		_, curIP := rt.get()
		if curIP == "" {
			return
		}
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
			if err := registerMeshPeer(*apiBase, cid, curIP, hn, func() string { h, _ := ident.get(); return h }()); err != nil {
				log.Printf("[castbox-mesh] register %s -> %s err: %v", cid, curIP, err)
			} else {
				log.Printf("[castbox-mesh] Registered Castbox ID %s -> %s", cid, curIP)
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

	// Watchdog: if the node is deleted/expired on Headscale (NeedsLogin / non-Running
	// or repeated PollNetMap 500/401/404), wipe tsnet state and re-register automatically with AuthKey.
	go func() {
		ticker := time.NewTicker(20 * time.Second)
		defer ticker.Stop()
		nonRunning := 0
		doRecover := func(reason string) {
			if !recovering.CompareAndSwap(false, true) {
				return
			}
			defer recovering.Store(false)
			log.Printf("[castbox-mesh] %s; resetting state and re-registering...", reason)
			rt.close()
			if rerr := resetStateDir(*stateDir); rerr != nil {
				log.Printf("[castbox-mesh] resetStateDir err: %v", rerr)
			}
			for {
				pollErrCount.Store(0)
				key, ctl := obtainKey()
				activeControl.Store(ctl)
				newSrv, newLn, newIP, berr := bootMeshNode(hn, *stateDir, ctl, key, *localCastbox, tsnetLogf)
				if berr == nil {
					rt.set(newSrv, newLn, newIP)
					nonRunning = 0
					go syncReg()
					break
				}
				log.Printf("[castbox-mesh] Re-register failed: %v (retrying in 15s)", berr)
				time.Sleep(15 * time.Second)
			}
		}

		for {
			select {
			case <-recoverCh:
				doRecover("Control server rejected node (PollNetMap error — likely deleted in /admin)")
			case <-ticker.C:
				curSrv, _ := rt.get()
				if curSrv == nil {
					continue
				}
				lc, err := curSrv.LocalClient()
				if err != nil {
					continue
				}
				sctx, scancel := context.WithTimeout(context.Background(), 5*time.Second)
				st, err := lc.StatusWithoutPeers(sctx)
				scancel()
				if err != nil {
					continue
				}
				needRecover := false
				if st.BackendState == "NeedsLogin" || st.BackendState == "NoState" || st.BackendState == "Stopped" {
					needRecover = true
				} else if st.BackendState != "Running" {
					nonRunning++
					if nonRunning >= 3 {
						needRecover = true
					}
				} else {
					nonRunning = 0
				}
				if needRecover {
					doRecover(fmt.Sprintf("Node state is %q (likely deleted on control server)", st.BackendState))
				}
			}
		}
	}()

	// Initial boot runs in the background so the local API (incl. POST /identity) is
	// available while we wait for the device identity and a server-issued key.
	go func() {
		for {
			key, ctl := obtainKey()
			activeControl.Store(ctl)
			log.Printf("[castbox-mesh] Starting userspace WireGuard node %q -> %s", hn, ctl)
			srv, meshLn, meshIP, err := bootMeshNode(hn, *stateDir, ctl, key, *localCastbox, tsnetLogf)
			if err != nil {
				log.Printf("[castbox-mesh] Failed to connect to mesh: %v (retry in 30s)", err)
				time.Sleep(30 * time.Second)
				continue
			}
			rt.set(srv, meshLn, meshIP)
			go syncReg()
			return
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
					curSrv, _ := rt.get()
					if curSrv == nil {
						_ = localConn.Close()
						return
					}
					dctx, dcancel := context.WithTimeout(context.Background(), 15*time.Second)
					remoteConn, err := curSrv.Dial(dctx, "tcp", fmt.Sprintf("%s:%d", peerIP, castboxDirectPort))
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
	mux.HandleFunc("/identity", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "POST only", http.StatusMethodNotAllowed)
			return
		}
		var req struct {
			HWID string `json:"hwid"`
			ID   string `json:"id"`
		}
		if err := json.NewDecoder(io.LimitReader(r.Body, 1<<14)).Decode(&req); err != nil || strings.TrimSpace(req.HWID) == "" {
			http.Error(w, "bad request", http.StatusBadRequest)
			return
		}
		ident.set(req.HWID, req.ID)
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"ok":true}`))
	})
	mux.HandleFunc("/status", func(w http.ResponseWriter, r *http.Request) {
		idMu.RLock()
		cid := currentCastboxID
		idMu.RUnlock()
		_, curIP := rt.get()
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{
			"ready":      curIP != "",
			"mesh_ip":    curIP,
			"castbox_id": cid,
			"hostname":   hn,
			"control":    activeControl.Load(),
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
		_, curIP := rt.get()
		if peerIP == curIP {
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
		curSrv, _ := rt.get()
		if curSrv == nil {
			http.Error(w, "mesh reconnecting", 503)
			return
		}
		lc, err := curSrv.LocalClient()
		if err != nil {
			http.Error(w, err.Error(), 500)
			return
		}
		st, err := lc.Status(pctx)
		if err != nil {
			http.Error(w, err.Error(), 500)
			return
		}
		var targetIP netip.Addr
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
