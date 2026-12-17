// wsrouter：把 ws-scrcpy 通过本机 8099 端口反代出去（含 WebSocket），
// 让手机不在同一局域网时也能「后端直连」打开投屏。
//
// 路由规则：
//   /cgi-bin/*、/index.html、/favicon.ico  永远走本机 httpd（控制页）
//   /scr/on   置 cookie 后跳回 /（进入投屏模式）
//   /scr/off  清 cookie 后回到投屏容器页
//   其余请求  有 cookie → 反代到 ws-scrcpy（含 WebSocket 升级）；没 cookie → httpd
package main

import (
	"log"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"strings"
	"time"
)

func env(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}

func main() {
	listen := env("ROUTER_LISTEN", "0.0.0.0:8099")
	httpd := env("ROUTER_HTTPD", "127.0.0.1:8098")
	target := env("ROUTER_TARGET", "127.0.0.1:8000")
	cookieName := env("ROUTER_COOKIE", "kmscr")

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
<p><a style="color:#6fa8ff" href="/scr/off">返回投屏容器</a></p></body>`))
	}

	hu, _ := url.Parse("http://" + httpd)
	web := httputil.NewSingleHostReverseProxy(hu)

	handler := func(w http.ResponseWriter, r *http.Request) {
		p := r.URL.Path
		switch p {
		case "/scr/on":
			http.SetCookie(w, &http.Cookie{Name: cookieName, Value: "1", Path: "/", HttpOnly: true, SameSite: http.SameSiteLaxMode})
			http.Redirect(w, r, "/", http.StatusFound)
			return
		case "/scr/off":
			http.SetCookie(w, &http.Cookie{Name: cookieName, Value: "", Path: "/", MaxAge: -1})
			http.Redirect(w, r, "/cgi-bin/ws.sh", http.StatusFound)
			return
		}
		if strings.HasPrefix(p, "/cgi-bin/") || p == "/index.html" || p == "/favicon.ico" {
			web.ServeHTTP(w, r)
			return
		}
		if c, err := r.Cookie(cookieName); err == nil && c.Value == "1" {
			scrcpy.ServeHTTP(w, r)
			return
		}
		web.ServeHTTP(w, r)
	}

	srv := &http.Server{
		Addr:              listen,
		Handler:           http.HandlerFunc(handler),
		ReadHeaderTimeout: 15 * time.Second,
	}
	log.Printf("wsrouter %s -> scrcpy %s | httpd %s", listen, target, httpd)
	log.Fatal(srv.ListenAndServe())
}
