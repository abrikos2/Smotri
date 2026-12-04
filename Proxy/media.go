package main

import "C"
import (
 "bufio"
 "context"
 "github.com/xtls/xray-core/core"
 xnet "github.com/xtls/xray-core/common/net"
 "github.com/xtls/xray-core/common/session"
 "crypto/rand"
 "fmt"
 "io"
 "net"
 "net/http"
 "net/url"
 "regexp"
 "strings"
 "sync"
 "time"
)

type relay struct {
 sync.Mutex
 paths, urls map[string]string
 client *http.Client
 server *http.Server
}
var relays sync.Map
var attribute = regexp.MustCompile(`URI="([^"]*)"`)

func allowed(u *url.URL) bool {
 h := strings.ToLower(u.Hostname())
 return u.Scheme=="https" && u.User==nil && (u.Port()=="" || u.Port()=="443") &&
 (strings.HasSuffix(h,".vkuser.net") || strings.HasSuffix(h,".okcdn.ru"))
}

func (r *relay) path(base *url.URL, raw string, playlist bool) string {
 u,err:=base.Parse(raw)
 if err!=nil || !allowed(u) { return "/blocked" }
 r.Lock()
 defer r.Unlock()
 key:=u.String()
 if p:=r.paths[key]; p!="" { return p }
 if len(r.paths)>=50000 { return "/blocked" }
 p:="/"+rand.Text()
 if playlist || strings.HasSuffix(strings.ToLower(u.Path),".m3u8") { p+=".m3u8" }
 r.paths[key]=p
 r.urls[p]=key
 return p
}

func (r *relay) rewrite(base *url.URL, body string) string {
 lines:=strings.Split(body,"\n")
 variant:=false
 for i,line:=range lines {
  line=strings.TrimSpace(line)
  if strings.HasPrefix(line,"#") {
   if strings.HasPrefix(line,"#EXT-X-STREAM-INF:") { variant=true }
   sub:=strings.HasPrefix(line,"#EXT-X-MEDIA:") || strings.HasPrefix(line,"#EXT-X-I-FRAME-STREAM-INF:")
   lines[i]=attribute.ReplaceAllStringFunc(line,func(m string)string{
    return `URI="`+r.path(base,m[5:len(m)-1],sub)+`"`
   })
  } else if line!="" {
   lines[i]=r.path(base,line,variant)
   variant=false
  }
 }
 return strings.Join(lines,"\n")
}

func (r *relay) ServeHTTP(w http.ResponseWriter,q *http.Request) {
 r.Lock()
 target:=r.urls[q.URL.Path]
 r.Unlock()
 if target=="" || (q.Method!="GET" && q.Method!="HEAD") { http.NotFound(w,q);return }
 req,err:=http.NewRequestWithContext(q.Context(),"GET",target,nil)
 if err!=nil { w.WriteHeader(502);return }
 playlist:=strings.HasSuffix(q.URL.Path,".m3u8")
 if v:=q.Header.Get("Range"); v!="" && !playlist { req.Header.Set("Range",v) }
 res,err:=r.client.Do(req)
 if err!=nil { w.WriteHeader(502);return }
 defer res.Body.Close()
 if res.StatusCode!=200 && res.StatusCode!=206 { w.WriteHeader(res.StatusCode);return }
 reader:=bufio.NewReader(res.Body)
 prefix,_:=reader.Peek(7)
 w.Header().Set("Cache-Control","no-store")
 if string(prefix)=="#EXTM3U" {
  body,err:=io.ReadAll(io.LimitReader(reader,8<<20+1))
  if err!=nil || len(body)>8<<20 || res.StatusCode!=200 { w.WriteHeader(502);return }
  data:=r.rewrite(res.Request.URL,string(body))
  w.Header().Set("Content-Type","application/vnd.apple.mpegurl")
  http.ServeContent(w,q,"index.m3u8",time.Time{},strings.NewReader(data))
  return
 }
 if playlist { w.WriteHeader(502);return }
 for _,k:=range []string{"Content-Type","Content-Length","Content-Range","Accept-Ranges"} {
  if v:=res.Header.Get(k); v!="" { w.Header().Set(k,v) }
 }
 w.WriteHeader(res.StatusCode)
 if q.Method=="GET" { io.Copy(w,reader) }
}

//export SmotriMediaOpen
func SmotriMediaOpen(raw *C.char, port, node C.int) *C.char {
 u,err:=url.Parse(C.GoString(raw))
 if err!=nil || !allowed(u) { return nil }
 scheme:="http"
 switch port {case 10808: scheme="socks5"; case 10809,17809: default:return nil}
 proxy,_:=url.Parse(fmt.Sprintf("%s://127.0.0.1:%d",scheme,port))
 tr:=&http.Transport{Proxy:http.ProxyURL(proxy),MaxIdleConnsPerHost:8,IdleConnTimeout:30*time.Second}
 if node>=0 { tr=pinnedTransport(int(node)); if tr==nil { return nil } }
 client:=&http.Client{Transport:tr,Timeout:90*time.Second,CheckRedirect:func(req *http.Request,via []*http.Request)error{
  if !allowed(req.URL)||len(via)>5 { return fmt.Errorf("invalid redirect") }
  req.Header.Del("Referer")
  return nil
 }}
 ln,err:=net.Listen("tcp4","127.0.0.1:0")
 if err!=nil { return nil }
 r:=&relay{paths:map[string]string{},urls:map[string]string{},client:client}
 r.server=&http.Server{Handler:r,ReadHeaderTimeout:5*time.Second,IdleTimeout:30*time.Second}
 local:="http://"+ln.Addr().String()+r.path(u,u.String(),true)
 relays.Store(local,r)
 go r.server.Serve(ln)
 return C.CString(local)
}

//export SmotriMediaClose
func SmotriMediaClose(local *C.char) {
 if v,ok:=relays.LoadAndDelete(C.GoString(local));ok {
  r:=v.(*relay)
  r.server.Close()
  r.client.CloseIdleConnections()
 }
}

// Bind both the API and CDN connections to a concrete outbound on this
// instance. No OS proxy settings, local DNS or latency balancer are involved.
func pinnedTransport(node int) *http.Transport {
 coreLock.Lock()
 instance:=active
 coreLock.Unlock()
 if instance==nil || node<0 { return nil }
 return &http.Transport{MaxIdleConnsPerHost:8,IdleConnTimeout:30*time.Second,TLSHandshakeTimeout:6*time.Second,
  DialContext:func(ctx context.Context, network,addr string)(net.Conn,error){
   h,p,err:=net.SplitHostPort(addr)
   if err!=nil || p!="443" || (h!="plapi.cdnvideohub.com" && !allowed(&url.URL{Scheme:"https",Host:h})) {
    return nil,fmt.Errorf("invalid destination")
   }
   coreLock.Lock()
   defer coreLock.Unlock()
   if active!=instance { return nil,fmt.Errorf("route changed") }
   ctx=session.SetForcedOutboundTagToContext(ctx,fmt.Sprintf("node-%d",node))
   return core.Dial(ctx,instance,xnet.TCPDestination(xnet.DomainAddress(h),443))
  },
 }
}

var apiPath=regexp.MustCompile(`^/api/v1/player/sv/(playlist|video/[0-9]+)$`)

//export SmotriCVHGet
func SmotriCVHGet(raw,referer *C.char,node C.int,status *C.int)*C.char{
 *status=0
 req,err:=http.NewRequest("GET",C.GoString(raw),nil)
 if err!=nil || req.URL.Scheme!="https" || req.URL.Host!="plapi.cdnvideohub.com" || req.URL.User!=nil || !apiPath.MatchString(req.URL.EscapedPath()) {return nil}
 tr:=pinnedTransport(int(node))
 if tr==nil {return nil}
 defer tr.CloseIdleConnections()
 client:=http.Client{Transport:tr,Timeout:7*time.Second,CheckRedirect:func(*http.Request,[]*http.Request)error{return http.ErrUseLastResponse}}
 req.Header.Set("Origin","https://ru.yummyani.me")
 req.Header.Set("Referer",C.GoString(referer))
 req.Header.Set("Accept","application/json")
 res,err:=client.Do(req)
 if err!=nil{return nil}
 defer res.Body.Close()
 *status=C.int(res.StatusCode)
 if res.StatusCode!=200{return nil}
 b,err:=io.ReadAll(io.LimitReader(res.Body,8<<20+1))
 if err!=nil || len(b)>8<<20 || strings.IndexByte(string(b),0)>=0 {*status=0;return nil}
 return C.CString(string(b))
}
