package main
import ("testing";"net/url";"strings")
import ("context";"net";"io";"time";"github.com/xtls/xray-core/core")
func TestRewrite(t *testing.T){
 u,_:=url.Parse("https://a.vkuser.net/hls/list")
 r:=&relay{paths:map[string]string{},urls:map[string]string{}}
 s:=r.rewrite(u,"#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nnext?secret\n#EXT-X-KEY:METHOD=AES-128,URI=\"../key\"\nhttps://bad.okcdn.ru.example/test")
 if strings.Contains(s,"secret")||!strings.Contains(s,".m3u8")||!strings.HasSuffix(s,"/blocked")||r.paths["https://a.vkuser.net/key"]=="" { t.Fatal(s) }
}

// Default outbound drops traffic. Only forced node-1 can reach this fixture.
func TestPinnedNode(t *testing.T) {
 ln,err:=net.Listen("tcp4","127.0.0.1:0")
 if err!=nil {t.Fatal(err)}
 defer ln.Close()
 go func(){
  c,e:=ln.Accept()
  if e==nil {defer c.Close();io.Copy(c,c)}
 }()
 cfg:=`{"log":{"loglevel":"none"},"outbounds":[{"protocol":"blackhole","tag":"blocked"},{"protocol":"freedom","tag":"node-1","settings":{"redirect":"`+ln.Addr().String()+`"}}]}`
 active,err=core.StartInstance("json",[]byte(cfg))
 if err!=nil {t.Fatal(err)}
 defer SmotriXrayStop()
 tr:=pinnedTransport(1)
 ctx,cancel:=context.WithTimeout(context.Background(),5*time.Second)
 defer cancel()
 if _,e:=tr.DialContext(ctx,"tcp","example.org:443");e==nil{t.Fatal("unexpected destination")}
 c,err:=tr.DialContext(ctx,"tcp","plapi.cdnvideohub.com:443")
 if err!=nil {t.Fatal(err)}
 defer c.Close()
 c.Write([]byte("x"))
 b:=make([]byte,1)
 if _,e:=io.ReadFull(c,b);e!=nil||b[0]!='x'{t.Fatal("wrong outbound",e)}
}
