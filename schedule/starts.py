# يطلع بداية دوام كل موظف بكل يوم من ملف الأسبوع (لصفحة "دوام الأسبوع" بملف الحضور)
# الاستخدام: python3 schedule/starts.py schedule/week-XXXX.json out.json
import json,re,sys
d=json.load(open(sys.argv[1]))
days=d['days']
def start_of(t):
    m=re.findall(r'\d{1,2}:\d{2}',t or '')
    return m[-1] if m else None
def clean(n): return re.sub(r'\s*\(.*?\)','',n).strip()
base={}
rows=[];unk=[]
for b in d['branches']:
    for sec,emps in b['sections']:
        for name,shift,t,ov in emps:
            for i in range(7): base[(clean(name),i)]=start_of(t)
for b in d['branches']:
    for sec,emps in b['sections']:
        for name,shift,t,ov in emps:
            for i in range(7):
                v=ov.get(str(i))
                if v is None: s=start_of(t)
                elif v=='OFF' or v.startswith('G:'): continue
                elif v.startswith('C:'):
                    s=start_of(v)
                    if not s:
                        m=re.search(r'مكان (.+)',v); s=base.get((m.group(1).split('\n')[0].strip(),i)) if m else None
                else: s=start_of(v)
                if s: rows.append((i,clean(name),b['name'],s))
                elif v is None and t=='دوام': pass
                else: unk.append((days[i][1],clean(name),v or t))
    for name,shift,ov in b.get('cover',[]):
        for i in range(7):
            v=ov.get(str(i))
            if not v or not v.startswith('C:'): continue
            s=start_of(v)
            if not s:
                m=re.search(r'مكان (.+)',v[2:].split('\n')[0]); s=base.get((m.group(1).strip(),i)) if m else None
            if s: rows.append((i,clean(name),b['name'],s))
            else: unk.append((days[i][1],clean(name),v))
out=[[f"2026-{days[i][1].split('/')[1].zfill(2)}-{days[i][1].split('/')[0].zfill(2)}",n,br,s] for i,n,br,s in sorted(rows)]
json.dump({'rows':out,'unk':unk},open(sys.argv[2],'w'),ensure_ascii=False)
print(len(out));print(unk)
