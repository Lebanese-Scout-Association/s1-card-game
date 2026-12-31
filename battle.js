// Leader Battles: 4 leaders against 4, live, for 90 seconds. Loaded by index.html (btLoad) once the database has the s1_bt_ functions.
// The database is the referee. It sends the battle as a list of numbers plus everything that will happen if nobody taps,
// and this file plays that back. The page only ever sends "use Ultimate n" or "attack rival n".
(()=>{"use strict";
const A=window.ACE,{API,CARDS,RAR,RCOL,src,byId,esc,rpc,buzz,kicked,reduce,showTab,BT}=A;
const q=(s,r=document)=>r.querySelector(s),qa=(s,r=document)=>[...r.querySelectorAll(s)],page=q("#btPage"),tok=()=>A.auth().token,clock=()=>performance.now();
const mk=h=>{const t=document.createElement("template");t.innerHTML=h.trim();return t.content.firstElementChild};
const NET="Can't reach the server. Check your connection and try again.";
const ERR={NEED_CARDS:"You need at least 4 different leaders. Open a few more packs first.",NO_ROOM:"That battle room can't be found. Check the code, or ask for a new one.",BAD_TEAM:"One of those leaders is no longer in your booklet. Choose again.",
  THEY_LEFT:"The other player has left.",NOT_READY:"That Ultimate isn't ready yet.",OUT:"That leader is already out."};
const EXTRA=["s","a","i"],LABEL=["STR","AGI","INT"];

// ---------- the leaders' numbers ----------
let D=null;   // card id -> {s:[STR,AGI,INT], ult, fx}
async function cards(){if(!D){const l=await rpc("s1_bt_cards",{});D=new Map(l.map(c=>[c[0],{s:[c[1],c[2],c[3]],ult:c[4],fx:c[5]}]))}return D}
const power=int=>25+Math.trunc(150*int/100),hp=x=>Math.max(1,Math.round(x/100));
const FX={   // colour, long text, short text (x = strength, s = stats of the leader)
  strike:["#ff8a5c",(x,s)=>`Hits the marked rival for ${hp(x*(50+s[0])/100)} HP.`,(x,s)=>`Hit ${hp(x*(50+s[0])/100)}`],
  bolt:["#ffe45c",(x,s)=>`Lightning hits the marked rival for ${hp(x*(50+s[1])/100)} HP and goes through shields.`,(x,s)=>`Lightning ${hp(x*(50+s[1])/100)}`],
  crit:["#ffb020",x=>`Hits the marked rival for ${hp(x)} HP, with a 50% chance of ${hp(2*x)}.`,x=>`Hit ${hp(x)} or ${hp(2*x)}`],
  storm:["#7fd4ff",x=>`Hits every rival for ${hp(x)} HP.`,x=>`Hit all ${hp(x)}`],
  drain:["#d07bff",x=>`Takes ${hp(x)} HP from the marked rival over 10 seconds.`,x=>`Drain ${hp(x)}`],
  iron:["#f0d28a",x=>`Your patrol takes ${x}% less damage for 10 seconds.`,x=>`Protect ${x}%`],
  shield:["#7fd4ff",x=>`Shields your leader under attack: blocks ${hp(x)} HP.`,x=>`Shield ${hp(x)}`],
  wind:["#8ff0a8",x=>`Gives your most hurt leader ${hp(x)} HP back.`,x=>`Heal ${hp(x)}`],
  camp:["#ffa24d",x=>`Gives everyone in your patrol ${hp(x)} HP back over 10 seconds.`,x=>`Heal all ${hp(x)}`],
  strp:["#ff9a7a",x=>`+${x} STR for your patrol for 10 seconds.`,x=>`STR +${x}`],
  agip:["#8fe3a0",x=>`+${x} AGI for your patrol for 10 seconds.`,x=>`AGI +${x}`],
  intp:["#8ecbff",x=>`+${x} INT for your patrol for 10 seconds. Use it before your other Ultimates.`,x=>`INT +${x}`],
  allp:["#ffe27a",x=>`+${x} on all three stats for your patrol for 10 seconds.`,x=>`All stats +${x}`],
  weak:["#c3a0ff",x=>`Rivals lose ${x} on all three stats for 10 seconds.`,x=>`Rivals −${x} stats`],
  mark:["#ff6b6b",x=>`Rivals take ${x}% more damage for 10 seconds.`,x=>`Rivals +${x}% damage`]};
const amounts=(d,int)=>d.fx.map(([k,b])=>[k,Math.trunc(b*power(int)/100)]);
const longText=d=>amounts(d,d.s[2]).map(([k,x])=>FX[k]?FX[k][1](x,d.s):"").join(" ");
const shortText=(d,s)=>amounts(d,s[2]).map(([k,x])=>FX[k]?FX[k][2](x,s):"").join(" · ");
const stats=s=>`<div class="btst">${s.map((v,i)=>`<span class="${EXTRA[i]}" aria-label="${LABEL[i]} ${v}"><b>${LABEL[i]} ${v}</b></span>`).join("")}</div>`;
const hue=u=>{let x=0;for(const c of String(u))x=(x*31+c.codePointAt(0))%360;return x};
const avatar=(p,s=40)=>`<span class="btav" style="--s:${s}px;--h:${hue(p.name)}">${p.pic&&byId(p.pic)?`<img src="${src(byId(p.pic))}" alt="">`:esc((String(p.name).trim()[0]||"?").toUpperCase())}</span>`;

// ---------- one room at a time ----------
let R=null,MEP=A.first.player||null,screen="",busy=false,asked=0,polling=false,note="",sel=[],sortBy="all",pickEnd=0;
const active=()=>R&&["waiting","picking","live"].includes(R.status);
const say=t=>{note=t||"";const m=q("#btMsg");if(m)m.textContent=note};
async function call(fn,args){
  const a=clock(),r=await rpc(fn,{p_token:tok(),...args}),b=clock();
  if(r&&r.error==="NO_SESSION"){kicked();throw Error("NO_SESSION")}
  if(r&&typeof r.now==="number")sync(r.now,(a+b)/2,b-a,r.room);
  return r;
}
// the server's clock, taken from the quickest answer so far
let off=0,rtt=1e9,offRoom=0;
function sync(now,at,took,room){if(room!==offRoom){offRoom=room;rtt=1e9}if(took<rtt){rtt=took;off=now-at}else rtt+=15}
const now=()=>clock()+off;

let from=0;   // answers about rooms before this one come too late: ignore them
function take(r){
  if(!r||!r.room||r.room<from)return;
  from=r.room;
  if(R&&R.room===r.room&&r.ver<R.ver)return;                             // an older message that arrived late
  const fresh=!R||R.room!==r.room,was=fresh?"":R.status;
  if(!r.code){if(!fresh){R.away=r.away;net(true)}return}                   // nothing changed
  if(!fresh&&r.ver===R.ver&&r.status===R.status){R.away=r.away;R.next=r.next;R.theirs=r.theirs;net(true);if(screen==="res")resNext();if(screen==="pick")pickState();return}
  R=r;net(true);live();
  if(r.status==="picking"){if(was!=="picking"||fresh){sel=r.mine?[...r.mine]:lastTeam();pickEnd=clock()+r.left*1000;buzz(40);if(!page.classList.contains("on"))showTab("battle")}draw()}
  else if(r.status==="live"||(r.status==="over"&&V&&V.room===r.room&&!V.closed))arena(r);
  else draw();
}
const lastTeam=()=>{try{return JSON.parse(localStorage.getItem("s1-bt-team")||"[]").filter(i=>A.owned()[i]>0&&byId(i)).slice(0,4)}catch(e){return[]}};
let misses=0;function net(ok){misses=ok?0:misses+1;const n=q("#btNet");if(n)n.hidden=misses<2}
setInterval(async()=>{
  if(!R||polling||!A.auth())return;
  let every=R.status==="waiting"?(wsOn?4000:2000):R.status==="picking"?(wsOn?4000:2000):R.status==="live"?(now()>R.end?500:wsOn?4000:1300):screen==="res"&&clock()-overAt<90000?3000:0;
  if(document.hidden&&R.status!=="live")every*=2;
  if(!every||clock()-asked<every)return;
  polling=true;asked=clock();
  try{take(await call("s1_bt_state",{p_room:R.room,p_ver:R.status==="live"?R.ver:-1}))}catch(e){net(false)}
  polling=false;
},250);

// ---------- live connection: the database sends every change straight to this player's own secret channel ----------
let ws=null,wsOn=false,wsKey="",beat=0,ref=0,again=0;
const send=(topic,event,payload)=>{if(ws&&ws.readyState===1)ws.send(JSON.stringify({topic,event,payload,ref:String(++ref)}))};
function live(){
  const key=R&&(active()||R.status==="over")?R.key:"";
  if(key===wsKey&&(ws||!key))return;
  wsKey=key;wsOn=false;clearInterval(beat);clearTimeout(again);if(ws){const o=ws;ws=null;o.onclose=o.onerror=o.onmessage=null;try{o.close()}catch(e){}}
  if(!key||!window.WebSocket)return;
  const topic="realtime:s1-bt-"+key;let w;
  try{w=new WebSocket(API.url.replace(/^http/,"ws").replace(/\/+$/,"")+"/realtime/v1/websocket?apikey="+encodeURIComponent(API.key)+"&vsn=1.0.0")}catch(e){return}
  ws=w;
  w.onopen=()=>{send(topic,"phx_join",{config:{broadcast:{ack:false,self:false},presence:{key:""},postgres_changes:[],private:false}});beat=setInterval(()=>send("phoenix","heartbeat",{}),25000)};
  w.onmessage=e=>{let d;try{d=JSON.parse(e.data)}catch(x){return}
    if(d.topic!==topic)return;
    if(d.event==="phx_reply"&&d.payload&&d.payload.status==="ok")wsOn=true;
    else if(d.event==="phx_close"||d.event==="phx_error")w.close();
    else if(d.event==="broadcast"&&d.payload&&d.payload.event==="bt"){const r=d.payload.payload;if(r&&R&&r.room===R.room){if(typeof r.now==="number"&&offRoom!==r.room)sync(r.now,clock(),2500,r.room);take(r)}}};
  w.onclose=w.onerror=()=>{if(ws!==w)return;ws=null;wsOn=false;clearInterval(beat);again=setTimeout(()=>{if(wsKey===key&&!ws){wsKey="";live()}},3000)};
}

// ---------- pages: lobby, waiting, choosing, result ----------
const seg=on=>`<div class="tseg" role="group" aria-label="Games"><button type="button" data-go="battle" class="${on==="battle"?"on":""}" aria-pressed="${on==="battle"}">Battles</button><button type="button" data-go="draft" class="${on==="draft"?"on":""}" aria-pressed="${on==="draft"}">Draft</button></div>`;
const head=(t,s)=>`<div class="wrap">${seg("battle")}<div class="bookhead"><div><h2>${t}</h2><p class="sub">${s}</p></div></div>`;
const record=p=>{const n=p.wins+p.losses+p.draws;return `<div class="btrec"><div><b>${p.wins}</b>won</div><div><b>${p.losses}</b>lost</div><div><b>${p.draws}</b>draw${p.draws===1?"":"s"}</div><div><b>${n?Math.round(100*p.wins/n)+"%":"–"}</b>win rate</div></div>`};
function draw(){
  const s=!R||R.status==="cancelled"?"lobby":R.status==="waiting"?"wait":R.status==="picking"?"pick":"res";
  if(R&&R.status==="cancelled"){const why=R.reason==="no_pick"?"The battle was called off: a team wasn't chosen in time.":screen==="pick"&&!leaving?"The other player left, so the battle was called off.":"";from=R.room+1;R=null;live();note=why}
  leaving=false;screen=s;({lobby,wait,pick,res:result})[s]();
}
let leaving=false;
function lobby(){
  const me=MEP||{name:A.auth().username,wins:0,losses:0,draws:0};
  page.innerHTML=head("Leader Battles","Choose 4 of your leaders and fight another player, live. It lasts 90 seconds.")+`<div class="btcol">
  <p class="btmsg" id="btMsg" role="alert">${esc(note)}</p>
  <div class="btcard btmain"><h3>Quick battle</h3><p>Get matched with the next player who is looking for a battle.</p><button class="btn" data-do="quick" type="button">Find an opponent</button></div>
  <div class="btcard"><h3>Play with a friend</h3><div class="btrow"><button class="btn ghost" data-do="create" type="button">Create a room</button></div>
    <form class="btrow" id="btJoin"><input class="btin" id="btCode" maxlength="5" autocomplete="off" autocapitalize="characters" spellcheck="false" placeholder="Room code" aria-label="Room code"><button class="btn ghost" type="submit">Join</button></form></div>
  <div class="btcard"><h3 style="display:flex;align-items:center;gap:10px">${avatar(me,44)}<span style="overflow-wrap:anywhere">${esc(me.name)}</span></h3>${record(me)}<div class="btrow"><button class="btn ghost" data-do="pic" type="button">Profile picture</button><button class="btn ghost" data-do="top" type="button">Battle leaderboard</button></div></div>
  <div class="btcard"><h3>How it works</h3><ul class="bthow">
    <li>All 8 leaders fight at the same time and <b>attack by themselves</b>. Everyone starts with 100 HP.</li>
    <li><b>Tap your leader</b> or the button to use an Ultimate. It needs 30 seconds to come back, and your patrol waits 2 seconds between two Ultimates.</li>
    <li><b>Tap a rival</b> to mark them: your whole patrol attacks the marked one.</li>
    <li><b>STR</b> hits harder. <b>AGI</b> attacks faster and dodges more. <b>INT</b> makes the Ultimate stronger.</li>
    <li>When a leader is out, the others in that patrol fight harder.</li>
    <li>Knock out all 4 rivals, or have more HP left after 90 seconds.</li></ul>
    <button class="btn ghost" data-do="look" type="button">See my leaders' stats</button></div></div></div>`;
}
function wait(){
  const link=location.origin+location.pathname+"?battle="+R.code;
  page.innerHTML=head(R.private?"Your battle room":"Looking for an opponent",R.private?"The battle starts when your friend joins.":"Stay here. You can open other pages too, the battle will find you.")+`<div class="btcol"><div class="btcard">
  ${R.private?`<p style="text-align:center">Room code</p><div class="btcode">${esc(R.code)}</div><button class="btn" data-do="share" data-link="${esc(link)}" type="button">Invite a friend</button>`:""}
  <div class="btwait" role="status"><i></i><span>${R.private?"Waiting for the other player…":"Searching…"}</span></div>
  <button class="btn ghost" data-do="leave" type="button">Cancel</button><p class="btmsg" id="btMsg" role="alert">${esc(note)}</p></div></div></div>`;
}
const SORT=[["all","All"],["0","STR"],["1","AGI"],["2","INT"]];
function mineSorted(){const o=A.owned(),l=CARDS.filter(c=>o[c.id]>0&&D.has(c.id));return sortBy==="all"?l.sort((a,b)=>a.r-b.r||a.id-b.id):l.sort((a,b)=>D.get(b.id).s[sortBy]-D.get(a.id).s[sortBy])}
const tile=(c,on)=>{const d=D.get(c.id);return `<button type="button" class="btl${on?" on":""}" data-card="${c.id}" style="--rc:${RCOL[c.r]}" aria-pressed="${!!on}" aria-label="${esc(c.name)}"><img src="${src(c)}" alt="" loading="lazy" decoding="async">${stats(d.s)}<strong>${esc(d.ult)}</strong><small>${esc(longText(d))}</small></button>`};
const sorter=()=>`<div class="tseg" role="group" aria-label="Sort by">${SORT.map(([k,t])=>`<button type="button" data-sort="${k}" class="${String(sortBy)===k?"on":""}">${t}</button>`).join("")}</div>`;
async function pick(){
  if(!D){page.innerHTML=head("Choose 4 leaders","")+'<div class="btwait"><i></i><span>Loading your leaders…</span></div></div>';try{await cards()}catch(e){setTimeout(()=>{if(screen==="pick")pick()},1500);return}if(screen!=="pick")return}
  const foe=R.me?R.a:R.b;
  page.innerHTML=head("Choose 4 leaders","You play against "+esc(foe.name)+".")+`<div class="btpickbar"><div class="btslots" id="btSlots"></div><div class="btrow"><span class="btclock" id="btClock"></span><button class="btn" id="btLock" data-do="lock" type="button">Lock in</button><button class="btn ghost" data-do="leave" type="button" style="flex:0 1 96px;padding:12px 8px">Leave</button></div><p class="btmsg" id="btMsg" role="alert">${esc(note)}</p></div><p class="tnote">You play against <b style="color:var(--ink)">${esc(foe.name)}</b>. Tap a leader to add or remove them.</p>${sorter()}<div class="btgrid" id="btGrid"></div></div>`;
  grid();pickState();
}
function grid(){const g=q("#btGrid");if(g)g.innerHTML=mineSorted().map(c=>tile(c,sel.includes(c.id))).join("")}
function pickState(){
  const s=q("#btSlots");if(!s||!R||R.status!=="picking")return;const locked=!!R.mine;
  s.innerHTML=[0,1,2,3].map(i=>{const c=byId(sel[i]);return `<button type="button" data-slot="${i}" class="${c?"f":""}" aria-label="${c?esc(c.name)+", tap to take out":"Empty place"}"${locked?" disabled":""}>${c?`<img src="${src(c)}" alt="">`:i+1}</button>`}).join("");
  const b=q("#btLock");b.disabled=locked||sel.length<4||busy;b.textContent=locked?"Waiting for the other player…":sel.length<4?`Choose ${4-sel.length} more`:"Lock in";
  if(!note)q("#btMsg").textContent=R.theirs&&!locked?"The other player is ready.":"";
}
setInterval(()=>{
  const c=q("#btClock");if(screen!=="pick"||!c||!R||R.status!=="picking")return;const s=Math.max(0,Math.ceil((pickEnd-clock())/1000));c.textContent=s;c.classList.toggle("low",s<=10);
  if(s<=1&&sel.length===4&&!R.mine&&!busy)lock();
},250);
async function lock(){
  if(busy||!R||R.status!=="picking"||sel.length<4)return;busy=true;say("");pickState();
  try{const r=await call("s1_bt_pick",{p_room:R.room,p_cards:sel.slice(0,4)});
    if(r.ok){try{localStorage.setItem("s1-bt-team",JSON.stringify(sel))}catch(e){}busy=false;take(r)}else say(ERR[r.error]||NET)}
  catch(e){say(NET)}
  busy=false;pickState();
}
let overAt=0;
function result(){
  const st=R.st,me=R.me,foe=1-me,P=[R.a,R.b],won=R.winner===2?"even":R.winner===me?"won":"lost";
  const why=R.reason==="left"?(won==="won"?`${esc(P[foe].name)} left the battle.`:"You left the battle."):R.reason==="ko"?(won==="won"?"All rivals are out!":won==="lost"?"Your whole patrol is out.":"Both patrols went out at the same moment."):won==="even"?"Time is up, and both patrols have the same HP.":"Time is up. More HP left wins.";
  const sum=a=>[0,1,2,3].reduce((n,j)=>n+Math.ceil(st[(a*4+j)*25]/100),0);
  const rows=a=>`<div class="btcard"><h3>${esc(P[a].name)}</h3><div class="btsum"><div class="hd"><span></span><span>Leader</span><span>HP</span><span>Damage</span><span>Healed</span></div>${[0,1,2,3].map(j=>{const o=(a*4+j)*25,c=byId(R.teams[a][j]);return `<div class="${st[o]>0?"":"o"}"><img src="${src(c)}" alt=""><span>${esc(c.name)}</span><span>${st[o]>0?Math.ceil(st[o]/100):"Out"}</span><span>${Math.round(st[o+22]/100)}</span><span>${Math.round(st[o+23]/100)}</span></div>`}).join("")}</div></div>`;
  page.innerHTML=`<div class="wrap">${seg("battle")}<div class="btcol"><div class="btcard btmain btres ${won}"><h2>${won==="won"?"Victory!":won==="lost"?"Defeat":"Draw"}</h2><p>${why}</p>
  <div class="btscore"><div>${avatar(P[me],52)}<b>${sum(me)}</b><span>${esc(P[me].name)}</span></div><span>HP left</span><div>${avatar(P[foe],52)}<b>${sum(foe)}</b><span>${esc(P[foe].name)}</span></div></div>
  <button class="btn" id="btAgain" data-do="rematch" type="button">Rematch</button><p class="btmsg" id="btMsg" role="alert">${esc(note)}</p><button class="btn ghost" data-do="home" type="button">Back to Battles</button></div>${rows(me)}${rows(foe)}</div></div>`;
  resNext();
}
function resNext(){const b=q("#btAgain");if(b&&R&&R.next)b.textContent=`${(R.me?R.a:R.b).name} wants a rematch: accept`}

async function play(mode,x={}){
  if(busy)return;busy=true;say("");const old=R;
  try{const r=await call("s1_bt_play",{p_mode:mode,p_code:x.code||null,p_room:x.room||null});
    if(r.ok){R=null;V=null;note="";from=r.room;take(r);scrollTo(0,0)}else{R=old;say(ERR[r.error]||NET)}
  }catch(e){R=old;say(NET)}
  busy=false;if(screen==="pick")pickState();
}
async function leave(){
  if(!R)return;const id=R.room;leaving=true;
  try{const r=await call("s1_bt_leave",{p_room:id});if(r.ok)take(r)}catch(e){leaving=false;say(NET)}
}
async function share(link){
  const text="Fight me in Leader Battles! Room code "+R.code;
  try{if(navigator.share){await navigator.share({title:"Leader Battles",text,url:link});return}}catch(e){if(e&&e.name==="AbortError")return}
  try{await navigator.clipboard.writeText(text+"\n"+link);say("Copied. Paste it in a message to your friend.")}catch(e){say(link)}
}
async function look(){
  screen="look";page.innerHTML=head("My leaders","These numbers are only for the game. Every leader gets the same number of points, spread differently.")+`<button class="btn ghost" data-do="home" type="button" style="margin-bottom:12px">Back</button>${sorter()}<div class="btgrid" id="btGrid"><div class="btwait"><i></i></div></div></div>`;
  try{await cards();if(screen==="look")grid()}catch(e){const g=q("#btGrid");if(g)g.textContent=NET}
}
page.addEventListener("submit",e=>{e.preventDefault();const c=q("#btCode").value.trim().toUpperCase();if(c.length!==5){say("The room code has 5 letters.");return}play("join",{code:c})});
page.addEventListener("click",e=>{
  const b=e.target.closest("button");if(!b)return;const d=b.dataset;
  if(d.go){if(d.go!=="battle")showTab(d.go);return}
  if(d.sort!==undefined){sortBy=d.sort==="all"?"all":+d.sort;qa("[data-sort]",page).forEach(x=>x.classList.toggle("on",x===b));grid();return}
  if(d.card&&screen==="pick"&&!R.mine&&!busy){const id=+d.card,i=sel.indexOf(id);if(i>=0)sel.splice(i,1);else if(sel.length<4)sel.push(id);else return;say("");b.classList.toggle("on",i<0);b.setAttribute("aria-pressed",i<0);pickState();return}
  if(d.slot!==undefined&&!R.mine){const id=sel[+d.slot];if(id===undefined)return;sel.splice(+d.slot,1);grid();pickState();return}
  switch(d.do){
    case"quick":case"create":play(d.do);break;
    case"rematch":play("rematch",{room:R.room});break;
    case"home":from=R?R.room+1:from;R=null;V=null;note="";live();refresh();draw();scrollTo(0,0);break;
    case"leave":leave();break;case"lock":lock();break;case"share":share(d.link);break;case"look":look();break;case"pic":choosePic();break;
    case"top":boardOn=true;showTab("board");break;
  }
});
async function refresh(){try{const r=await call("s1_bt_state",{p_room:null,p_ver:-1});if(r.room)take(r);else if(r.player){MEP=r.player;if(screen==="lobby")lobby();setPic()}}catch(e){}}

// ---------- the arena ----------
let V=null,raf=0;   // V: what is on the screen. S = the 210 numbers, ev = what comes next
const L=25,LATE=250,bar=q(".btar")||document.body.appendChild(mk('<div class="btar" id="btArena" role="dialog" aria-modal="true" aria-label="Battle"></div>'));
const teamOf=l=>V.teams[l>>2][l&3],data=l=>D.get(teamOf(l))||{s:[50,50,50],ult:"Ultimate",fx:[]};
async function arena(r){
  if(!D){try{await cards()}catch(e){setTimeout(()=>{if(R===r)arena(r)},1200);return}if(!R||R.room!==r.room)return;r=R}
  if(!V||V.room!==r.room){
    V={room:r.room,me:r.me,teams:r.teams,S:[...r.st],ev:[...(r.fut||[])],t0:r.t0,ver:r.ver,seen:new Set(),next:null,sent:{},aim:-1,over:null,say:0,closed:false};
    for(const e of r.log||[])V.seen.add(e[0]+":"+e[2]);
    screen="arena";build();cancelAnimationFrame(raf);raf=requestAnimationFrame(frame);
  }else if(r.ver>V.ver){V.next=r;V.sent={};if(r.st[200+V.me*5]===V.aim)V.aim=-1}
  if(r.status==="over")V.over=r;
}
function unit(l,mine){const c=byId(teamOf(l));return `<button type="button" class="btu" data-l="${l}" style="--rc:${RCOL[c.r]}" aria-label="${esc(c.name)}"><span class="f"><img src="${src(c)}" alt=""><span class="cd" hidden></span></span><span class="hp"><i></i><u></u><b>100</b></span><span class="st"></span></button>`}
function build(){
  const me=V.me,P=[R.a,R.b],side=a=>[0,1,2,3].map(j=>unit(a*4+j)).join("");
  bar.innerHTML=`<div class="btin2"><div class="bttop"><div class="btp">${avatar(P[me],36)}<div><div class="n">${esc(P[me].name)}</div><div class="t"><i id="btT0"></i></div><div class="q" id="btQ0"></div></div></div>
  <div><div class="bttime" id="btTime">90</div><button type="button" class="btx" id="btLeave">Leave</button></div>
  <div class="btp r"><div><div class="n">${esc(P[1-me].name)}</div><div class="t"><i id="btT1"></i></div><div class="q" id="btQ1"></div></div>${avatar(P[1-me],36)}</div></div>
  <div class="btside" id="btFoe">${side(1-me)}</div>
  <div class="btmid"><div class="btefs" id="btE1"></div><div class="btsay" id="btSay" aria-live="polite"></div><div class="btefs" id="btE0"></div></div>
  <div class="btside" id="btMine">${side(me)}</div>
  <div class="btults">${[0,1,2,3].map(j=>{const d=data(me*4+j);return `<button type="button" class="btb" data-u="${j}"><b>${esc(d.ult)}</b><small></small><em></em><i></i></button>`}).join("")}</div>
  <canvas class="btfx" id="btFx"></canvas><div class="btnet" id="btNet" hidden>Connection lost. Trying again…</div>
  <div class="btveil" id="btVeil"><div class="btvs">${avatar(P[me],64)}<strong>${esc(P[me].name)}</strong><span class="v">VS</span><strong>${esc(P[1-me].name)}</strong>${avatar(P[1-me],64)}<span class="c" id="btCount"></span></div></div></div>`;
  V.el=[];qa(".btu",bar).forEach(b=>{const l=+b.dataset.l;V.el[l]={b,f:q(".f",b),cd:q(".cd",b),hp:q(".hp",b),hi:q(".hp i",b),hb:q(".hp b",b),st:q(".st",b)}});
  V.ub=qa(".btb",bar).map(b=>({b,s:q("small",b),e:q("em",b)}));
  bar.classList.add("on");document.documentElement.style.overflow="hidden";fxSize();paint(now()-LATE);
}
function closeArena(){if(V)V.closed=true;cancelAnimationFrame(raf);bar.classList.remove("on");bar.innerHTML="";document.documentElement.style.overflow=""}
// boosts and stats of this moment, the same sums as in the database (s1_bt_now)
function sums(S,t){const g=[[0,0,0,0,0],[0,0,0,0,0]];for(let l=0;l<8;l++){const o=l*L;if(S[o+9]<=t)continue;const a=g[l>>2],b=g[1-(l>>2)];for(let k=0;k<4;k++)a[k]+=S[o+10+k];for(let k=0;k<3;k++)b[k]-=S[o+14];b[4]+=S[o+15]}
  return Array.from({length:8},(_,l)=>[0,1,2].map(k=>Math.max(1,Math.min(150,S[l*L+6+k]+g[l>>2][k]))))}
const centre=l=>{const r=V.el[l].f.getBoundingClientRect(),p=q(".btin2",bar).getBoundingClientRect();return[r.left-p.left+r.width/2,r.top-p.top+r.height/2,r.width]};
function num(l,t,c=""){const[x,y,w]=centre(l),n=mk(`<span class="btnum ${c}">${t}</span>`);n.style.left=x+(Math.random()-.5)*w*.5+"px";n.style.top=y+"px";q(".btin2",bar).append(n);
  if(n.animate&&!reduce)n.animate([{opacity:0,translate:"0 10px",scale:.6},{opacity:1,translate:"0 -8px",scale:1.15,offset:.2},{opacity:1,translate:"0 -24px",scale:1,offset:.7},{opacity:0,translate:"0 -40px"}],{duration:1000,easing:"ease-out"}).onfinish=()=>n.remove();else setTimeout(()=>n.remove(),800)}
const shake=(l,h=5)=>{if(!reduce&&V.el[l].f.animate)V.el[l].f.animate([{translate:"0"},{translate:h+"px 0"},{translate:-h+"px 0"},{translate:h/2+"px 0"},{translate:"0"}],{duration:240})};
function lunge(l,d,big){if(reduce||!V.el[l].b.animate)return;const[a,b]=centre(l),[c,e]=centre(d),m=big?.3:.2;V.el[l].b.animate([{translate:"0",zIndex:7},{translate:`${(c-a)*m}px ${(e-b)*m}px`,zIndex:7,offset:.45},{translate:"0",zIndex:7}],{duration:big?420:320,easing:"cubic-bezier(.3,.1,.3,1)"})}
const lose=(l,x)=>{const o=l*L;V.S[o]=Math.max(0,V.S[o]-x)},gain=(l,x)=>{const o=l*L;if(V.S[o]>0)V.S[o]=Math.min(1e4,V.S[o]+x)};
function next(){const S=V.S;for(let a=0;a<2;a++){const e=(1-a)*4;if(S[(e+S[200+a*5])*L]>0)continue;let b=-1;for(let j=0;j<4;j++)if(S[(e+j)*L]>0&&(b<0||S[(e+j)*L]<S[(e+b)*L]))b=j;if(b>=0)S[200+a*5]=b}}
// play one thing that happened. apply=false: only show it, the numbers already contain it
function happen(e,apply=true,show=true,from=V.S){
  const[t,k,l,d,x,so]=e,S=V.S;
  if(k==="h"){if(apply){lose(d,x);S[d*L+4]-=so}if(show){lunge(l,d);setTimeout(()=>{if(!V||V.closed)return;shake(d);burst(d,"#ffb08a",5);if(so)num(d,"−"+hp(so),"b");if(x)num(d,"−"+hp(x))},reduce?0:130)}}
  else if(k==="d"){if(apply){lose(d,x);S[d*L+4]-=so}if(show){burst(d,"#d07bff",7);if(x)num(d,"−"+hp(x))}}
  else if(k==="m"){if(show){lunge(l,d);setTimeout(()=>V&&!V.closed&&num(d,"Dodge","m"),reduce?0:130)}}
  else if(k==="c"){if(apply)gain(d,x);if(show){rise(d,"#8ff0a8",4);num(d,"+"+hp(x),"h")}}
  else if(k==="o"){if(apply){S[l*L]=0;S[200+(l>>2)*5+2]--;next()}if(show){burst(l,"#ffffff",22);tell(`${name(l)} is out`,l>>2===V.me?"The others fight harder now.":"","#ff8d7d")}}
  else if(k==="u")ultimate(e,apply,show,from);
}
const name=l=>byId(teamOf(l)).name.replace(/^Ch\. /,"");
function ultimate([t,,l,goal,res],apply,show,from){   // from = the numbers just before it
  const key=t+":"+l;if(V.seen.has(key))return;V.seen.add(key);
  const S=V.S,o=l*L,a=l>>2,d=data(l),st=sums(from,t)[l],am=amounts(d,st[2]);
  if(apply){
    S[o+3]=t+30000;S[200+a*5+1]=t+2000;S[200+a*5+3]=0;S[o+9]=t+10000;for(let i=10;i<=20;i++)S[o+i]=0;
    for(const[k,x]of am){if(k==="strp"||k==="allp")S[o+10]+=x;if(k==="agip"||k==="allp")S[o+11]+=x;if(k==="intp"||k==="allp")S[o+12]+=x;if(k==="iron")S[o+13]=x;if(k==="weak")S[o+14]=x;if(k==="mark")S[o+15]=x}
    for(const r of res){if(r[0]==="x"){lose(r[1],r[2]);S[r[1]*L+4]-=r[3]}else if(r[0]==="c")gain(r[1],r[2]);else if(r[0]==="s"){S[r[1]*L+4]=r[2];S[r[1]*L+5]=t+10000}}
  }
  if(!show)return;
  buzz(a===V.me?25:12);
  const col=(FX[d.fx[0]&&d.fx[0][0]]||["#fff"])[0];tell(d.ult,name(l)+" · "+am.map(([k,x])=>FX[k]?FX[k][2](x,st):"").join(" · "),col);
  const E=V.el[l];if(!reduce&&E.b.animate)E.b.animate([{scale:1,zIndex:8},{scale:1.22,zIndex:8,offset:.3},{scale:1,zIndex:8}],{duration:620,easing:"ease-out"});ring(l,col,1.5);
  const all=s=>[0,1,2,3].map(j=>s*4+j).filter(j=>S[j*L]>0),hits=res.filter(r=>r[0]==="x"),dbl=res.some(r=>r[0]==="k"&&r[1]);
  setTimeout(()=>{if(!V||V.closed)return;
    for(const[k]of am){const c=(FX[k]||["#fff"])[0];
      if(k==="strike"||k==="crit"){lunge(l,goal,true);slash(goal,c);burst(goal,c,dbl?34:18)}
      else if(k==="bolt"){zap(l,goal,c);burst(goal,c,16)}
      else if(k==="storm")hits.forEach(r=>{zap(null,r[1],c);burst(r[1],c,8)});
      else if(k==="drain"){zap(goal,l,c);ring(goal,c,1)}
      else if(k==="iron"||k==="allp")all(a).forEach(j=>ring(j,c,1.1));
      else if(k==="shield")res.filter(r=>r[0]==="s").forEach(r=>{ring(r[1],c,1.4);num(r[1],"Shield","b")});
      else if(k==="wind")res.filter(r=>r[0]==="c").forEach(r=>rise(r[1],c,20));
      else if(k==="weak"||k==="mark")all(1-a).forEach(j=>ring(j,c,1.1));
      if(["camp","strp","agip","intp","allp"].includes(k))all(a).forEach(j=>rise(j,c,9));
    }
    const per={};for(const r of hits)(per[r[1]]??=[0,0])[0]+=r[2],per[r[1]][1]+=r[3];
    for(const j in per){shake(+j,8);if(per[j][1])num(+j,"−"+hp(per[j][1]),"b");if(per[j][0])num(+j,(dbl?"Double! ":"")+"−"+hp(per[j][0]),"big")}
    res.filter(r=>r[0]==="c"&&r[2]>0).forEach(r=>num(r[1],"+"+hp(r[2]),"h big"));
  },reduce?0:220);
}
function tell(t,s,c){const e=q("#btSay",bar);if(!e)return;e.style.setProperty("--c",c||"var(--ink)");e.innerHTML=esc(t)+(s?`<small>${esc(s)}</small>`:"");V.say=clock()+1900;if(e.animate&&!reduce)e.animate([{opacity:0,scale:.7},{opacity:1,scale:1}],{duration:200,easing:"ease-out"})}
let painted=0,drew=0;
function frame(){if(!V||V.closed)return;raf=requestAnimationFrame(frame);step()}
setInterval(()=>{if(V&&!V.closed&&clock()-drew>600)step()},400);   // a page in the background gets no frames: keep up anyway
function step(){
  drew=clock();
  const t=now()-LATE,cap=V.next?V.next.t0:1e9;
  let n=0;while(V.ev.length&&V.ev[0][0]<=t&&V.ev[0][0]<=cap){const e=V.ev.shift();happen(e,true,t-e[0]<1500);n++}
  if(V.next&&t>=V.next.t0){                                                // a tap changed the battle: carry on from the new state
    const r=V.next;V.next=null;const old=V.S;V.S=[...r.st];V.ver=r.ver;V.t0=r.t0;V.ev=[...(r.fut||[])];
    for(const e of r.log||[])if(e[1]==="u"&&!V.seen.has(e[0]+":"+e[2]))happen(e,false,t-e[0]<5000,old);
    for(let l=0;l<8;l++)if(old[l*L]>0&&V.S[l*L]<=0)happen([r.t0,"o",l],false,true);
    n++;
  }
  if(n||clock()-painted>90)paint(t);
  fxDraw();
  if(V.over&&!V.next&&!V.ev.length&&!V.end){V.end=true;overAt=clock();const r=V.over;tell(r.winner===2?"Draw":r.winner===V.me?"Victory!":"Defeat",r.reason==="left"?"":r.reason==="time"?"Time is up":"","#f0b429");V.say=1e12;buzz(r.winner===V.me?[60,60,140]:60);
    setTimeout(()=>{if(!V||V.room!==r.room)return;closeArena();R=r.ver>=(R&&R.room===r.room?R.ver:0)?r:R;const me=r.me?r.b:r.a;MEP={...MEP,...me};if(!page.classList.contains("on"))showTab("battle");note="";draw();scrollTo(0,0)},reduce?900:1900)}
}
function paint(shown){
  painted=clock();const S=V.S,me=V.me,t=Math.max(0,shown),real=Math.max(0,now()),st=sums(S,t),aimM=V.aim>=0?V.aim:S[200+me*5],aimF=S[200+(1-me)*5],pause=S[200+me*5+1],queued=S[200+me*5+3];
  const v=q("#btVeil",bar);if(v){if(shown<0)q("#btCount",v).textContent=Math.min(5,Math.ceil(-shown/1000));else v.remove()}
  const left=Math.max(0,Math.ceil((9e4-t)/1000)),T=q("#btTime",bar);T.textContent=left;T.classList.toggle("low",left<=10);
  for(let a=0;a<2;a++){let s=0;for(let j=0;j<4;j++)s+=Math.ceil(S[(a*4+j)*L]/100);const i=a===me?0:1;q("#btT"+i,bar).style.transform=`scaleX(${s/400})`;q("#btQ"+i,bar).textContent=i&&R&&R.away?"Offline, still fighting":s+" HP"}
  for(let l=0;l<8;l++){const e=V.el[l],o=l*L,h=Math.ceil(S[o]/100),mine=l>>2===me,wait=S[o+3]-real,out=S[o]<=0;
    e.hi.style.transform=`scaleX(${h/100})`;e.hb.textContent=h;e.hp.classList.toggle("mid",h<=55&&h>25);e.hp.classList.toggle("low",h<=25);
    e.b.classList.toggle("out",out);e.b.classList.toggle("sh",!out&&S[o+5]>t&&S[o+4]>0);e.b.classList.toggle("tg",!out&&(mine?aimF:aimM)===(l&3));
    const rdy=!out&&wait<=0;e.b.classList.toggle("rdy",mine&&rdy&&pause<=real&&shown>=0);e.cd.hidden=out||wait<=0;if(wait>0){e.cd.style.setProperty("--cd",Math.min(100,wait/300)+"%");e.cd.textContent=mine?Math.ceil(wait/1000):""}
    const base=[S[o+6],S[o+7],S[o+8]],k=st[l].join();if(e.k!==k){e.k=k;e.st.innerHTML=`<div class="btst">${st[l].map((x,i)=>`<span class="${EXTRA[i]}${x>base[i]?" up":x<base[i]?" dn":""}" aria-label="${LABEL[i]} ${x}"><b>${x}</b></span>`).join("")}</div>`}
  }
  for(let j=0;j<4;j++){const u=V.ub[j],l=me*4+j,o=l*L,wait=S[o+3]-real,all=Math.max(wait,pause-real),out=S[o]<=0;
    u.b.classList.toggle("gone",out);u.b.disabled=out||shown<0;u.b.classList.toggle("rdy",!out&&shown>=0&&all<=0);u.b.classList.toggle("soon",!out&&all>0&&all<=3000);u.b.classList.toggle("sent",!!V.sent["u"+j]||queued===j+1);
    u.e.textContent=out?"Out":queued===j+1?"Next":wait>0?Math.ceil(wait/1000):"";u.b.style.setProperty("--p",Math.max(0,1-Math.max(0,wait)/30000));
    const s=shortText(data(l),st[l]);if(u.t!==s){u.t=s;u.s.textContent=s;u.b.setAttribute("aria-label",data(l).ult+": "+s)}
  }
  for(let a=0;a<2;a++){let h="";for(let j=0;j<4;j++){const l=a*4+j,o=l*L,w=S[o+9]-t;if(w<=0)continue;const s=Math.ceil(w/1000);
      for(const[k]of data(l).fx){const x={strp:S[o+10]&&"STR +"+S[o+10],agip:S[o+11]&&"AGI +"+S[o+11],intp:S[o+12]&&"INT +"+S[o+12],allp:"All stats +"+Math.min(S[o+10],S[o+11],S[o+12]),iron:"Protected "+S[o+13]+"%",weak:"Rivals −"+S[o+14]+" stats",mark:"Rivals +"+S[o+15]+"% damage",drain:S[o+16]>0&&"Draining",camp:S[o+16]>0&&"Healing"}[k];if(x)h+=`<span style="--c:${FX[k][0]}">${x} · ${s}s</span>`}}
    const e=q(a===me?"#btE0":"#btE1",bar);if(e._h!==h){e._h=h;e.innerHTML=h}}
  if(V.say&&clock()>V.say){V.say=0;q("#btSay",bar).innerHTML=""}
}
async function act(kind,slot){
  if(!V||V.over||now()<0)return;const room=V.room,key=kind[0]+slot,S=V.S,me=V.me;
  if(kind==="ult"){const o=(me*4+slot)*L;if(S[o]<=0||V.sent[key])return;const w=Math.max(S[o+3],S[200+me*5+1])-now();if(w>3000){tell(ERR.NOT_READY,"","#b4bfae");return}V.sent[key]=1;buzz(15)}
  else{if(S[((1-me)*4+slot)*L]<=0)return;V.aim=slot}
  paint(now()-LATE);
  for(let i=0;i<2;i++){
    try{const r=await call("s1_bt_act",{p_room:room,p_kind:kind,p_slot:slot});if(!V||V.room!==room)return;
      if(!r.ok&&i===0)tell(ERR[r.error]||"That didn't work.","","#b4bfae");if(r.room){r.ok=true;take(r)}break}
    catch(e){net(false);if(!V||V.room!==room)return;await new Promise(z=>setTimeout(z,300))}
  }
  if(V){delete V.sent[key];if(kind==="aim"&&V.aim===slot&&!V.next)V.aim=-1}
}
bar.addEventListener("click",e=>{
  const b=e.target.closest("button");if(!b||!V)return;
  if(b.dataset.u!==undefined)act("ult",+b.dataset.u);
  else if(b.dataset.l!==undefined){const l=+b.dataset.l;act(l>>2===V.me?"ult":"aim",l&3)}
  else if(b.id==="btLeave")q(".btin2",bar).append(mk('<div class="btveil" id="btQuit"><div class="btvs"><strong>Leave the battle?</strong><span>The other player wins.</span><button type="button" class="btn" id="btStay">Keep fighting</button><button type="button" class="btn ghost" id="btGo">Leave</button></div></div>'));
  else if(b.id==="btStay")q("#btQuit",bar).remove();
  else if(b.id==="btGo"){b.disabled=true;leave().then(()=>{const x=q("#btQuit",bar);if(x)x.remove()})}
});

// ---------- effects on the canvas ----------
let P=[],cx=null,fw=0,fh=0;
function fxSize(){const c=q("#btFx",bar);if(!c)return;const r=c.getBoundingClientRect(),d=Math.min(2,devicePixelRatio||1);fw=r.width;fh=r.height;c.width=fw*d;c.height=fh*d;cx=c.getContext("2d");cx.setTransform(d,0,0,d,0,0);P=[]}
addEventListener("resize",()=>{if(V&&!V.closed)fxSize()});
const add=p=>{if(!reduce&&P.length<260)P.push({at:clock(),...p})};
function burst(l,c,n){const[x,y]=centre(l);for(let i=0;i<n;i++){const a=Math.random()*6.3,s=40+Math.random()*150;add({k:"p",x,y,vx:Math.cos(a)*s,vy:Math.sin(a)*s,g:160,c,r:1.5+Math.random()*2.5,d:350+Math.random()*350})}}
function rise(l,c,n){const[x,y,w]=centre(l);for(let i=0;i<n;i++)add({k:"p",x:x+(Math.random()-.5)*w,y:y+w*.6*Math.random(),vx:0,vy:-50-Math.random()*70,g:0,c,r:2+Math.random()*2.5,d:600+Math.random()*500})}
function ring(l,c,s){const[x,y,w]=centre(l);add({k:"r",x,y,w:w*.55*s,c,d:560})}
function slash(l,c){const[x,y,w]=centre(l);for(let i=-1;i<2;i++)add({k:"s",x:x+i*w*.2,y,w:w*.6,c,d:320})}
function zap(a,b,c){const[x2,y2]=centre(b),[x1,y1]=a===null?[x2+(Math.random()-.5)*60,y2-150]:centre(a),n=8,pts=[];for(let i=0;i<=n;i++){const f=i/n,j=i&&i<n?18:0;pts.push([x1+(x2-x1)*f+(Math.random()-.5)*j*2,y1+(y2-y1)*f+(Math.random()-.5)*j])}add({k:"z",pts,c,d:380})}
let drawn=false;
function fxDraw(){
  if(!cx||(!P.length&&!drawn))return;cx.clearRect(0,0,fw,fh);const t=clock();P=P.filter(p=>t-p.at<p.d);drawn=P.length>0;
  for(const p of P){const f=(t-p.at)/p.d,s=(t-p.at)/1000;cx.globalAlpha=1-f;cx.strokeStyle=cx.fillStyle=p.c;
    if(p.k==="p"){cx.beginPath();cx.arc(p.x+p.vx*s,p.y+p.vy*s+p.g*s*s/2,p.r,0,6.3);cx.fill()}
    else if(p.k==="r"){cx.lineWidth=5*(1-f)+1;cx.beginPath();cx.arc(p.x,p.y,p.w*(.5+f*.8),0,6.3);cx.stroke()}
    else if(p.k==="s"){cx.lineWidth=6*(1-f);const e=Math.min(1,f*3);cx.beginPath();cx.moveTo(p.x+p.w/2,p.y-p.w);cx.lineTo(p.x+p.w/2-p.w*e,p.y-p.w+2*p.w*e);cx.stroke()}
    else{for(const[w,c]of[[7,p.c],[2.5,"#fff"]]){cx.lineWidth=w*(1-f*.6);cx.strokeStyle=c;cx.beginPath();p.pts.forEach(([x,y],i)=>i?cx.lineTo(x,y):cx.moveTo(x,y));cx.stroke()}}}
  cx.globalAlpha=1;
}

// ---------- battle leaderboard, on the Leaderboard page ----------
let boardOn=false;const bp=q("#board .wrap"),bh=q(".bookhead",bp);
const bs=mk('<div class="tseg" role="group" aria-label="Leaderboard"><button type="button" data-b="0">Collection</button><button type="button" data-b="1">Battles</button></div>'),bb=mk('<div id="btBoard" hidden></div>');
bp.prepend(bs);bh.after(bb);
bs.addEventListener("click",e=>{const b=e.target.closest("button");if(b){boardOn=b.dataset.b==="1";board()}});
async function board(){
  qa("button",bs).forEach(b=>{const on=(b.dataset.b==="1")===boardOn;b.classList.toggle("on",on);b.setAttribute("aria-pressed",on)});
  bb.hidden=!boardOn;for(const e of bp.children)if(e!==bs&&e!==bb)e.hidden=boardOn;
  if(!boardOn)return;
  if(!bb.innerHTML)bb.innerHTML='<div class="lbwrap"><p class="lbnote">Loading the leaderboard…</p></div>';
  try{const r=await call("s1_bt_board",{});if(!r.ok)throw 0;
    bb.innerHTML=`<div class="bookhead"><div><h2>Battle leaderboard</h2><p class="sub">Most wins first.</p></div></div>`+(r.rows.length?`<div class="lbwrap"><table class="lb"><thead><tr><th scope="col">Rank</th><th scope="col">Player</th><th scope="col">Won</th><th scope="col">Lost</th><th scope="col">Draw</th><th scope="col"><span class="hm2">Win rate</span><span class="hm3">Rate</span></th><th scope="col" class="hm2">Battles</th></tr></thead><tbody>${r.rows.map((p,i)=>{const n=p.wins+p.losses+p.draws;return `<tr class="${p.rank<4?"r"+p.rank:""}${p.mine?" me":""}"><td class="rk">${p.rank}</td><td class="nm">${avatar(p,32)}<span>${esc(p.name)}</span>${p.mine?'<b class="you">You</b>':""}</td><td class="sc">${p.wins}</td><td>${p.losses}</td><td>${p.draws}</td><td>${n?Math.round(100*p.wins/n):0}%</td><td class="hm2">${n}</td></tr>`}).join("")}</tbody></table></div>`:'<div class="lbwrap"><p class="lbnote">Nobody has finished a battle yet. Be the first!</p></div>');
  }catch(e){if(!q("table",bb))bb.innerHTML='<div class="lbwrap"><p class="lbnote">The leaderboard can\'t be loaded right now. Try again in a moment.</p></div>'}
}

// ---------- profile picture ----------
const sc=mk('<div class="setcard"><h3>Profile picture</h3><p id="btSetPic" style="display:flex;align-items:center;gap:12px"></p><button class="btn ghost" type="button">Choose a leader</button></div>');
q("#who").closest(".setcard").after(sc);q("button",sc).addEventListener("click",()=>choosePic());
function setPic(){if(MEP)q("#btSetPic").innerHTML=avatar(MEP,56)+"<span>Shown in battles and on the battle leaderboard.</span>"}
const pm=document.body.appendChild(mk('<div class="modal" role="dialog" aria-modal="true" aria-label="Profile picture"><div class="box" style="max-width:560px;max-height:84vh;overflow:auto"><p><b>Choose one of your leaders</b></p><p class="btmsg" role="alert"></p><div id="btPics" style="display:flex;flex-wrap:wrap;gap:10px;justify-content:center;margin-bottom:16px"></div><button class="btn ghost" type="button" data-x>Close</button></div></div>'));
function choosePic(){
  const o=A.owned(),me=MEP||{name:A.auth().username};q(".btmsg",pm).textContent="";
  q("#btPics",pm).innerHTML=[null,...CARDS.filter(c=>o[c.id]>0)].map(c=>`<button type="button" data-pic="${c?c.id:""}" aria-label="${c?esc(c.name):"First letter of my name"}" style="background:none;border:0;padding:2px;border-radius:50%">${avatar({name:me.name,pic:c&&c.id},64)}</button>`).join("");pm.classList.add("on");
}
pm.addEventListener("click",async e=>{
  const b=e.target.closest("button");if(e.target===pm||b&&"x"in b.dataset){pm.classList.remove("on");return}
  if(!b||b.dataset.pic===undefined)return;const id=b.dataset.pic?+b.dataset.pic:null;
  try{const r=await call("s1_bt_pic",{p_card:id});if(!r.ok){q(".btmsg",pm).textContent="You don't have that leader any more.";return}MEP={...(MEP||{name:A.auth().username,wins:0,losses:0,draws:0}),pic:id};setPic();pm.classList.remove("on");if(screen==="lobby")lobby()}catch(x){q(".btmsg",pm).textContent=NET}
});

// ---------- switch the game on ----------
const dw=q('.page[data-page="draft"] .wrap'),ds=mk(seg("draft"));dw.prepend(ds);ds.addEventListener("click",e=>{const b=e.target.closest("button");if(b&&b.dataset.go==="battle")showTab("battle")});
const tab=q('.tabbar button[data-tab="draft"]');for(const n of tab.childNodes)if(n.nodeType===3&&n.data.trim())n.data="Games";
tab.addEventListener("click",e=>{e.stopPropagation();showTab("battle")});
BT.on=true;BT.show=()=>{if(!screen||screen==="look")draw();if(screen==="lobby")refresh();cards().catch(()=>{})};BT.stop=()=>{};BT.board=board;board();setPic();
document.addEventListener("visibilitychange",()=>{if(!document.hidden&&R)asked=0});
let code="";try{const u=new URLSearchParams(location.search);code=(u.get("battle")||"").toUpperCase().slice(0,5);if(code){u.delete("battle");history.replaceState(null,"",location.pathname+(u.size?"?"+u:""))}}catch(e){}
if(A.first.room){offRoom=0;if(typeof A.first.now==="number")sync(A.first.now,clock(),2500,A.first.room);take(A.first);if(A.first.status!=="live"&&A.first.status!=="picking")draw()}
else draw();
if(code&&!active()){showTab("battle");play("join",{code})}
})();
