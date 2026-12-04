package main
import ("testing";"net/url";"strings")
func TestRewrite(t *testing.T){
 u,_:=url.Parse("https://a.vkuser.net/hls/list")
 r:=&relay{paths:map[string]string{},urls:map[string]string{}}
 s:=r.rewrite(u,"#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nnext?secret\n#EXT-X-KEY:METHOD=AES-128,URI=\"../key\"\nhttps://bad.okcdn.ru.example/test")
 if strings.Contains(s,"secret")||!strings.Contains(s,".m3u8")||!strings.HasSuffix(s,"/blocked")||r.paths["https://a.vkuser.net/key"]=="" { t.Fatal(s) }
}
