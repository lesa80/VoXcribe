(() => {
  let videoPending=0, port, meeting, token='', pending=0
  const control = (token,own,video)=>window.postMessage({
    voxIn:1,meeting,token,own,video,url:chrome.runtime.getURL('pcm.js')
  },location.origin)
  function connect() {
    const p=chrome.runtime.connect({name:'conference'})
    port=p
    p.onDisconnect.addListener(()=>{
      void chrome.runtime.lastError
      if(port===p) {port=null; videoPending=0; pending=0; token='';control('',false)}
    })
    p.onMessage.addListener(reply=>{
      if (port!==p) return
      if (reply.videoAck) {videoPending=Math.max(0,videoPending-1);return}
      if (reply.ack) {pending=Math.max(0,pending-1);return}
      token=reply.token||''
      control(token,!!reply.own,reply.video)
    })
  }
  window.addEventListener('pagehide',()=>{
    if (port && meeting) {
      try { port.postMessage({type:'end',meeting}) } catch {}
      meeting=null
      token=''
    }
  })
  // Never forward native commands from the page. Only the extension popup can issue them.
  window.addEventListener('message', e=>{
    const d=e.data
    if (e.source!==window || e.origin!==location.origin || d?.voxOut!==1 ||
        typeof d.meeting!=='string' || !/^[a-f0-9-]{36}$/.test(d.meeting)) return
    try {
      if (d.type==='room' && Array.isArray(d.people) && d.people.length<=128) {
        if (!port) connect()
        meeting=d.meeting
        const metadata={}
        const clean=(s,n)=>typeof s==='string'&&!s.includes('://')?s.slice(0,n):''
        for (const key of ['name','subject','displayName','meetingId','localId']) {
          const value=clean(d.metadata?.[key],256)
          if (value) metadata[key]=value
        }
        for (const key of ['p2p','e2ee','breakout','lobby','locked']) {
          if (typeof d.metadata?.[key]==='boolean') metadata[key]=d.metadata[key]
        }
        const people=d.people.map(p=>({role:clean(p.role,32),id:String(p.id).slice(0,128),name:String(p.name).slice(0,96),
          available:!!p.available,muted:!!p.muted}))
        port.postMessage({type:'room',meeting,metadata,people,videoIssue:String(d.videoIssue||'').slice(0,48),backend:String(d.backend).slice(0,24),issue:String(d.issue).slice(0,24)})
      } else if (port && meeting===d.meeting) {
        if (d.type==='pcm' && token && d.token===token && pending<128 &&
            typeof d.pcm==='string' && d.pcm.length===5464 && Number.isFinite(d.time) &&
            Number.isSafeInteger(d.seq) && typeof d.id==='string' && d.id.length<=128) {
          pending++
          port.postMessage({type:'pcm',meeting,token,id:d.id,seq:d.seq,time:d.time,pcm:d.pcm})
        } else if (d.type==='video' && token && d.token===token && videoPending<48 &&
            ['screen','speaker','cameras','mine'].includes(d.kind) &&
            typeof d.id==='string' && d.id.length<=128 && typeof d.stream==='string' && d.stream.length===36 &&
            (d.done===true || (typeof d.bytes==='string' && d.bytes.length<=87384 &&
             Number.isFinite(d.time) && [d.seq,d.part,d.width,d.height].every(Number.isSafeInteger)))) {
          videoPending++
          port.postMessage({type:'video',meeting,token,kind:d.kind,id:d.id,stream:d.stream,
            generation:Number.isSafeInteger(d.generation)?d.generation:0,
            done:d.done===true,bytes:d.done?undefined:d.bytes,seq:Number(d.seq)||0,time:Number(d.time)||0,
            part:Number(d.part)||0,width:Number(d.width)||0,height:Number(d.height)||0,
            key:!!d.key,last:!!d.last,avcc:typeof d.avcc==='string'?d.avcc.slice(0,4096):undefined})
        } else if (d.type==='end'||d.type==='issue') {
          port.postMessage({type:d.type,meeting})
          if (d.type==='end') {token='';meeting=null}
        }
      }
    } catch {port=null;pending=0;token=''}
  })
})()
