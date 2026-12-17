// wsrouter：把 ws-scrcpy 通过本机 8099 端口反代出去（含 WebSocket）。
// 同一端口同时接受 HTTP 与 HTTPS（自签证书，供局域网直连时满足“安全源”要求）。
//   /scr/…    去掉前缀后反代到 ws-scrcpy
//   带 Upgrade 的请求（WebSocket）一律反代
//   /cgi-bin/*、/、/www 下真实存在的文件 → 本机 httpd（控制页）
//   其余未知路径 → 反代
package main

import (
	"bufio"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"log"
	"math/big"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

// 去掉 Host 里的端口
func hostOnly(h string) string {
	if host, _, err := net.SplitHostPort(h); err == nil {
		return host
	}
	return h
}

func env(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}

// 证书里需要覆盖的主机：回环 + 本机所有网卡 IPv4 + ROUTER_TLS_HOSTS（逗号分隔）
func wantedHosts() ([]net.IP, []string) {
	ips := []net.IP{net.ParseIP("127.0.0.1")}
	names := []string{"localhost"}
	if addrs, err := net.InterfaceAddrs(); err == nil {
		for _, a := range addrs {
			if ipn, ok := a.(*net.IPNet); ok && !ipn.IP.IsLoopback() {
				if v4 := ipn.IP.To4(); v4 != nil {
					ips = append(ips, v4)
				}
			}
		}
	}
	for _, h := range strings.Split(os.Getenv("ROUTER_TLS_HOSTS"), ",") {
		h = strings.TrimSpace(h)
		if h == "" {
			continue
		}
		if ip := net.ParseIP(h); ip != nil {
			ips = append(ips, ip)
		} else {
			names = append(names, h)
		}
	}
	return ips, names
}

// 现有证书是否仍覆盖全部地址（含有效期）。NAS 换 IP 后这里会返回 false，触发重签。
func certCovers(cert tls.Certificate, ips []net.IP, names []string) bool {
	if len(cert.Certificate) == 0 {
		return false
	}
	leaf, err := x509.ParseCertificate(cert.Certificate[0])
	if err != nil {
		return false
	}
	now := time.Now()
	if now.Before(leaf.NotBefore) || now.After(leaf.NotAfter) {
		return false
	}
	for _, ip := range ips {
		if leaf.VerifyHostname(ip.String()) != nil {
			return false
		}
	}
	for _, n := range names {
		if leaf.VerifyHostname(n) != nil {
			return false
		}
	}
	return true
}

// 自签证书：启动时按已知地址签发；运行时有人用新 IP（NAS 换了地址）访问就自动补签。
type certStore struct {
	dir      string
	certPath string
	keyPath  string
	learned  string
	mu       sync.Mutex
	cert     tls.Certificate
	ips      []net.IP
	names    []string
}

func readLines(p string) []string {
	b, err := os.ReadFile(p)
	if err != nil {
		return nil
	}
	var out []string
	for _, l := range strings.Split(string(b), "\n") {
		if l = strings.TrimSpace(l); l != "" {
			out = append(out, l)
		}
	}
	return out
}

func (cs *certStore) addHostLocked(h string) bool {
	h = strings.TrimSpace(h)
	if h == "" {
		return false
	}
	if ip := net.ParseIP(h); ip != nil {
		for _, x := range cs.ips {
			if x.Equal(ip) {
				return false
			}
		}
		cs.ips = append(cs.ips, ip)
	} else {
		for _, x := range cs.names {
			if x == h {
				return false
			}
		}
		cs.names = append(cs.names, h)
	}
	// 存盘，重启后不用再等一次访问才补签
	all := readLines(cs.learned)
	seen := map[string]bool{}
	var kept []string
	for _, x := range append(all, h) {
		if !seen[x] {
			seen[x] = true
			kept = append(kept, x)
		}
	}
	if len(kept) > 16 {
		kept = kept[len(kept)-16:]
	}
	os.MkdirAll(cs.dir, 0700)
	os.WriteFile(cs.learned, []byte(strings.Join(kept, "\n")+"\n"), 0600)
	return true
}

// 签发并落盘，调用方需持锁
func (cs *certStore) issueLocked() {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		log.Fatalf("生成私钥失败: %v", err)
	}
	tpl := &x509.Certificate{
		SerialNumber:          big.NewInt(time.Now().UnixNano()),
		Subject:               pkix.Name{CommonName: "kmodloader-local"},
		NotBefore:             time.Now().Add(-24 * time.Hour),
		NotAfter:              time.Now().AddDate(10, 0, 0),
		KeyUsage:              x509.KeyUsageKeyEncipherment | x509.KeyUsageDigitalSignature,
		ExtKeyUsage:           []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		BasicConstraintsValid: true,
		DNSNames:              cs.names,
		IPAddresses:           cs.ips,
	}
	der, err := x509.CreateCertificate(rand.Reader, tpl, tpl, &key.PublicKey, key)
	if err != nil {
		log.Fatalf("签证书失败: %v", err)
	}
	cb := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
	kb, _ := x509.MarshalECPrivateKey(key)
	kb = pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: kb})
	if err := os.MkdirAll(cs.dir, 0700); err == nil {
		os.WriteFile(cs.certPath, cb, 0600)
		os.WriteFile(cs.keyPath, kb, 0600)
	}
	cert, err := tls.X509KeyPair(cb, kb)
	if err != nil {
		log.Fatalf("加载生成证书失败: %v", err)
	}
	cs.cert = cert
}

func newCertStore(dir string) *certStore {
	cs := &certStore{
		dir:      dir,
		certPath: filepath.Join(dir, "kmod.crt"),
		keyPath:  filepath.Join(dir, "kmod.key"),
		learned:  filepath.Join(dir, "learned_hosts"),
	}
	cs.ips, cs.names = wantedHosts()
	for _, h := range readLines(cs.learned) {
		cs.addHostLocked(h)
	}
	if c, err := tls.LoadX509KeyPair(cs.certPath, cs.keyPath); err == nil {
		cs.cert = c
		if certCovers(cs.cert, cs.ips, cs.names) {
			return cs
		}
		log.Printf("证书未覆盖当前地址（可能换了 IP），重新签发")
	} else {
		log.Printf("无可用证书，签发自签证书")
	}
	cs.issueLocked()
	return cs
}

// 有人用没覆盖的地址访问（例如 NAS 换了 IP）就补签一张，旧的连接不受影响
func (cs *certStore) ensure(host string) {
	host = strings.TrimSpace(host)
	if host == "" {
		return
	}
	cs.mu.Lock()
	defer cs.mu.Unlock()
	ip := net.ParseIP(host)
	if ip != nil {
		if certCovers(cs.cert, []net.IP{ip}, nil) {
			return
		}
		cs.addHostLocked(ip.String())
	} else {
		if certCovers(cs.cert, nil, []string{host}) {
			return
		}
		cs.addHostLocked(host)
	}
	cs.issueLocked()
	log.Printf("检测到新访问地址 %s，证书已自动重签", host)
}

func (cs *certStore) getCertificate(*tls.ClientHelloInfo) (*tls.Certificate, error) {
	cs.mu.Lock()
	defer cs.mu.Unlock()
	return &cs.cert, nil
}

// 同端口按首字节分流：0x16 = TLS 握手
type sniffListener struct {
	net.Listener
	cfg *tls.Config
}

func (l *sniffListener) Accept() (net.Conn, error) {
	for {
		c, err := l.Listener.Accept()
		if err != nil {
			return nil, err
		}
		br := bufio.NewReader(c)
		b, err := br.Peek(1)
		if err != nil {
			c.Close()
			continue
		}
		cc := &peekConn{Conn: c, r: br}
		if b[0] == 0x16 {
			return tls.Server(cc, l.cfg), nil
		}
		return cc, nil
	}
}

type peekConn struct {
	net.Conn
	r *bufio.Reader
}

func (c *peekConn) Read(p []byte) (int, error) { return c.r.Read(p) }

func main() {
	listen := env("ROUTER_LISTEN", "0.0.0.0:8099")
	httpd := env("ROUTER_HTTPD", "127.0.0.1:8098")
	target := env("ROUTER_TARGET", "127.0.0.1:8000")
	www := env("ROUTER_WWW", "/www")
	tlsDir := env("ROUTER_TLSDIR", "/data/kmod-tls")
	cert := newCertStore(tlsDir)

	tu, err := url.Parse("http://" + target)
	if err != nil {
		log.Fatalf("ROUTER_TARGET 不合法: %v", err)
	}
	scrcpy := httputil.NewSingleHostReverseProxy(tu)
	scrcpy.FlushInterval = 50 * time.Millisecond
	scrcpy.ErrorHandler = func(w http.ResponseWriter, r *http.Request, err error) {
		log.Printf("反代 ws-scrcpy 失败 %s %s: %v", r.Method, r.URL.Path, err)
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		w.WriteHeader(http.StatusBadGateway)
		w.Write([]byte(`<!doctype html><meta charset="utf-8">
<body style="background:#171b21;color:#e6e9ef;font:14px/1.7 -apple-system,'PingFang SC',sans-serif;padding:22px">
<p><b style="color:#f0616d">连不上投屏容器</b></p>
<p>后端目标：` + target + `</p>
<p>确认 ws-scrcpy 容器在运行、宿主端口是 8000，然后返回重试。</p>
<p><a style="color:#6fa8ff" href="/cgi-bin/ws.sh">返回投屏容器</a></p></body>`))
	}

	hu, _ := url.Parse("http://" + httpd)
	web := httputil.NewSingleHostReverseProxy(hu)

	exists := func(p string) bool {
		if strings.Contains(p, "..") {
			return false
		}
		fi, err := os.Stat(filepath.Join(www, filepath.Clean("/"+p)))
		return err == nil && !fi.IsDir()
	}

	handler := func(w http.ResponseWriter, r *http.Request) {
		p := r.URL.Path
		// 用新地址访问时顺手把证书补上（NAS 换 IP 后第一次打开就生效）
		if ip := net.ParseIP(strings.TrimSpace(hostOnly(r.Host))); ip != nil {
			cert.ensure(ip.String())
		}
		if strings.Contains(strings.ToLower(r.Header.Get("Connection")), "upgrade") {
			scrcpy.ServeHTTP(w, r)
			return
		}
		if p == "/scr" {
			http.Redirect(w, r, "/scr/", http.StatusFound)
			return
		}
		if strings.HasPrefix(p, "/scr/") {
			r2 := new(http.Request)
			*r2 = *r
			u := *r.URL
			u.Path = strings.TrimPrefix(p, "/scr")
			u.RawPath = ""
			r2.URL = &u
			scrcpy.ServeHTTP(w, r2)
			return
		}
		if strings.HasPrefix(p, "/cgi-bin/") || p == "/" || exists(p) {
			web.ServeHTTP(w, r)
			return
		}
		scrcpy.ServeHTTP(w, r)
	}

	ln, err := net.Listen("tcp", listen)
	if err != nil {
		log.Fatalf("监听 %s 失败: %v", listen, err)
	}
	srv := &http.Server{
		Handler:           http.HandlerFunc(handler),
		ReadHeaderTimeout: 15 * time.Second,
	}
	log.Printf("wsrouter %s (http+https) -> scrcpy %s | httpd %s", listen, target, httpd)
	tlsCfg := &tls.Config{GetCertificate: cert.getCertificate, NextProtos: []string{"http/1.1"}}
	log.Fatal(srv.Serve(&sniffListener{Listener: ln, cfg: tlsCfg}))
}
