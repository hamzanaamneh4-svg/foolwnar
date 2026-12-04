#!/usr/bin/env python3
"""يحزم الموقعين في dist/site/_worker.js (ملف واحد على Cloudflare Pages):
  foolwnar.com      ← web/site (منيو الزبائن)
  app.foolwnar.com  ← web/app  (نظام الموظفين: دخول، كاشير، شاشة البسطة…)
كل موقع إله ترويسات أمان من ملف _headers تبعه."""
import base64, json, mimetypes, pathlib, re
root = pathlib.Path(__file__).resolve().parent.parent

def pack(folder, extra=()):
    files = {}
    for f in [*sorted(folder.rglob("*")), *extra]:
        if f.is_file() and f.name != "_headers":
            rel = "/" + (f.name if f.parent != folder and f in extra else f.relative_to(folder).as_posix())
            ct = mimetypes.guess_type(f.name)[0] or "application/octet-stream"
            if ct.startswith("text/") or ct == "application/javascript": ct += "; charset=utf-8"
            files[rel] = [ct, base64.b64encode(f.read_bytes()).decode()]
    hdr = {}
    block = re.search(r"^/\*\n((?:[ \t]+.+\n)+)", (folder / "_headers").read_text(), re.M).group(1)
    for line in block.splitlines():
        k, v = line.strip().split(":", 1); hdr[k.strip()] = v.strip()
    return files, hdr

files, hdr = pack(root / "web" / "site")
app_files, app_hdr = pack(root / "web" / "app", extra=[root / "web" / "site" / "logo.jpg"])
js = f"""const SITE={{F:{json.dumps(files)},H:{json.dumps(hdr)}}};
const APP={{F:{json.dumps(app_files)},H:{json.dumps(app_hdr)}}};
const cache=new Map();
function body(S,k,p){{const ck=k+p;let b=cache.get(ck);if(!b){{const s=atob(S.F[p][1]);b=new Uint8Array(s.length);for(let i=0;i<s.length;i++)b[i]=s.charCodeAt(i);cache.set(ck,b)}}return b}}
export default {{async fetch(req){{
  const u=new URL(req.url);
  if(u.hostname==='www.foolwnar.com'){{u.hostname='foolwnar.com';return Response.redirect(u.toString(),301)}}
  if(req.method!=='GET'&&req.method!=='HEAD')return new Response('Method Not Allowed',{{status:405,headers:{{Allow:'GET, HEAD'}}}});
  const isApp=u.hostname==='app.foolwnar.com'||u.hostname.startsWith('app.');
  const S=isApp?APP:SITE;
  let p=decodeURIComponent(u.pathname);if(p.endsWith('/'))p+='index.html';
  const hit=S.F[p],h=new Headers(S.H);
  if(!hit){{h.set('Content-Type','text/plain; charset=utf-8');return new Response('Not found',{{status:404,headers:h}})}}
  h.set('Content-Type',hit[0]);
  h.set('Cache-Control',p.endsWith('.html')||p.endsWith('.js')?'no-cache':'public, max-age=604800');
  return new Response(req.method==='HEAD'?null:body(S,isApp?'a':'s',p),{{headers:h}});
}}}};
"""
out = root / "dist" / "site"; out.mkdir(parents=True, exist_ok=True)
(out / "_worker.js").write_text(js)
print(f"site {len(files)} + app {len(app_files)} files -> {out/'_worker.js'} ({len(js)//1024} KB)")
