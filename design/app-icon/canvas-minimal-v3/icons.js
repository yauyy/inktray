/* Minimal Inktray concepts: one flat color, two crop corners, fewer elements. */
(() => {
  'use strict';
  const FONT='-apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif';
  const palettes=[{name:'晴空蓝',color:'#2F80E7',id:'blue'},{name:'柔和靛紫',color:'#8061CB',id:'indigo'},{name:'清透青绿',color:'#269B8D',id:'teal'},{name:'珊瑚暖橙',color:'#D97959',id:'coral'},{name:'海盐蓝青',color:'#3C92AC',id:'cyan'},{name:'雾灰石墨',color:'#64738A',id:'graphite'}];
  const rr=(c,x,y,w,h,r)=>{c.beginPath();c.roundRect(x,y,w,h,r);};
  function tile(c){
    c.save();c.shadowColor='rgba(29,43,68,.12)';c.shadowBlur=20;c.shadowOffsetY=10;
    rr(c,96,96,832,832,184);c.fillStyle='#FBFCFE';c.fill();c.restore();
    rr(c,98,98,828,828,182);c.strokeStyle='#E5E9EF';c.lineWidth=2;c.stroke();
  }
  function corners(c,color){
    c.save();c.strokeStyle=color;c.lineWidth=56;c.lineCap='round';c.lineJoin='round';
    c.beginPath();c.moveTo(402,292);c.lineTo(320,292);c.quadraticCurveTo(280,292,280,332);c.lineTo(280,414);c.stroke();
    c.beginPath();c.moveTo(622,732);c.lineTo(704,732);c.quadraticCurveTo(744,732,744,692);c.lineTo(744,610);c.stroke();c.restore();
  }
  function s1(c,color){
    corners(c,color);c.save();c.fillStyle=color;
    c.beginPath();c.arc(373,427,25,0,Math.PI*2);c.fill();
    c.beginPath();c.moveTo(338,601);c.lineTo(416,483);c.quadraticCurveTo(427,468,437,483);c.lineTo(515,601);c.quadraticCurveTo(521,611,509,611);c.lineTo(344,611);c.quadraticCurveTo(332,611,338,601);c.closePath();c.fill();
    rr(c,550,443,130,48,24);c.fill();rr(c,550,555,94,48,24);c.fill();c.restore();
  }
  function s2(c,color){
    corners(c,color);c.save();c.strokeStyle=color;c.lineWidth=52;c.lineCap='round';c.lineJoin='round';
    c.beginPath();c.moveTo(349,580);c.lineTo(433,435);c.lineTo(515,558);c.lineTo(676,558);c.stroke();
    c.beginPath();c.moveTo(565,646);c.lineTo(655,646);c.stroke();c.restore();
  }
  function s3(c,color){
    corners(c,color);c.save();c.fillStyle=color;
    rr(c,374,427,278,56,28);c.fill();rr(c,374,546,186,56,28);c.fill();c.restore();
  }
  const specs=[
    {id:'S1',name:'简约图文',description:'山形与两行文字，保留直观含义',file:'inktray-S1-picture-text',draw:s1},
    {id:'S2',name:'图文连笔',description:'山形延伸为文字线，形成连续笔画',file:'inktray-S2-continuous-stroke',draw:s2},
    {id:'S3',name:'框选文字',description:'两个取景角、两行文字，最简洁',file:'inktray-S3-capture-text',draw:s3}
  ];
  function board(masters,color,dark=false){
    const canvas=document.createElement('canvas');canvas.width=1740;canvas.height=900;const c=canvas.getContext('2d');
    c.fillStyle=dark?'#1E2430':'#F5F6F8';c.fillRect(0,0,1740,900);
    c.fillStyle=dark?'#F1F5FA':'#273140';c.font=`600 40px ${FONT}`;c.fillText('映译 Inktray · 更简约的三种表达',58,82);
    c.fillStyle=dark?'#9DA8B8':'#7F8998';c.font=`24px ${FONT}`;c.fillText('减少图层与装饰，保留取景和文字',58,132);
    masters.forEach(({spec,canvas:icon},i)=>{
      const x=42+i*566,y=184;c.fillStyle=dark?'#2A3241':'#FFFFFF';rr(c,x,y,524,612,27);c.fill();
      c.drawImage(icon,x+72,y+14,380,380);
      c.textAlign='center';c.fillStyle=dark?'#F2F5FB':'#273141';c.font=`600 28px ${FONT}`;c.fillText(`${spec.id}  ${spec.name}`,x+262,y+434);
      c.fillStyle=dark?'#A2ADBD':'#8993A1';c.font=`19px ${FONT}`;c.fillText(spec.description,x+262,y+476);
      c.drawImage(icon,x+173,y+526,24,24);c.drawImage(icon,x+222,y+522,32,32);c.drawImage(icon,x+282,y+508,60,60);
      c.font=`13px ${FONT}`;c.fillText('24 px',x+185,y+589);c.fillText('32 px',x+238,y+589);c.fillText('60 px',x+312,y+589);c.textAlign='left';
    });
    c.fillStyle=dark?'#8E9AAD':'#8E99A7';c.font=`18px ${FONT}`;c.fillText(`统一 ${color.name}  ·  可切换上一轮六种配色  ·  2026.11.07`,58,862);return canvas;
  }
  function render(palette){
    const exports=[],masters=[];document.getElementById('grid').replaceChildren();
    specs.forEach(spec=>{
      const canvas=document.createElement('canvas');canvas.width=1024;canvas.height=1024;const c=canvas.getContext('2d');tile(c);spec.draw(c,palette.color);const url=canvas.toDataURL('image/png');masters.push({spec,canvas});
      for(const size of [1024,512,256,128,64,32,24,16]){
        let out=canvas;if(size!==1024){out=document.createElement('canvas');out.width=size;out.height=size;const oc=out.getContext('2d');oc.imageSmoothingEnabled=true;oc.imageSmoothingQuality='high';oc.drawImage(canvas,0,0,size,size);}
        exports.push({file:`${spec.file}-${palette.id}-${size}.png`,size,data:out.toDataURL('image/png')});
      }
      const card=document.createElement('article');card.className='card';const preview=document.createElement('div');preview.className='preview';preview.append(canvas);card.append(preview);
      const info=document.createElement('div');info.innerHTML=`<h2><span>${spec.id}</span>${spec.name}</h2><p>${spec.description}</p><div class="sizes">${[24,32,64].map(size=>`<span class="sample"><img src="${url}" width="${size}" height="${size}" alt="${size}像素">${size}px</span>`).join('')}</div><a class="button" href="${url}" download="${spec.file}-${palette.id}-1024.png">下载当前配色 PNG</a>`;card.append(info);document.getElementById('grid').append(card);
    });
    const light=board(masters,palette),dark=board(masters,palette,true),lightUrl=light.toDataURL('image/png');
    exports.push({file:'inktray-minimal-comparison.png',data:lightUrl},{file:'inktray-minimal-dark.png',data:dark.toDataURL('image/png')});
    document.getElementById('board-link').href=lightUrl;
    document.querySelectorAll('.palette button').forEach(el=>el.classList.toggle('active',el.dataset.id===palette.id));
    document.getElementById('payload').textContent=JSON.stringify({generator:'Canvas 2D',date:'2026-11-07',selectedPalette:palette,palettes,icons:specs.map(({id,name,description,file})=>({id,name,description,file:`${file}-${palette.id}`})),exports});
    window.__INKTRAY_RENDERED__=true;
  }
  palettes.forEach(p=>{const button=document.createElement('button');button.dataset.id=p.id;button.innerHTML=`<span class="dot" style="background:${p.color}"></span>${p.name}`;button.addEventListener('click',()=>render(p));document.getElementById('palette').append(button);});
  document.getElementById('theme').addEventListener('click',()=>{document.body.classList.toggle('dark');document.getElementById('theme').textContent=document.body.classList.contains('dark')?'浅色背景':'深色背景';});
  render(palettes[0]);
})();
