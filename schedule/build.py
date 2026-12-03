"""Build weekly schedule HTML pages from a week JSON file. Usage: python3 build.py week.json outdir"""
import json, sys, html, os
w = json.load(open(sys.argv[1])); out = sys.argv[2]; os.makedirs(out, exist_ok=True)
CSS = """body{margin:0;background:#fff;font-family:'DejaVu Sans';direction:rtl}
.page{width:1960px;padding:24px}
.box{border:3px solid #000;border-radius:8px;overflow:hidden}
h1{margin:0;padding:18px;text-align:center;font-size:40px;border-bottom:3px solid #000}
h2{margin:0;padding:14px;text-align:center;font-size:26px;border-bottom:3px solid #000}
table{border-collapse:collapse;width:100%}
td,th{border:1px solid #000;text-align:center;padding:10px 6px;font-size:21px;height:30px}
th{font-size:21px}
.sec{font-weight:bold;font-size:28px;width:105px}.name{font-weight:bold;text-align:right;padding-right:14px;width:320px}
.shift{width:140px}.off{background:#d3d3d3;font-weight:bold}.g{color:#999;font-size:17px}
.c>span{display:inline-block;border:2px dashed #000;padding:4px 10px;font-weight:bold;font-size:17px;white-space:pre-line}
.t{direction:ltr;unicode-bidi:isolate}
.band td{background:#fff8dc;font-weight:bold;font-size:24px}
.legend{margin:16px 0;display:flex;gap:16px}.legend span{border:2px solid #000;border-radius:6px;padding:6px 14px;font-weight:bold;font-size:20px}
p{font-size:20px;margin:12px 0;line-height:1.6}"""
def cell(v):
    if v == "OFF": return '<td class="off">عطلة</td>'
    if v.startswith("G:"): return f'<td class="g">{html.escape(v[2:])}</td>'
    if v.startswith("C:"):
        lines = [f'<span class="t">{html.escape(l)}</span>' if any(ch.isdigit() for ch in l) else html.escape(l) for l in v[2:].split("\n")]
        return f'<td class="c"><span>{"<br>".join(lines)}</span></td>'
    return f'<td><span class="t">{html.escape(v)}</span></td>' if any(ch.isdigit() for ch in v) else f'<td>{html.escape(v)}</td>'
for b in w["branches"]:
    rows = ['<tr><th>القسم</th><th>الموظف</th><th>الشفت</th>' + "".join(f"<th>{d}<br>{n}</th>" for d, n in w["days"]) + "</tr>"]
    for sec, emps in b["sections"]:
        for i, (name, shift, t, ex) in enumerate(emps):
            r = "<tr>" + (f'<td class="sec" rowspan="{len(emps)}">{sec}</td>' if i == 0 else "")
            r += f'<td class="name">{html.escape(name)}</td><td class="shift">{shift}</td>'
            r += "".join(cell(ex.get(str(d), t)) for d in range(7)) + "</tr>"; rows.append(r)
    rows.append('<tr class="band"><td colspan="10">عمال المياومة والتغطية – كل واحد بغطي مكان اللي معطل</td></tr>')
    for i, (name, shift, ex) in enumerate(b["cover"]):
        r = "<tr>" + (f'<td class="sec" rowspan="{len(b["cover"])}">تغطية</td>' if i == 0 else "")
        r += f'<td class="name">{html.escape(name)}</td><td class="shift">{shift}</td>'
        r += "".join(cell(ex.get(str(d), "G:")) if str(d) in ex else "<td></td>" for d in range(7)) + "</tr>"; rows.append(r)
    notes = "".join(f"<p>{html.escape(n)}</p>" for n in b["notes"])
    doc = f"""<!DOCTYPE html><html lang="ar" dir="rtl"><head><meta charset="utf-8"><title>{b['name']}</title><style>{CSS}</style></head><body><div class="page">
<div class="box"><h1>{w['title']}</h1><h2>{b['name']} · {w['range']}</h2><table>{''.join(rows)}</table></div>
<div class="legend"><span style="background:#d3d3d3">عطلة</span><span style="border-style:dashed">تغطية / مكان حدا</span></div>
{notes}<p>توقيع الادارة: حمزة نعامنة</p></div></body></html>"""
    open(f"{out}/{b['file']}.html", "w").write(doc)
