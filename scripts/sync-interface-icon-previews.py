#!/usr/bin/env python3
"""Regenerate the offline review SVGs and Canvas sheet from InterfaceIcons.json."""
from pathlib import Path
import html
import json
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "Resources/InterfaceIcons.json"
REVIEW = ROOT / "design/review/toolbar-review.html"
SHEET = ROOT / "design/review/interface-icons.html"


def main():
    catalog = json.loads(SOURCE.read_text())
    icons = catalog["icons"]
    required = {"select", "rectangle", "ellipse", "pen", "arrow", "text", "number", "mosaic", "undo", "redo", "pin", "save", "close", "copy", "more", "ocr", "translate", "refresh", "radius", "grip", "chevron", "bold", "expand", "rotate", "capture"}
    missing = required - icons.keys()
    if missing:
        raise SystemExit("Missing interface icons: " + ", ".join(sorted(missing)))
    aliases = {"brush": "mosaic", "rounded": "radius", "adjust": "radius", "reselect": "capture"}
    symbols = []
    for name, entry in list(icons.items()) + [(key, icons[value]) for key, value in aliases.items()]:
        paths = ''.join('<path d="' + html.escape(path['d'], quote=True) + '" fill="' + ('currentColor' if path.get('fill') else 'none') + '" stroke="' + ('none' if path.get('fill') else 'currentColor') + '"/>' for path in entry['paths'])
        symbols.append('<symbol id="i-' + name + '" viewBox="0 0 24 24">' + paths + '</symbol>')
    text = REVIEW.read_text()
    text = re.sub(r'<defs>.*?</defs>', '<defs>\n' + '\n'.join(symbols) + '\n</defs>', text, count=1, flags=re.S)
    text = text.replace('aria-label="拖动工具栏">⠿</button>', 'aria-label="拖动工具栏"><svg viewBox="0 0 24 24"><use href="#i-grip"/></svg></button>')
    text = text.replace('title="矩形 / 椭圆">⌄</button>', 'title="矩形 / 椭圆"><svg viewBox="0 0 24 24"><use href="#i-chevron"/></svg></button>')
    text = text.replace('data-name="文字" title="文字">T</button>', 'data-name="文字" title="文字"><svg viewBox="0 0 24 24"><use href="#i-text"/></svg></button>')
    text = text.replace("const bold=ref(el('button','bold'+(state.bold?' active':''),'B'),'O-bold','粗体');", "const bold=ref(el('button','bold'+(state.bold?' active':'')),'O-bold','粗体');bold.setAttribute('aria-label','粗体');bold.append(icon('bold'));")
    text = text.replace("scale.append(handleIcon('M5 9V5h4 M5 5l5 5 M19 15v4h-4 M19 19l-5-5'));", "scale.append(icon('expand'));")
    text = text.replace("rotate.append(handleIcon('M20 8a8 8 0 1 0 0 8 M20 3v5h-5'));", "rotate.append(icon('rotate'));")
    text = text.replace('图标为本地 SVG 近似，原生材质与字体以 App 为准。', '图标与 App 共用 24 × 24 矢量源、1.8 线宽；主图标显示为 18 × 18。')
    css = '''/* InterfaceIcons.json: same paths, dimensions and stroke as the native app. */
.tool svg,#shape-menu svg{width:18px;height:18px;flex:none;stroke:currentColor;fill:none;stroke-width:1.8;stroke-linecap:round;stroke-linejoin:round}
.tool.chevron svg{width:10px;height:10px}.tool.grip svg{width:16px;height:16px}
.bold{display:grid;place-items:center;color:#40454c;width:24px;height:24px}.bold svg{width:18px;height:18px;stroke:currentColor;fill:none;stroke-width:1.8;stroke-linecap:round;stroke-linejoin:round}
.sample .rotation-handle svg,.sample .text-scale-handle svg{width:13px;height:13px;stroke-width:1.8}
'''
    text = re.sub(r'/\* InterfaceIcons\.json:.*?\*/.*?(?=</style>)', '', text, flags=re.S)
    text = text.replace('</style>', css + '</style>')
    # SVG use elements need a viewport matching the shared 24 unit canvas.
    text = text.replace('<svg>', '<svg viewBox="0 0 24 24">')
    text = text.replace('<svg id="shape-icon">', '<svg id="shape-icon" viewBox="0 0 24 24">')
    REVIEW.write_text(text)

    labels = {"inktray-brand":"InkTray 品牌 / 菜单栏", "select":"选择", "rectangle":"矩形", "ellipse":"椭圆", "pen":"画笔", "eyedropper":"取色", "arrow":"箭头", "text":"文字", "number":"序号", "mosaic":"马赛克", "undo":"撤销", "redo":"重做", "pin":"置顶 / 贴图", "save":"保存", "close":"关闭", "copy":"复制", "more":"更多", "ocr":"文字识别", "translate":"翻译", "refresh":"刷新", "radius":"圆角", "settings":"设置", "appearance":"外观", "keyboard":"快捷键", "info":"关于", "warning":"提示", "check":"选中", "swap":"交换语言", "cpu":"模型", "send":"发送", "expand":"展开 / 缩放", "contract":"收起", "rotate":"旋转", "grip":"拖动", "chevron":"下拉", "bold":"粗体", "capture":"截图"}
    sheet = '''<!doctype html>
<html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src data: blob:; connect-src 'none'; base-uri 'none'; form-action 'none'">
<title>InkTray · 统一操作图标</title><style>
:root{color-scheme:light;--bg:#f4f6f9;--card:#fff;--ink:#40454c;--muted:#8b94a2;--border:#e1e5ed;--blue:#087fff}*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--ink);font:14px/1.5 -apple-system,BlinkMacSystemFont,sans-serif}body.dark{color-scheme:dark;--bg:#1c1e22;--card:#272a30;--ink:#e3e7ee;--muted:#919caa;--border:#393f49}main{max-width:1300px;padding:40px 30px;margin:auto}header{display:flex;gap:24px;align-items:center;margin-bottom:30px}h1{font-size:26px;letter-spacing:-.6px;margin:0 0 6px}p{color:var(--muted);margin:0;font-size:13px}header>div{flex:1}input,button{font:inherit;color:inherit;border:1px solid var(--border);border-radius:8px;background:var(--card);padding:9px 13px}button{cursor:pointer}input{width:210px}#grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(205px,1fr));gap:15px}.card{background:var(--card);border:1px solid var(--border);border-radius:13px;padding:18px;min-height:225px}.large{height:91px;display:grid;place-items:center;border-bottom:1px solid var(--border);margin:-3px 0 13px;position:relative}.large:before{content:'';width:64px;height:64px;border:1px dashed var(--border);position:absolute;border-radius:3px}.sizes{display:flex;align-items:center;justify-content:space-between;margin-top:15px}.sample{display:flex;align-items:center;gap:6px;font:10px ui-monospace,monospace;color:var(--muted)}.native-button{width:32px;height:32px;display:grid;place-items:center;border-radius:7px}.selected{background:#087fff18}.name{font-size:13px;font-weight:550}.key{font:10px ui-monospace,monospace;color:var(--muted);margin-top:3px}canvas{display:block;position:relative}.count{margin:24px 0 0;color:var(--muted);font-size:11px}@media(max-width:650px){header{align-items:flex-start;flex-wrap:wrap}header>div{flex-basis:100%}main{padding:24px 16px}#grid{grid-template-columns:repeat(2,minmax(0,1fr))}input{width:calc(100% - 100px)}}
</style></head><body><main><header><div><h1>InkTray · 统一操作图标</h1><p>24 × 24 画布 · 1.8 线宽 · 圆端与圆角 · App 与 HTML 共用同一套路径</p></div><input id="search" type="search" placeholder="搜索图标" aria-label="搜索图标"><button id="theme">深色背景</button></header><div id="grid"></div><p class="count" id="count"></p></main>
<script id="icon-data" type="application/json">__CATALOG__</script>
<script>(()=>{'use strict';
const data=JSON.parse(document.getElementById('icon-data').textContent),labels=__LABELS__,grid=document.getElementById('grid');let dark=false;
function draw(name,size,color){const canvas=document.createElement('canvas'),dpr=window.devicePixelRatio||1;canvas.width=Math.ceil(size*dpr);canvas.height=Math.ceil(size*dpr);canvas.style.width=canvas.style.height=size+'px';canvas.setAttribute('role','img');canvas.setAttribute('aria-label',labels[name]||name);const context=canvas.getContext('2d');context.scale(size*dpr/data.viewBox,size*dpr/data.viewBox);context.lineWidth=data.strokeWidth;context.lineCap='round';context.lineJoin='round';context.strokeStyle=context.fillStyle=color;for(const p of data.icons[name].paths){const path=new Path2D(p.d);if(p.fill)context.fill(path);else context.stroke(path);}return canvas;}
function render(){grid.replaceChildren();const q=document.getElementById('search').value.trim().toLowerCase(),names=Object.keys(data.icons).filter(n=>(n+' '+(labels[n]||'')+' '+data.icons[n].aliases.join(' ')).toLowerCase().includes(q)),ink=dark?'#e3e7ee':'#40454c';for(const name of names){const card=document.createElement('article');card.className='card';const large=document.createElement('div');large.className='large';large.append(draw(name,56,ink));const title=document.createElement('div');title.className='name';title.textContent=labels[name]||name;const key=document.createElement('div');key.className='key';key.textContent=name;const sizes=document.createElement('div');sizes.className='sizes';for(const [size,color,selected]of [[18,ink,false],[24,ink,false],[18,'#087fff',true]]){const sample=document.createElement('div');sample.className='sample';const button=document.createElement('span');button.className='native-button'+(selected?' selected':'');button.append(draw(name,size,color));sample.append(button,document.createTextNode(selected?'选中':size+'px'));sizes.append(sample);}card.append(large,title,key,sizes);grid.append(card);}document.getElementById('count').textContent=names.length+' / '+Object.keys(data.icons).length+' 个图标 · 本页使用 Canvas 直接绘制同源矢量，不加载图片或网络资源。';}
document.getElementById('search').addEventListener('input',render);document.getElementById('theme').addEventListener('click',()=>{dark=!dark;document.body.classList.toggle('dark',dark);document.getElementById('theme').textContent=dark?'浅色背景':'深色背景';render();});render();
})();</script></body></html>
'''
    sheet = sheet.replace('__CATALOG__', json.dumps(catalog, ensure_ascii=False).replace('<', '\\u003c')).replace('__LABELS__', json.dumps(labels, ensure_ascii=False))
    SHEET.write_text(sheet)
    if len(sys.argv) > 1:
        output = Path(sys.argv[1])
        output.mkdir(parents=True, exist_ok=True)
        (output / 'inktray-screenshot-review.html').write_text(text)
        (output / 'inktray-icon-review.html').write_text(sheet)
    print(f'Updated {REVIEW} and {SHEET}: {len(icons)} shared icons')


if __name__ == '__main__':
    main()
