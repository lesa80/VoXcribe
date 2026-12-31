(() => {
  const emit = value => window.postMessage({voxOut:1, ...value}, location.origin)
  let room, meeting, ctx, ready, active = '', own = false, until = 0, clock, lastScan = 0
  const telemost=location.origin==='https://telemost.yandex.ru' && window.VoXcribeTelemost
  if (telemost) delete window.VoXcribeTelemost
  const createVideo=window.VoXcribeVideo
  let video, videoConfig, speaker
  const videoErrors=new Set()
  let unwatch=()=>{}
  function watch(r) {
    const events = window.JitsiMeetJS?.events?.conference || {}
    const keys = ['TRACK_ADDED','TRACK_REMOVED','TRACK_MUTE_CHANGED','USER_JOINED','USER_LEFT','DISPLAY_NAME_CHANGED','CONFERENCE_LEFT']
    const dominant=events.DOMINANT_SPEAKER_CHANGED || 'conference.dominantSpeaker'
    const onSpeaker=id=>{speaker=id;changed()}
    const subscribed = []
    let queued=false
    const changed=()=>{
      if(queued)return
      queued=true
      queueMicrotask(()=>{queued=false;if(room===r)poll()})
    }
    unwatch=()=>{r.off?.(dominant,onSpeaker);for(const event of subscribed)r.off?.(event,changed)}
    if (!r.on || !r.off) return
    r.on(dominant,onSpeaker)
    for(const key of keys)if(events[key]){r.on(events[key],changed);subscribed.push(events[key])}
  }
  let timer, backend = '', fault = ''
  const nodes = new Map()
  const disconnect = id => {
    const node = nodes.get(id)
    if (!node) return
    nodes.delete(id)
    node.source.disconnect()
    node.out.disconnect()
    if (node.out.port) node.out.port.close()
    else node.out.onaudioprocess = null
    node.copy.stop()
  }
  function stop() {
    video?.close()
    video=videoConfig=undefined
    videoErrors.clear()
    for (const id of nodes.keys()) disconnect(id)
    if (ctx && ctx.state!=='closed') ctx.close().catch(()=>{})
    ctx = ready = undefined
    active = backend = fault = ''
  }
  function leave() {
    try{unwatch()}catch{}
    unwatch=()=>{}
    stop()
    if (meeting) emit({type:'end',meeting})
    meeting = room = speaker = undefined
  }
  function createGraph(url) {
    const ac = ctx = new AudioContext({sampleRate:48000})
    if (ac.sampleRate !== 48000) throw Error('sampleRate')
    clock = performance.timeOrigin + performance.now() - ac.currentTime * 1000
    // A page CSP may prevent loading the packaged worklet.
    ready = Promise.resolve().then(()=>ac.audioWorklet.addModule(url))
      .then(()=>true,()=>false)
    ac.resume().catch(()=>{})
  }
  async function attach(person, track) {
    const ac = ctx, generation = active
    const useWorklet = await ready
    if (!ac || ac !== ctx || generation !== active || nodes.has(person.id) || track.readyState !== 'live') return
    const copy = track.clone()
    let source, out
    const node = {copy,track,seq:0,person}
    try {
      source = ac.createMediaStreamSource(new MediaStream([copy]))
      function send(frame, pcm) {
        if (nodes.get(person.id)!==node || performance.now()>until || !track.enabled || track.muted ||
            track.readyState!=='live' || node.person.jitsi.isMuted() ||
            (!person.local && person.jitsi.getParticipantId()!==person.owner)) return
        const now = performance.timeOrigin + performance.now()
        // Resync on browser sleep. Never timestamp packets by native delivery order.
        const base = now - ac.currentTime * 1000
        if (Math.abs(base-clock)>125) clock=base
        const time = clock + frame / 48
        const bytes = new Uint8Array(pcm.buffer)
        emit({type:'pcm', meeting, token:generation, id:person.id, time, seq:node.seq++,
              pcm:btoa(String.fromCharCode(...bytes))})
      }
      if (useWorklet) {
        out = new AudioWorkletNode(ac,'voxcribe-mono',{outputChannelCount:[1]})
        out.port.onmessage = e=>send(e.data.frame,e.data.pcm)
        backend='AudioWorklet'
      } else {
        out = ac.createScriptProcessor(2048,1,1)
        out.onaudioprocess = e=>{
          const pcm = Int16Array.from(e.inputBuffer.getChannelData(0),
            x=>Math.round(32767*Math.min(1,Math.max(-1,x))))
          send(Math.round(e.playbackTime*48000)-2048,pcm)
        }
        backend='ScriptProcessor'
      }
      // Both processors write silence to their output. Jitsi retains its own playback.
      source.connect(out)
      out.connect(ac.destination)
      nodes.set(person.id,Object.assign(node,{source,out}))
    } catch (e) {
      copy.stop()
      source?.disconnect()
      out?.disconnect()
      throw e
    }
  }
  function read(fn) {
    try { return fn() } catch { return undefined }
  }
  function label(value,encoded=false) {
    if(typeof value!=='string') return ''
    if(encoded) value=read(()=>decodeURIComponent(value))??value
    return value.includes('://')?'':value.trim().slice(0,256)
  }
  // Allowlist display fields. Do not serialize APP, connection configuration or URLs.
  function metadata(r) {
    const state=read(()=>window.APP?.store?.getState?.())
    const info=state?.['features/base/conference']
    const subject=label(info?.localSubject)||label(info?.subject)
    const displayName=label(state?.['features/base/config']?.callDisplayName)
    const name=label(info?.room,true)||label(read(()=>r.getName()),true)
    return {subject,displayName,name,meetingId:label(read(()=>r.getMeetingUniqueId())),
      localId:label(read(()=>r.myUserId())),p2p:read(()=>r.isP2PActive()),
      e2ee:read(()=>r.isE2EEEnabled()),breakout:read(()=>r.getBreakoutRooms()?.isBreakoutRoom()),
      lobby:read(()=>r.isLobbyEnabled()),locked:read(()=>r.isLocked())}
  }
  function scan() {
    if (active && performance.now()>until) stop()
    const r = telemost ? telemost() : window.APP?.conference?._room
    if (room && room!==r) leave()
    if (!r?.isJoined?.()) { if (room) leave(); return }
    if (!room) {room=r; meeting=crypto.randomUUID();if (!telemost) watch(r)}
    const people = [], tracks = new Map(), sources=[]
    const wants=kind=>videoConfig?.sources.includes(kind)
    const participants=read(()=>window.APP.store.getState()['features/base/participants'])
    const dominant=speaker || participants?.dominantSpeaker || read(()=>r.getDominantSpeaker())
    const valid=()=>!!active && performance.now()<=until && !!read(()=>r.isJoined())
    function add(owner, name, items, local, role) {
      const id = local?'self':'r-'+owner
      if (people.length>=128 || !/^[\w.-]{1,128}$/.test(id)) return
      if (video && valid()) for (const t of items) {
        if (read(()=>t.getType())!=='video' || (!local && read(()=>t.getParticipantId())!==owner)) continue
        const track=read(()=>t.getTrack())
        if (track?.readyState!=='live' || !track.enabled || track.muted || read(()=>t.isMuted())!==false) continue
        const type=read(()=>t.getVideoType()) || t.videoType
        const source={track,jitsi:t,id,valid,splitOnGap:!!telemost}
        if (type==='desktop' || type==='desktop_high_fps' || type==='screen') {
          if (wants('screen')) sources.push({...source,kind:'screen'})
        } else if (type==='camera') {
          const kind=local?'mine':'cameras'
          if (wants(kind)) sources.push({...source,kind})
          if (wants('speaker') && (local ? wants('mine') && dominant===read(()=>r.myUserId()) && dominant :
              dominant===owner || read(()=>r.getParticipantById(owner).isDominantSpeaker())===true)) {
            sources.push({...source,kind:'speaker',id:'speaker'})
          }
        }
      }
      const audio = items.filter(t=>t?.getType?.()==='audio' &&
        (local || t.getParticipantId()===owner) && t.getTrack()?.readyState==='live')
      const jitsi = audio.find(t=>!t.isMuted()) || audio[0]
      const track = jitsi?.getTrack()
      const muted = !track || !!jitsi.isMuted() || !track.enabled || track.muted
      people.push({id,role:label(role),name:String(name||'').slice(0,96),muted,available:!!track})
      if (active && track && !muted && (!local || own))
        tracks.set(id,{id,owner,local,jitsi,track})
    }
    if (telemost) r.enumerate(add)
    else {
      add('self',label(read(()=>r.getLocalDisplayName()))||'Вы',
        r.getLocalTracks?.()||[r.getLocalAudioTrack?.()],true,read(()=>r.getRole()))
      for (const p of r.getParticipants()) {
        if (p.isHidden?.() || !p.getId()) continue
        add(p.getId(),p.getDisplayName(),p.getTracks(),false,read(()=>p.getRole()))
      }
    }
    for (const [id,node] of nodes) {
      const next=tracks.get(id)
      if (node.track!==next?.track) disconnect(id)
      else if (telemost) node.person=next
    }
    if (video) {
      try {video.sync(sources,videoConfig)} catch {videoErrors.add('video')}
    }
    emit({type:'room',meeting,metadata:telemost ? {} : metadata(r),people,backend,videoIssue:[...videoErrors].join(','),issue:fault || (ctx?.state==='suspended'?'suspended':'')})
    if (ctx) {
      if (ctx.state==='suspended') ctx.resume().catch(()=>{})
      for (const p of tracks.values()) if (!nodes.has(p.id)) attach(p,p.track).catch(()=>{fault='audio'})
    }
    lastScan=performance.now()
  }
  function poll() {
    try { scan() } catch {
      if (meeting) emit({type:'issue',meeting})
      if (performance.now()-lastScan>3000) stop()
    }
  }
  window.addEventListener('message',e=>{
    const d=e.data
    if (e.source!==window || e.origin!==location.origin || d?.voxIn!==1 || !meeting || d.meeting!==meeting) return
    if (!d.token) { if (active) stop(); return }
    if (d.url!=='chrome-extension://mhimmafgmladelmookcmbnjcpcbeaehk/pcm.js') return
    until=performance.now()+5000
    // Video selection is independent of the audio token. Only the changed
    // video processors are replaced on the next scan.
    if (active===d.token) {configureVideo(d.video);return}
    stop()
    active=d.token
    own=!!d.own
    configureVideo(d.video)
    try {createGraph(d.url);poll()} catch {fault='audio'}
  })
  function configureVideo(config) {
    if (!config?.sources?.some(kind=>kind!=='tab')) {
      video?.close()
      video=videoConfig=undefined
      videoErrors.clear()
      return
    }
    for (const kind of videoErrors) if (!config.sources.includes(kind)) videoErrors.delete(kind)
    videoConfig=config
    video??=createVideo(data=>{
      if (!data.done) videoErrors.delete(data.kind)
      emit({type:'video',meeting,token:active,...data})
    },kind=>videoErrors.add(kind))
  }
  function begin(){clearInterval(timer); timer=setInterval(poll,500);poll()}
  window.addEventListener('pagehide',()=>{clearInterval(timer);leave()})
  window.addEventListener('pageshow',begin)
  begin()
})()
