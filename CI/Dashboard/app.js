'use strict';
const el = id => document.getElementById(id);
const modes = {quick:'Quick Test',full:'Full CI',release:'Release',scan:'Trivy scan',verify:'Kiln Verify',build:'Image build',workspace:'Workspace'};
const platforms = {macos:'macOS VM', 'linux-vm':'Linux VM', arm64:'ARM64 container', amd64:'AMD64 container', kubernetes:'Kubernetes',stack:'Stack'};
const node = (tag,text='',style='') => {
  const item = document.createElement(tag);
  item.textContent = text;
  item.className = style;
  return item;
};
const tone = status => ({Passed:'pass',Failed:'fail',Running:'run','Cleanup failed':'fail',Interrupted:'fail'})[status] || 'muted';
function duration(seconds) {
  const s = Math.max(0, Math.floor(seconds));
  if (s >= 3600) return Math.floor(s/3600)+'h '+Math.floor(s%3600/60)+'m';
  return s >= 60 ? Math.floor(s/60)+'m '+s%60+'s' : s+'s';
}
function clock(epoch) {
  return new Date(epoch*1000).toLocaleTimeString([], {hour:'numeric',minute:'2-digit'});
}
function job(r,now) {
  const card=node('section','','job'), title=node('div','','title'), label=node('div');
  const mode=modes[r.mode] || r.mode;
  const index=r.steps.findIndex(s => s.status==='Running');
  const state=index<0 ? r.status : 'Step '+(index+1)+' of '+r.steps.length;
  label.append(node('h3',r.project), node('small',mode+' · '+state));
  title.append(label,node('time',duration(now-(r.admitted || r.started))));
  card.append(title);
  for (const s of r.steps) {
    const line=node('div','','step'), body=node('div');
    const info=[platforms[s.platform] || s.platform];
    if(s.services.length) info.push('Services · '+s.services.join(', '));
    if(s.scan) info.push(s.findings===null ? 'Trivy' : s.findings+' findings');
    body.append(node('b',s.name),node('div',info.join('  ·  '),'muted'));
    line.append(node('i','',tone(s.status)),body,node('span',s.status,tone(s.status)));
    card.append(line);
  }
  return card;
}
function row(r,now,queued) {
  const line=node('div','','row'), body=node('div');
  const mode=modes[r.mode] || r.mode;
  const meta=queued ? r.stage || 'Preparing' : r.status+' · '+clock(r.finished);
  const title=queued ? duration(now-r.started)+' waiting' : duration(r.finished-(r.admitted || r.started));
  line.append(queued ? node('span',r.position ? '#'+r.position : '…','badge') : node('i','','dot '+tone(r.status)));
  body.append(node('b',r.project),node('div',mode+' · '+meta,'muted'));
  const time=node('time',title);
  if(queued && r.eta && r.eta > now) time.append(node('div','Est. '+clock(r.eta),'muted'));
  line.append(body,time);
  return line;
}
function metric(label,value,amount,max) {
  const box=node('div','','metric'), line=node('div','','line');
  line.append(node('span',label),node('b',value)); box.append(line);
  if(Number.isFinite(amount)&&max>0) {
    const meter=node('progress'); meter.max=max; meter.value=amount;
    meter.setAttribute('aria-label',label); box.append(meter);
  }
  return box;
}
function render(data) {
  const h=data.health, now=data.now;
  el('count').textContent=data.queue.length;
  el('updated').textContent='Updated '+clock(now);
  el('active').replaceChildren(...data.active.map(r => job(r,now)));
  if(!data.active.length) el('active').append(node('div',data.queue.length ? 'Waiting for the local runner' : 'Runner idle','panel empty'));
  for(const key of ['queue','recent']) {
    const list=el(key);
    list.replaceChildren(...data[key].map(r=>row(r,now,key==='queue')));
    if(!data[key].length) list.append(node('div',key==='queue'?'No jobs waiting':'No completed runs','empty'));
  }
  const gib=mib=>(mib/1024).toFixed(1);
  el('health').replaceChildren(
    metric('CPU',h.cpu==null?'Unavailable':h.cpu+'%',h.cpu,100),
    metric('Active memory',h.activeMiB==null?'Unavailable':gib(h.activeMiB)+' / '+gib(h.memoryMiB)+' GiB',h.activeMiB,h.memoryMiB),
    metric('Disk',h.freeGiB+' GiB free',h.totalGiB-h.freeGiB,h.totalGiB),
    metric('Active CI guests',h.guests));
  el('offline').hidden=true; el('pairing').hidden=true; el('board').hidden=false;
  el('status').textContent='Live'; el('status').className='live';
}
let pending=false;
async function refresh() {
  if(pending || document.hidden) return;
  pending=true;
  try {
    const result=await fetch('/api/status',{cache:'no-store',signal:AbortSignal.timeout(10000)});
    if(result.status===401) {
      el('board').hidden=true; el('offline').hidden=true; el('pairing').hidden=false;
      el('status').textContent='Pairing'; el('status').className='';
    } else if(result.ok) render(await result.json());
    else throw Error();
  } catch {
    el('offline').hidden=false; el('status').textContent='Offline'; el('status').className='';
  } finally {pending=false;}
}
el('pair').addEventListener('submit',async event=>{
  event.preventDefault();
  const button=el('pair').querySelector('button');
  button.disabled=true; el('error').textContent='';
  try {
    const response=await fetch('/pair',{method:'POST',body:el('code').value,signal:AbortSignal.timeout(10000)});
    if(!response.ok) throw Error();
    el('code').value='';
    await refresh();
  } catch {el('error').textContent='Couldn’t pair. Check the code or generate a new one on the Mac.';}
  finally {button.disabled=false;}
});
document.addEventListener('visibilitychange',refresh);
setInterval(()=>{if(el('pairing').hidden) refresh();},5000);
refresh();
