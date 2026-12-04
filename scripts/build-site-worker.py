#!/usr/bin/env python3
"""يحزم web/site كاملاً (HTML + الصور) في dist/site/_worker.js لنشره على Cloudflare Pages
كملف واحد، مع ترويسات الأمان على كل رد."""
import base64, json, mimetypes, pathlib, re
root = pathlib.Path(__file__).resolve().parent.parent
site = root / "web" / "site"
files = {}
for f in sorted(site.rglob("*")):
    if f.is_file() and f.name != "_headers":
        rel = "/" + f.relative_to(site).as_posix()
        ct = mimetypes.guess_type(f.name)[0] or "application/octet-stream"
        if ct.startswith("text/"): ct += "; charset=utf-8"
        files[rel] = [ct, base64.b64encode(f.read_bytes()).decode()]
# ترويسات الأمان من _headers (قسم /*)
hdr = {}
block = re.search(r"^/\*\n((?:[ \t]+.+\n)+)", (site / "_headers").read_text(), re.M).group(1)
for line in block.splitlines():
    k, v = line.strip().split(":", 1); hdr[k.strip()] = v.strip()
js = f"""const F={json.dumps(files)};
const H={json.dumps(hdr)};
const cache=new Map();
function body(p){{let b=cache.get(p);if(!b){{const s=atob(F[p][1]);b=new Uint8Array(s.length);for(let i=0;i<s.length;i++)b[i]=s.charCodeAt(i);cache.set(p,b)}}return b}}
export default {{async fetch(req){{
  const u=new URL(req.url);
  if(u.hostname==='www.foolwnar.com'){{u.hostname='foolwnar.com';return Response.redirect(u.toString(),301)}}
  if(req.method!=='GET'&&req.method!=='HEAD')return new Response('Method Not Allowed',{{status:405,headers:{{Allow:'GET, HEAD'}}}});
  let p=decodeURIComponent(u.pathname);if(p.endsWith('/'))p+='index.html';
  const hit=F[p],h=new Headers(H);
  if(!hit){{h.set('Content-Type','text/plain; charset=utf-8');return new Response('Not found',{{status:404,headers:h}})}}
  h.set('Content-Type',hit[0]);
  h.set('Cache-Control',p.endsWith('.html')?'no-cache':'public, max-age=604800');
  return new Response(req.method==='HEAD'?null:body(p),{{headers:h}});
}}}};
"""
out = root / "dist" / "site"; out.mkdir(parents=True, exist_ok=True)
(out / "_worker.js").write_text(js)
print(f"{len(files)} files -> {out/'_worker.js'} ({len(js)//1024} KB)")
