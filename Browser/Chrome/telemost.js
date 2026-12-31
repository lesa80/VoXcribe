// Installed only for the explicitly enabled Telemost origin, at document_start.
(() => {
  if (location.origin!=='https://telemost.yandex.ru' || !window.RTCPeerConnection) return
  const connections=new Set()
  window.RTCPeerConnection=new Proxy(window.RTCPeerConnection,{
    construct(target,args,newTarget) {
      const pc=Reflect.construct(target,args,newTarget)
      connections.add(pc)
      const remove=()=>{
        if(pc.connectionState==='closed' || pc.signalingState==='closed') connections.delete(pc)
      }
      pc.addEventListener('connectionstatechange',remove)
      pc.addEventListener('signalingstatechange',remove)
      return pc
    }
  })
  let room, live=[]
  const joined=()=>!!document.querySelector(
    'button[title="Выйти из встречи"],button[aria-label="Выйти из встречи"],'+
    'button[title="Leave meeting" i],button[aria-label="Leave meeting" i],button[data-testid="leave-meeting"]')
  function micOn() {
    const button=document.querySelector('button[data-testid="mute-audio"],button[title="Выключить микрофон"],button[aria-label="Выключить микрофон"]')
    return !!button && !button.disabled && [button.title,button.ariaLabel].some(
      label=>/^(выключить микрофон|mute( microphone)?)(\s|$)/i.test(label||''))
  }
  function item(track,owner,type,allowed) {
    return {getType:()=>track.kind,getTrack:()=>track,getParticipantId:()=>owner,
      getVideoType:()=>type,isMuted:()=>!track.enabled || track.muted || track.readyState!=='live' || !allowed()}
  }
  // Receiver order and MID are not participant IDs. A new receiver track
  // gets its own neutral name. Keep names stable across mute and layout changes.
  function createRoom() {
    const slots=new WeakMap(), cameras=new WeakMap()
    let voice=0, video=0
    return {isJoined:()=>room!=null, enumerate(add) {
      const inbound=new Map(), local=[]
      for(const pc of live) {
        for(const {track} of pc.getReceivers()) if(track?.readyState==='live') inbound.set(track.id,track)
        for(const sender of pc.getSenders()) {
          const track=sender.track
          if(!track || track.readyState!=='live') continue
          const sending=()=>sender.track===track && pc.connectionState==='connected'
          if(track.kind==='audio') {
            if(track.getSettings().displaySurface) continue
            local.push(item(track,'self','',()=>sending() && micOn()))
          } else {
            const type=track.getSettings().displaySurface ? 'desktop' : 'camera'
            local.push(item(track,'self',type,sending))
          }
        }
      }
      add('self','Вы',local,true,'')
      const seen=new Set()
      for(const el of document.querySelectorAll('audio,video')) {
        const audio=el.tagName==='AUDIO'
        const source=()=>audio ? el.srcObject?.getAudioTracks?.()[0] : el.srcObject?.getVideoTracks?.()[0]
        const track=inbound.get(source()?.id)
        if(!track || seen.has(track) || track.muted || !track.enabled) continue
        const attached=()=>el.isConnected && source()?.id===track.id
        if(audio) {
          seen.add(track)
          if(!slots.has(track)) slots.set(track,++voice)
          const n=slots.get(track), id='voice-'+n
          add(id,'Голос '+n,[item(track,id,'',attached)],false,'voice')
          continue
        }
        const tile=el.closest('[class*="itemDevices"],[class*="itemDisplay"]')
        if(!tile) continue
        seen.add(track)
        const type=tile.matches('[class*="itemDisplay"]')?'desktop':'camera'
        const name=tile.innerText.trim().split('\n')[0].trim().slice(0,80)
        let slot=cameras.get(track)
        if(!slot || slot.name!==name || slot.type!==type) {
          slot={id:'video-'+(++video),name,type}
          cameras.set(track,slot)
        }
        add(slot.id,name || (type==='desktop'?'Демонстрация':'Камера'),
          [item(track,slot.id,type,attached)],false,type)
      }
    }}
  }
  window.VoXcribeTelemost=()=>{
    for(const pc of connections) if(pc.connectionState==='closed' || pc.signalingState==='closed') connections.delete(pc)
    live=[...connections].filter(pc=>pc.connectionState==='connected')
    if(!joined() || (!live.length && !(room && [...connections].some(pc=>pc.connectionState==='disconnected')))) {
      room=undefined
      return
    }
    room??=createRoom()
    return room
  }
})()
