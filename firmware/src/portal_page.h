/*
 * portal_page.h
 * The WiFi setup page served by SetupPortal (wifi_portal.cpp).
 *
 * One self-contained document: no external fonts, scripts or images, so it
 * loads in a single request inside a phone's captive-portal sheet. It talks to
 * three JSON endpoints: GET /api/status, GET /api/scan, POST /api/connect.
 *
 * SSIDs come from the air and are untrusted — the script only ever puts them
 * into the page with textContent, never innerHTML.
 */

#ifndef PORTAL_PAGE_H
#define PORTAL_PAGE_H

#include <Arduino.h>

static const char PORTAL_PAGE[] PROGMEM = R"rawliteral(<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<meta name="color-scheme" content="light dark">
<title>Sensor setup</title>
<style>
:root{--bg:#f3f6f2;--card:#fff;--tx:#16201a;--mu:#66736b;--ln:#e3e9e3;--hv:#f1f6f1;--ac:#18924e;--on:#fff;--er:#c43030;--sh:0 1px 2px rgba(20,40,28,.06),0 8px 24px rgba(20,40,28,.07)}
@media(prefers-color-scheme:dark){:root{--bg:#0d1310;--card:#171f1a;--tx:#e9efea;--mu:#8d9a92;--ln:#27312b;--hv:#1e2822;--ac:#3fce7d;--on:#06140c;--er:#ff7272;--sh:none}}
*{box-sizing:border-box;margin:0;padding:0;-webkit-tap-highlight-color:transparent}
html{-webkit-text-size-adjust:100%}
body{font:16px/1.4 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,system-ui,sans-serif;background:var(--bg);color:var(--tx);padding:28px 16px calc(28px + env(safe-area-inset-bottom))}
main{max-width:420px;margin:0 auto}
header{text-align:center;margin-bottom:22px}
.logo{width:52px;height:52px;border-radius:16px;background:var(--ac);color:var(--on);display:inline-flex;align-items:center;justify-content:center;margin-bottom:12px}
h1{font-size:1.4rem;font-weight:700;letter-spacing:-.02em}
.sub{color:var(--mu);font-size:.9rem;margin-top:2px}
.card{background:var(--card);border-radius:18px;box-shadow:var(--sh);overflow:hidden}
.hd{display:flex;align-items:center;justify-content:space-between;padding:12px 8px 6px 18px;color:var(--mu);font-size:.78rem;font-weight:600;text-transform:uppercase;letter-spacing:.06em}
button{font:inherit;color:inherit;background:none;border:0;cursor:pointer}
.ic{width:38px;height:38px;border-radius:50%;display:inline-flex;align-items:center;justify-content:center;color:var(--mu)}
.ic:active{background:var(--hv)}
.spin svg{animation:r .8s linear infinite}
@keyframes r{to{transform:rotate(360deg)}}
ul{list-style:none}
li{border-top:1px solid var(--ln)}
.row{display:flex;align-items:center;gap:12px;width:100%;min-height:54px;padding:8px 18px;text-align:left}
.row:active{background:var(--hv)}
.name{flex:1;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;font-weight:500}
li.on .name{font-weight:650;color:var(--ac)}
.sig{width:20px;height:16px;fill:currentColor;flex:none}
.lock{width:13px;height:15px;fill:var(--mu);flex:none}
.note{padding:20px 18px;color:var(--mu);font-size:.92rem;text-align:center}
.sk{height:14px;border-radius:7px;background:var(--ln);animation:p 1.1s ease-in-out infinite alternate}
@keyframes p{to{opacity:.4}}
form{padding:4px 18px 18px}
.fld{position:relative;margin-top:8px}
input{font:inherit;color:inherit;width:100%;height:50px;padding:0 14px;border:1.5px solid var(--ln);border-radius:12px;background:var(--bg);outline:0;-webkit-appearance:none}
input:focus{border-color:var(--ac)}
#pw{padding-right:64px}
.eye{position:absolute;right:4px;top:4px;height:42px;padding:0 12px;color:var(--mu);font-size:.85rem;font-weight:600}
.go{display:flex;align-items:center;justify-content:center;gap:10px;width:100%;height:50px;margin-top:10px;border-radius:12px;background:var(--ac);color:var(--on);font-weight:650}
.go:active{opacity:.85}
.go[disabled]{opacity:.7}
.dot{width:16px;height:16px;border:2.5px solid currentColor;border-right-color:transparent;border-radius:50%;animation:r .7s linear infinite}
.err{color:var(--er);font-size:.9rem;margin-top:10px}
.foot{color:var(--mu);font-size:.8rem;text-align:center;margin-top:16px}
.done{text-align:center;padding:36px 22px 30px}
.ok{width:64px;height:64px;border-radius:50%;background:var(--ac);color:var(--on);display:inline-flex;align-items:center;justify-content:center;margin-bottom:16px;animation:pop .35s cubic-bezier(.2,1.4,.4,1)}
@keyframes pop{from{transform:scale(.4);opacity:0}}
.done h2{font-size:1.25rem;letter-spacing:-.01em}
.done p{color:var(--mu);margin-top:8px;font-size:.95rem}
.ip{display:inline-block;margin-top:16px;padding:8px 14px;border-radius:10px;background:var(--bg);font:600 1rem ui-monospace,SFMono-Regular,Menlo,monospace;color:var(--tx)}
[hidden]{display:none!important}
@media(prefers-reduced-motion:reduce){*{animation:none!important}}
</style>
</head>
<body>
<main>
<header>
<div class="logo"><svg width="28" height="28" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 21v-9"/><path d="M12 12c0-4 3-7 8-7 0 5-3 8-8 7z"/><path d="M12 15c0-3-2-5-7-5 0 4 3 6 7 5z"/></svg></div>
<h1>Connect your sensor</h1>
<p class="sub" id="dev">&nbsp;</p>
</header>

<section class="card" id="pick">
<div class="hd"><span>Choose a WiFi network</span>
<button class="ic" id="rf" type="button" aria-label="Scan again"><svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M20 11a8 8 0 1 0-2.3 6.3"/><path d="M20 4v7h-7"/></svg></button></div>
<ul id="nets"></ul>
</section>

<section class="card" id="done" hidden>
<div class="done">
<div class="ok"><svg width="32" height="32" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="3" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5 12.5l4.5 4.5L19 7.5"/></svg></div>
<h2 id="dh"></h2>
<p id="dp"></p>
<div class="ip" id="dip" hidden></div>
</div>
</section>

<p class="foot" id="foot">Only 2.4&nbsp;GHz networks are shown.</p>
</main>

<form id="f" hidden novalidate>
<div class="fld" id="sf" hidden><input id="ssid" maxlength="32" placeholder="Network name" aria-label="Network name" autocapitalize="off" autocorrect="off" autocomplete="off" spellcheck="false"></div>
<div class="fld" id="pf"><input id="pw" type="password" maxlength="64" placeholder="Password" aria-label="Password" autocapitalize="off" autocorrect="off" autocomplete="off" spellcheck="false" enterkeyhint="go"><button class="eye" id="eye" type="button">Show</button></div>
<div class="err" id="err" role="alert" hidden></div>
<button class="go" id="go" type="submit"><span id="gl">Join</span></button>
</form>

<script>
(function(){
var $=function(i){return document.getElementById(i)};
var nets=$('nets'),f=$('f'),pw=$('pw'),ssid=$('ssid'),err=$('err'),go=$('go');
var cur=null,busy=false,device='Sensor';
var MSG={auth:'Wrong password. Check it and try again.',notfound:'That network is out of range. Move the sensor closer or check the name.',timeout:'Couldn’t connect. Check the password and try again.'};
var LOCK='<svg class="lock" viewBox="0 0 13 15" aria-hidden="true"><path d="M3 6V4.5a3.5 3.5 0 0 1 7 0V6h.5A1.5 1.5 0 0 1 12 7.5v5a1.5 1.5 0 0 1-1.5 1.5h-8A1.5 1.5 0 0 1 1 12.5v-5A1.5 1.5 0 0 1 2.5 6zm1.6 0h3.8V4.5a1.9 1.9 0 0 0-3.8 0z"/></svg>';

function api(path,opt){
  return Promise.race([
    fetch(path,opt).then(function(r){return r.json()}),
    new Promise(function(_,no){setTimeout(function(){no(new Error('timeout'))},4000)})
  ]);
}
function bars(rssi){
  var n=rssi>-55?4:rssi>-67?3:rssi>-78?2:1,s='<svg class="sig" viewBox="0 0 20 16" aria-hidden="true">';
  for(var i=0;i<4;i++)s+='<rect x="'+i*5.4+'" y="'+(12-i*4)+'" width="3.8" height="'+(4+i*4)+'" rx="1.2"'+(i<n?'':' opacity=".2"')+'/>';
  return s+'</svg>';
}
function row(label,net){
  var li=document.createElement('li'),b=document.createElement('button'),n=document.createElement('span');
  b.type='button';b.className='row';n.className='name';n.textContent=label;
  if(net){b.insertAdjacentHTML('beforeend',bars(net.rssi));b.appendChild(n);if(net.secure)b.insertAdjacentHTML('beforeend',LOCK)}
  else b.appendChild(n);
  b.onclick=function(){pick(li,net)};
  li.appendChild(b);nets.appendChild(li);
}
function skeleton(){
  park();nets.innerHTML='';
  for(var i=0;i<4;i++){var li=document.createElement('li');li.innerHTML='<div class="row"><div class="sk" style="width:'+(70-i*12)+'%"></div></div>';nets.appendChild(li)}
}
function render(list){
  park();nets.innerHTML='';
  if(!list.length){var li=document.createElement('li');li.className='note';li.textContent='No networks found. Move the sensor closer to your router and scan again.';nets.appendChild(li)}
  list.forEach(function(n){row(n.ssid,n)});
  row('Other network…',null);
}
function park(){f.hidden=true;document.body.appendChild(f);cur=null}
function pick(li,net){
  if(busy)return;
  if(li.classList.contains('on')){li.classList.remove('on');park();return}
  var old=nets.querySelector('.on');if(old)old.classList.remove('on');
  li.classList.add('on');li.appendChild(f);cur=net;
  $('sf').hidden=!!net;$('pf').hidden=!!net&&!net.secure;
  pw.value='';fail('');f.hidden=false;
  (net?(net.secure?pw:go):ssid).focus();
}
function fail(m){err.textContent=m;err.hidden=!m}
function working(on,label){
  busy=on;go.disabled=on;
  go.innerHTML=on?'<span class="dot"></span><span></span>':'<span>Join</span>';
  if(on)go.lastChild.textContent=label;
}
function scan(fresh){
  $('rf').classList.add('spin');
  api('/api/scan'+(fresh?'?refresh=1':'')).then(function(d){
    if(d.scanning){setTimeout(scan,600);return}
    $('rf').classList.remove('spin');render(d.networks||[]);
  }).catch(function(){setTimeout(scan,1500)});
}
function finish(title,text,ip){
  $('pick').hidden=true;$('foot').hidden=true;
  $('dh').textContent=title;$('dp').textContent=text;
  if(ip){$('dip').textContent=ip;$('dip').hidden=false}
  $('done').hidden=false;
}
function poll(name,misses){
  setTimeout(function(){
    api('/api/status').then(function(s){
      if(s.state=='connected')finish('Connected',device+' joined '+name+'. Switch your phone back to '+name+', then open this address to see live readings:',s.ip);
      else if(s.state!='connecting'){working(false);fail(MSG[s.reason]||MSG.timeout);if(!$('pf').hidden)pw.select()}
      else poll(name,0);
    }).catch(function(){
      /* The sensor shuts its setup network once it is online, so losing
         contact right after a join almost always means success. */
      if(misses>=6)finish('Almost there',device+' stopped responding, which normally means it joined '+name+' and closed its setup network. If the setup network shows up again, reconnect to it and retry.');
      else poll(name,misses+1);
    });
  },1000);
}

f.onsubmit=function(e){
  e.preventDefault();if(busy)return;
  var name=cur?cur.ssid:ssid.value.trim(),pass=$('pf').hidden?'':pw.value;
  if(!name){fail('Enter the network name.');ssid.focus();return}
  if(cur&&cur.secure&&!pass){fail('Enter the password.');pw.focus();return}
  if(pass&&pass.length<8){fail('WiFi passwords have at least 8 characters.');pw.focus();return}
  fail('');working(true,'Connecting…');
  api('/api/connect',{method:'POST',headers:{'Content-Type':'application/x-www-form-urlencoded'},body:'ssid='+encodeURIComponent(name)+'&pass='+encodeURIComponent(pass)})
    .then(function(r){if(r.ok)poll(name,0);else{working(false);fail(r.error||MSG.timeout)}})
    .catch(function(){poll(name,0)});
};
$('eye').onclick=function(){var s=pw.type=='password';pw.type=s?'text':'password';this.textContent=s?'Hide':'Show';pw.focus()};
$('rf').onclick=function(){if(!busy){skeleton();scan(true)}};

skeleton();scan(false);
api('/api/status').then(function(s){
  device=s.device||device;$('dev').textContent=device+' · firmware '+s.fw;
  if(s.state=='connected')finish('Connected',device+' is already on '+s.ssid+'.',s.ip);
}).catch(function(){});
})();
</script>
</body>
</html>
)rawliteral";

#endif // PORTAL_PAGE_H
