const host='app.voxcribe.connect'
const manifest=chrome.runtime.getManifest()
const page=new URL(manifest.host_permissions[0])
const server=new URL(manifest.content_scripts[0].matches[0])
const site=page.host+'|'+server.host
const tele='https://telemost.yandex.ru'
const hasTele=manifest.host_permissions.includes(tele+'/*')
function provider(sender) {
  try {
    const origin=new URL(sender.url).origin
    if (sender.origin!==origin) return
    const outer=new URL(sender.tab.url).origin
    if (hasTele && origin===tele && outer===tele) return {site:'telemost.yandex.ru|telemost.yandex.ru',origin:tele}
    if (origin===server.origin && outer===page.origin) return {site,origin:outer}
  } catch { return false }
}
let link, current, last, retryAt=0, serial=0
const queue = new Map()
const offline={status:'Откройте VoXcribe и проверьте подключение в настройках',state:'offline'}
function indicator(s) {
  const badge={recording:'REC', paused:'Ⅱ', ready:'ON', error:'!', offline:'!'}[s.state]||''
  if (badge===last) return
  last=badge
  chrome.action.setBadgeBackgroundColor({color:badge==='REC'?'#DC2038':badge==='!'?'#B65F0D':'#007A82'})
  chrome.action.setBadgeText({text:badge})
}
function down(p) {
  if (p!==link) return
  link=null
  retryAt=Date.now()+2000
  stopTab(current)
  for(const resolve of queue.values()) resolve(offline)
  queue.clear()
  indicator(offline)
}
function native(data,source=current?.site??site) {
  if (Date.now()<retryAt || queue.size>160) return Promise.resolve(offline)
  if(!link) {
    const p=link=chrome.runtime.connectNative(host)
    p.onMessage.addListener(reply=>{
      if (p!==link) return
      const resolve=queue.get(reply.n)
      queue.delete(reply.n)
      resolve?.(reply)
    })
    p.onDisconnect.addListener(()=>{void chrome.runtime.lastError;down(p)})
  }
  const n=++serial, p=link
  return new Promise(resolve=>{
    queue.set(n,resolve)
    try{ p.postMessage({...data,n,version:manifest.version,site:source,telemostEnabled:hasTele}) }
    catch {down(p)}
  })
}
// Keep a single native port alive. Status probes never launch the desktop app.
async function probe() {
  if (current || queue.size) return
  const reply=await native({type:'status',canReload:true})
  if (current) return
  indicator(reply)
  const target=reply.reloadVersion
  if (!target || target===manifest.version || reply.state!=='idle' || reply.meeting) return
  // The app has atomically replaced the unpacked files. Check our own folder
  // before reloading (another Chrome profile may use a different copy).
  try {
    const disk=await fetch(chrome.runtime.getURL('manifest.json'),{cache:'no-store'}).then(r=>r.json())
    if (!current && !queue.size && disk.version===target && disk.key===manifest.key &&
        disk.host_permissions[0]===manifest.host_permissions[0] &&
        disk.content_scripts[0].matches[0]===manifest.content_scripts[0].matches[0]) {
      chrome.runtime.reload()
    }
  } catch {}
}
async function finish(c) {
  if (current!==c) return
  stopTab(c)
  current=null
  const reply=await native({type:'end',meeting:c.meeting},c.site)
  if (!current) indicator(reply)
}
chrome.tabs.onRemoved.addListener(id=>{
  if(current?.tab===id) finish(current)
})
chrome.runtime.onConnect.addListener(p=>{
  const service=provider(p.sender)
  if (p.name!=='conference' || !service) {p.disconnect();return}
  p.onDisconnect.addListener(()=>{
    // A dropped port is not confirmation of a user leaving the call.
    // The desktop timeout keeps the independent system tap alive.
    if(current?.port===p) {
      const previous=current
      stopTab(previous)
      previous.port=null
      setTimeout(()=>{if(current===previous && !previous.port) {current=null;probe()}},1500)
    }
  })
  p.onMessage.addListener(async data=>{
    if(data.type==='room') {
      if (current?.port && current.port!==p && Date.now()-current.seen<7000) return
      if (current && (current.meeting!==data.meeting || current.site!==service.site)) finish(current)
      if (!current) current={...service,port:p,meeting:data.meeting}
      if (current.tab!==p.sender.tab.id) {
        stopTab(current)
        current.token=null
      }
      current.tab=p.sender.tab.id
      current.port=p
      current.seen=Date.now()
    }
    const c=current
    if (!c || c.port!==p || data.meeting!==c.meeting) return
    if (data.type==='end') {finish(c);return}
    if (!['pcm','room','issue','video'].includes(data.type)) return
    if (data.type==='room') {
      data.tabIssue=c.tabIssue||''
      data.canReload=true
    }
    const reply=await native(data)
    if(current!==c || c.port!==p) return
    try {
      if(data.type==='pcm') p.postMessage({ack:true})
      else if(data.type==='video') p.postMessage({videoAck:true})
      else {
        syncRecording(c,reply)
        if (data.type==='room' && reply.armed===false && !reply.token) current=null
        if (c.capturing) {
          const session=c.session
          if (data.type==='room') c.tabSize=reply.tabStream===c.tabStream ? reply.tabSize : ''
          if (!c.tabSize && Date.now()-c.startedAt>8000) stopTab(c,'timeout')
          else captureMessage('ping',session).then(ok=>{
            if(!ok && c.session===session) stopTab(c,'stopped')
          })
        }
        indicator(reply)
        p.postMessage({token:reply.token,own:reply.own,video:reply.video})
      }
    }catch{}
  })
})
// Native tokens are unique per recording and per resume. A rejected attempt must
// not prompt again on every room heartbeat, or override Chrome's stop button.
function syncRecording(c,reply,invoked=false) {
  if (!c?.port || c!==current) return
  const token=reply.state==='recording' ? reply.token : undefined
  const wanted=!!token && reply.video?.sources.includes('tab')
  const changed=token!==c.token || (wanted && (!c.video?.sources.includes('tab') ||
    reply.video.generations?.tab!==c.video.generations?.tab))
  if (changed || !wanted) {
    stopTab(c)
    c.tabIssue=''
  }
  c.token=token
  c.video=reply.video
  if (wanted && (changed || invoked)) startTab(c,invoked)
}
function captureMessage(type,session,extra={}) {
  return chrome.runtime.sendMessage({target:'capture',type,session,...extra}).catch(()=>false)
}
function stopTab(c,issue='') {
  if (!c?.session) return
  c.tabIssue=issue
  c.tabSize=''
  c.retry=false
  if (c.tabStream && c.token) {
    native({type:'video',meeting:c.meeting,token:c.token,kind:'tab',id:'tab',stream:c.tabStream,generation:c.video?.generations?.tab??0,done:true})
  }
  c.tabStream=null
  captureMessage('stop',c.session)
  c.session=null
  c.capturing=false
}
chrome.tabs.onUpdated.addListener((id,change)=>{
  if (current?.tab===id && change.status==='loading') stopTab(current)
})
async function startTab(c,invoked) {
  if (c.session) {
    if (invoked && !c.capturing) c.retry=true
    return
  }
  c.tabIssue=''
  const session=c.session=crypto.randomUUID()
  let issue='wrongTab'
  try {
    // Auto-start always targets the joined room, never the currently focused page.
    const tab=invoked ? (await chrome.tabs.query({active:true,lastFocusedWindow:true}))[0]
      : await chrome.tabs.get(c.tab)
    if (tab?.id!==c.tab || new URL(tab.url).origin!==c.origin || c.session!==session) throw Error()
    issue='access'
    const streamId=await chrome.tabCapture.getMediaStreamId({targetTabId:c.tab})
    if (c.session!==session) return
    issue='capture'
    if (!await chrome.offscreen.hasDocument()) {
      await chrome.offscreen.createDocument({url:'offscreen.html',reasons:['USER_MEDIA'],
        justification:'Запись выбранной вкладки встречи в VoXcribe'})
    }
    if (c.session!==session) return
    const ok=await captureMessage('start',session,{streamId,config:c.video})
    if (!ok || c.session!==session) throw Error()
    c.startedAt=Date.now()
    c.capturing=true
    c.retry=false
  } catch {
    if (c.session!==session) return
    const retry=c.retry && issue==='access'
    stopTab(c,issue)
    if (retry) startTab(c,false)
  }
}
chrome.runtime.onMessage.addListener((msg,sender,send)=>{
  if (sender.url===chrome.runtime.getURL('offscreen.html')) {
    const c=current
    if (!c?.session || msg.session!==c.session || !c.token) {send(false);return}
    if (msg.type==='tabEnded') {stopTab(c,msg.issue);send(true);return}
    if (msg.type==='tabFrame') {
      c.tabStream=msg.frame.stream
      native({...msg.frame,type:'video',meeting:c.meeting,token:c.token,kind:'tab',id:'tab'})
        .then(reply=>send(reply.state!=='offline'))
      return true
    }
    return
  }
  if(sender.url!==chrome.runtime.getURL('popup.html') || !['opened','status','show','streams','start','stop','pause'].includes(msg.type))return
  const c=current
  const control=['start','stop','pause'].includes(msg.type)
  const valid=c?.port && msg.meetingId===c.meeting
  const type=msg.type==='opened' || (control && !valid) ? 'status' : msg.type
  native({type,meeting:c?.meeting}).then(reply=>{
    indicator(reply)
    const {state,status,seconds,count,backup,armed,meeting,title,canStart}=reply
    syncRecording(c,reply,msg.type==='opened')
    send({state,status,seconds,count,backup,armed,meeting,title,
      tabWanted:state==='recording' && reply.video?.sources.includes('tab'),tabLive:!!current?.tabSize,
      tabSize:current?.tabSize,tabPending:!!current?.session && !current?.tabSize,tabIssue:current?.tabIssue,
      meetingId:current?.meeting,canStart:!!current?.port && (canStart??state==='ready')})
  })
  return true
})
chrome.commands.onCommand.addListener((command,tab)=>{
  const c=current
  if (command!=='capture-meeting-tab' || !c?.port || tab?.id!==c.tab) return
  native({type:'status',meeting:c.meeting}).then(reply=>syncRecording(c,reply,true))
})
chrome.runtime.onStartup.addListener(probe)
chrome.runtime.onInstalled.addListener(probe)
setInterval(probe,2500)
probe()
